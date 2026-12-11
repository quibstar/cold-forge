defmodule ColdForgeWeb.ContactsLiveTest do
  use ColdForgeWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import ColdForge.AccountsFixtures
  import ColdForge.OutreachFixtures

  alias ColdForge.{Contacts, Repo}
  alias ColdForge.Inbox.Reply

  setup %{conn: conn} do
    project = project_fixture(name: "Furizzma")
    %{conn: log_in_user(conn, user_fixture()), project: project}
  end

  test "a reply is saved as a contact, then given a date and a note", %{conn: conn, project: p} do
    prospect = prospect_fixture(p, %{company: "Wicks Doodles", email: "deb@wicks.test"})

    reply =
      Repo.insert!(%Reply{
        prospect_id: prospect.id,
        from_email: prospect.email,
        matched_by: "exact",
        subject: "Re: your next litter",
        body: "Not now, try me in March when the spring litter is due.",
        received_at: DateTime.utc_now() |> DateTime.truncate(:second)
      })

    {:ok, replies, _} = live(conn, ~p"/admin/p/#{p.id}/replies")
    replies |> element("#save-contact-#{reply.id}") |> render_click()
    assert render(replies) =~ "Saved Wicks Doodles as a contact"
    refute has_element?(replies, "#save-contact-#{reply.id}")

    [contact] = Contacts.list(p.id)
    assert contact.reply_id == reply.id

    {:ok, page, html} = live(conn, ~p"/admin/p/#{p.id}/contacts")
    assert html =~ "Wicks Doodles"
    assert html =~ "try me in March"

    page |> element("#edit-#{contact.id}") |> render_click()

    page
    |> form("#contact-form",
      contact: %{status: "later", follow_up_on: "2027-03-01", notes: "Spring litter"}
    )
    |> render_submit()

    assert has_element?(page, "#contact-#{contact.id}", "Contact later")
    assert has_element?(page, "#contact-#{contact.id}", "Mar 1, 2027")
    assert has_element?(page, "#contact-#{contact.id}", "Spring litter")
  end

  test "someone is added by name and marked done", %{conn: conn, project: p} do
    prospect = prospect_fixture(p, %{company: "Royal Doodles"})
    {:ok, page, _} = live(conn, ~p"/admin/p/#{p.id}/contacts")

    page |> form("#contact-search", query: "royal") |> render_change()
    page |> element("#add-#{prospect.id}") |> render_click()

    [contact] = Contacts.list(p.id)
    assert has_element?(page, "#contacts", "Royal Doodles")

    page |> element("#contact-form") |> render_submit(%{contact: %{status: "interested"}})
    page |> element("#done-#{contact.id}") |> render_click()
    refute has_element?(page, "#contact-#{contact.id}")
    assert Contacts.list(p.id, done: true) |> length() == 1
  end

  test "the person's own page saves them as a contact", %{conn: conn, project: p} do
    prospect = prospect_fixture(p, %{company: "Little Paws of Hope"})
    {:ok, page, _} = live(conn, ~p"/admin/p/#{p.id}/prospects/#{prospect.id}/edit")

    page |> element("#save-contact") |> render_click()
    assert has_element?(page, "#prospect-contact", "Interested")
    assert Contacts.for_prospect(prospect.id)
  end

  test "an email is written now, scheduled for later, and can be canceled", %{
    conn: conn,
    project: p
  } do
    prospect =
      prospect_fixture(p, %{company: "Homeward Bound", email: "tam@hb.test", first_name: "Tamara"})

    {:ok, contact} = Contacts.save(prospect)

    {:ok, page, _} = live(conn, ~p"/admin/p/#{p.id}/contacts")
    html = page |> element("#write-#{contact.id}") |> render_click()
    # A greeting is filled in; they never wrote, so it's a new email.
    assert html =~ "Hi Tamara,"
    assert html =~ "new email to tam@hb.test"

    send_on = Date.add(Date.utc_today(), 30)

    page
    |> form("#email-form",
      email: %{
        subject: "Checking back in",
        body: "Hi Tamara,\n\nHow's the spreadsheet going?",
        send_on: send_on
      }
    )
    |> render_submit()

    html = render(page)
    assert html =~ "Scheduled for #{Calendar.strftime(send_on, "%b %-d, %Y")}"
    assert html =~ "Checking back in"

    [email] = Repo.all(ColdForge.Contacts.Email)
    assert email.status == "scheduled"

    page |> element("#cancel-email-#{email.id}") |> render_click()
    assert Repo.reload!(email).status == "canceled"
    refute has_element?(page, "#email-#{email.id}")
  end
end
