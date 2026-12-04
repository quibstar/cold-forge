defmodule ColdForge.Inbox.AnsweringTest do
  @moduledoc """
  Answering a reply from Cold Forge: it has to land in the same thread in their
  inbox, from the address they were written from, and never reach somebody who
  asked not to hear from us.
  """
  use ColdForge.DataCase, async: true
  use Oban.Testing, repo: ColdForge.Repo

  import ColdForge.OutreachFixtures
  import Swoosh.TestAssertions

  alias ColdForge.{Inbox, Outreach, Repo}
  alias ColdForge.Inbox.{Answering, Reply, ReplyAnswer}
  alias ColdForge.Workers.SendMessage

  setup do
    project = project_fixture(from_name: "Kris Allen")
    campaign = campaign_fixture(project, %{from_email: "kris@get.exteriorpro.io"})
    step_fixture(campaign, %{"subject" => "Quick question", "body" => "Hi {{first_name}}"})
    campaign = Outreach.get_campaign!(campaign.id)

    prospect = prospect_fixture(project, email: "sam@riveraroofing.com", first_name: "Sam")
    {:ok, _} = Outreach.send_campaign(campaign, [prospect.id])
    [enrollment] = Outreach.list_enrollments(campaign.id)
    :ok = perform_job(SendMessage, %{enrollment_id: enrollment.id})
    [message] = Outreach.list_messages(project.id)
    # The campaign send itself.
    assert_email_sent(subject: "Quick question")

    {:ok, reply} =
      Inbox.receive_email(%{
        from: "Sam Rivera <sam@riveraroofing.com>",
        subject: "Re: Quick question",
        body: "How does this work?\nThanks",
        in_reply_to: "<#{message.rfc_message_id}>",
        rfc_message_id: "<CAx123@mail.gmail.com>"
      })

    %{project: project, prospect: prospect, message: message, reply: reply}
  end

  test "the reply keeps their Message-ID without the brackets", %{reply: reply} do
    assert reply.rfc_message_id == "CAx123@mail.gmail.com"
    assert Reply.waiting?(reply)
  end

  test "an answer goes out threaded, from the campaign's address, and marks it answered",
       ctx do
    assert {:ok, %ReplyAnswer{} = answer} =
             Answering.answer(ctx.reply, "Hi Sam,\n\nHappy to show you.\n\nKris Allen")

    assert answer.status == "sent"
    assert answer.from_email == "kris@get.exteriorpro.io"
    assert answer.subject == "Re: Quick question"
    assert String.ends_with?(answer.rfc_message_id, "@get.exteriorpro.io")

    assert_email_sent(fn email ->
      assert email.to == [{"", "sam@riveraroofing.com"}]
      assert email.from == {"Kris Allen", "kris@get.exteriorpro.io"}
      assert email.subject == "Re: Quick question"
      assert email.headers["In-Reply-To"] == "<CAx123@mail.gmail.com>"

      assert email.headers["References"] ==
               "<#{ctx.message.rfc_message_id}> <CAx123@mail.gmail.com>"

      assert email.headers["Message-ID"] == "<#{answer.rfc_message_id}>"
      # Their note is quoted under the answer.
      assert email.text_body =~ "Happy to show you."
      assert email.text_body =~ "> How does this work?"
      # A personal answer, not a campaign send: no unsubscribe header.
      refute Map.has_key?(email.headers, "List-Unsubscribe")
      true
    end)

    reply = Repo.get!(Reply, ctx.reply.id)
    assert reply.answered_at
    refute Reply.waiting?(reply)
    assert Inbox.waiting_count(ctx.project.id) == 0
  end

  test "a reply matched only by address threads on their latest send", ctx do
    {:ok, reply} = Inbox.receive_email(%{from: "sam@riveraroofing.com", body: "yes"})
    assert reply.matched_by == "address"

    assert {:ok, answer} = Answering.answer(reply, "Great")
    assert answer.subject == "Re: Quick question"
    assert answer.from_email == "kris@get.exteriorpro.io"

    assert_email_sent(fn email ->
      assert email.headers["In-Reply-To"] == "<#{ctx.message.rfc_message_id}>"
    end)
  end

  test "a blank answer is refused and nothing is sent", ctx do
    assert {:error, %Ecto.Changeset{}} = Answering.answer(ctx.reply, "   ")
    refute_email_sent()
    assert Repo.aggregate(ReplyAnswer, :count) == 0
  end

  test "somebody on the do-not-contact list is never answered", ctx do
    {:ok, _} = Outreach.suppress("sam@riveraroofing.com", "unsubscribed")

    assert {:error, :suppressed} = Answering.answer(ctx.reply, "Hi Sam")
    refute_email_sent()
  end

  test "answering the latest note answers their earlier ones too", ctx do
    {:ok, later} =
      Inbox.receive_email(%{
        from: "sam@riveraroofing.com",
        body: "Also, what does it cost?",
        received_at: DateTime.add(ctx.reply.received_at, 60, :second)
      })

    assert Inbox.waiting_count(ctx.project.id) == 2
    assert {:ok, _} = Answering.answer(later, "Hi Sam")
    assert Inbox.waiting_count(ctx.project.id) == 0
  end

  test "dismissing takes it off the waiting list and reopening puts it back", ctx do
    {:ok, reply} = Answering.dismiss(ctx.reply)
    assert Inbox.list_replies(ctx.project.id, 100, waiting: true) == []
    assert length(Inbox.list_replies(ctx.project.id)) == 1

    {:ok, _} = Answering.reopen(reply)
    assert [_] = Inbox.list_replies(ctx.project.id, 100, waiting: true)
  end

  test "their answer to our answer is matched to them", ctx do
    {:ok, answer} = Answering.answer(ctx.reply, "Hi Sam")

    {:ok, again} =
      Inbox.receive_email(%{
        from: "sam.personal@aol.example",
        body: "Thursday works",
        in_reply_to: "<#{answer.rfc_message_id}>"
      })

    assert again.prospect_id == ctx.prospect.id
    assert again.matched_by == "exact"
    # A new note from them is waiting again.
    assert Inbox.waiting_count(ctx.project.id) == 1
  end
end
