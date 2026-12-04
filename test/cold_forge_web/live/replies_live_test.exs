defmodule ColdForgeWeb.RepliesLiveTest do
  @moduledoc """
  The Replies page as a to-do list: who is still owed an answer, answering them
  in place, and setting aside the ones that need none.
  """
  use ColdForgeWeb.ConnCase, async: true
  use Oban.Testing, repo: ColdForge.Repo

  import Phoenix.LiveViewTest
  import Swoosh.TestAssertions
  import ColdForge.AccountsFixtures
  import ColdForge.OutreachFixtures

  alias ColdForge.{Inbox, Outreach}
  alias ColdForge.Workers.SendMessage

  setup %{conn: conn} do
    # Signing up mails a confirmation; take it off the queue so the assertions
    # below see only outreach.
    user = user_fixture()
    assert_email_sent(subject: "Confirmation instructions")

    project = project_fixture(from_name: "Kris Allen")
    campaign = campaign_fixture(project)
    step_fixture(campaign, %{"subject" => "Quick question", "body" => "Hi {{first_name}}"})
    campaign = Outreach.get_campaign!(campaign.id)
    prospect = prospect_fixture(project, email: "kate@royaldoodles.example", first_name: "Kate")

    {:ok, _} = Outreach.send_campaign(campaign, [prospect.id])
    [enrollment] = Outreach.list_enrollments(campaign.id)
    :ok = perform_job(SendMessage, %{enrollment_id: enrollment.id})
    [message] = Outreach.list_messages(project.id)
    assert_email_sent(subject: "Quick question")

    {:ok, reply} =
      Inbox.receive_email(%{
        from: "kate@royaldoodles.example",
        subject: "Re: Quick question",
        body: "We'd certainly be interested in trying it out!",
        in_reply_to: "<#{message.rfc_message_id}>"
      })

    %{conn: log_in_user(conn, user), project: project, reply: reply}
  end

  test "a reply waits, gets answered in place, and leaves the waiting list", ctx do
    {:ok, view, html} = live(ctx.conn, ~p"/admin/p/#{ctx.project.id}/replies")
    assert html =~ "1 still needs an answer"
    assert has_element?(view, "#reply-#{ctx.reply.id}", "Waiting")

    view |> element("#answer-#{ctx.reply.id}-button") |> render_click()
    assert has_element?(view, "#answer-form")
    # The draft opens with their name and the sender's.
    assert view |> element("#answer-form textarea") |> render() =~ "Hi Kate,"

    view
    |> form("#answer-form",
      answer: %{body: "Hi Kate,\n\nGreat — here's how to start.\n\nKris Allen"}
    )
    |> render_submit()

    assert_email_sent(subject: "Re: Quick question", to: "kate@royaldoodles.example")

    # Answered, so the Waiting view is empty and All shows the answer under it.
    assert render(view) =~ "All caught up"
    view |> element("#show-all") |> render_click()
    assert has_element?(view, "#reply-#{ctx.reply.id}", "Answered")
    assert has_element?(view, "#reply-#{ctx.reply.id}", "how to start")
  end

  test "No reply needed takes it off the waiting list", ctx do
    {:ok, view, _html} = live(ctx.conn, ~p"/admin/p/#{ctx.project.id}/replies")

    view |> element("#dismiss-#{ctx.reply.id}") |> render_click()
    refute has_element?(view, "#reply-#{ctx.reply.id}")

    view |> element("#show-all") |> render_click()
    assert has_element?(view, "#reply-#{ctx.reply.id}", "No reply needed")
    view |> element("#reopen-#{ctx.reply.id}") |> render_click()
    assert has_element?(view, "#reply-#{ctx.reply.id}", "Waiting")
  end

  test "someone on the do-not-contact list has no Reply button", ctx do
    {:ok, _} = Outreach.suppress("kate@royaldoodles.example", "unsubscribed")
    {:ok, view, html} = live(ctx.conn, ~p"/admin/p/#{ctx.project.id}/replies")

    refute has_element?(view, "#answer-#{ctx.reply.id}-button")
    assert html =~ "do-not-contact list"
  end
end
