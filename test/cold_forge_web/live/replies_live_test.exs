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
    # Our answer sits in the thread under what they wrote.
    assert has_element?(view, "#thread", "how to start")
  end

  test "the list shows who wrote and what they said; picking one opens the thread", ctx do
    prospect = Outreach.get_prospect!(ctx.reply.prospect_id)
    other = prospect_fixture(ctx.project, email: "sam@riveraroofing.example", first_name: "Sam")

    {:ok, sam} =
      Inbox.receive_email(%{
        from: "sam@riveraroofing.example",
        subject: "Re: Quick question",
        received_at: DateTime.add(DateTime.utc_now(), 60),
        body:
          "Call me Tuesday.\r\n\r\nOn Mon, Dec 14, 2026 at 3:10 PM Kris Allen <kris@example.com>\r\nwrote:\r\n> Hi Sam"
      })

    {:ok, view, _html} = live(ctx.conn, ~p"/admin/p/#{ctx.project.id}/replies")

    # Newest first, and the newest is open.
    assert has_element?(view, "#conversation-#{other.id}", "Call me Tuesday.")
    assert has_element?(view, "#conversation-#{prospect.id}", "We'd certainly be interested")
    assert has_element?(view, "#thread #reply-#{sam.id}")
    refute has_element?(view, "#thread #reply-#{ctx.reply.id}")
    # The quoted history is folded away, not shown as what they said.
    refute view |> element("#conversation-#{other.id}") |> render() =~ "wrote:"

    view |> element("#conversation-#{prospect.id} a") |> render_click()
    assert_patch(view, ~p"/admin/p/#{ctx.project.id}/replies?p=#{prospect.id}")
    assert has_element?(view, "#thread #reply-#{ctx.reply.id}", "We'd certainly be interested")
    # The email of ours they were answering is there for context.
    assert has_element?(view, "#sent-#{ctx.reply.id}", "Quick question")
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

  test "with nobody waiting, it opens on All with the list and the conversation side by side",
       ctx do
    {:ok, _} = ColdForge.Inbox.Answering.dismiss(ctx.reply)
    {:ok, view, _html} = live(ctx.conn, ~p"/admin/p/#{ctx.project.id}/replies")

    assert has_element?(view, "#show-all.btn-active")
    assert has_element?(view, "#conversations #conversation-#{ctx.reply.prospect_id}")
    assert has_element?(view, "#thread #reply-#{ctx.reply.id}")
    refute render(view) =~ "All caught up"
  end

  test "someone on the do-not-contact list has no Reply button", ctx do
    {:ok, _} = Outreach.suppress("kate@royaldoodles.example", "unsubscribed")
    {:ok, view, html} = live(ctx.conn, ~p"/admin/p/#{ctx.project.id}/replies")

    refute has_element?(view, "#answer-#{ctx.reply.id}-button")
    assert html =~ "do-not-contact list"
  end

  describe "split_quote/1" do
    alias ColdForgeWeb.AdminLive.Replies

    test "Gmail's \"On … wrote:\", even wrapped over two lines" do
      assert {"Thanks!", "On Thu, Dec 10, 2026 at 5:06 PM Kris Allen <k@x.com>\nwrote:\n> Hi"} =
               Replies.split_quote(
                 "Thanks!\r\n\r\nOn Thu, Dec 10, 2026 at 5:06 PM Kris Allen <k@x.com>\r\nwrote:\r\n> Hi"
               )
    end

    test "Outlook's rule and From block" do
      assert {"Show me", "________________________________\nFrom: Kris" <> _} =
               Replies.split_quote(
                 "Show me\r\n________________________________\r\nFrom: Kris\r\nSent: Wed"
               )
    end

    test "nothing quoted" do
      assert {"On Monday works for me.", ""} = Replies.split_quote("On Monday works for me.")
    end
  end
end
