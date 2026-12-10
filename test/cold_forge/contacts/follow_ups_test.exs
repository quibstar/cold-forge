defmodule ColdForge.Contacts.FollowUpsTest do
  @moduledoc """
  Emails written now to go to a contact on a later day: in their thread when
  they wrote to us, new (with the unsubscribe line) when they didn't, and held
  when something changed after it was written.
  """
  use ColdForge.DataCase, async: true
  use Oban.Testing, repo: ColdForge.Repo

  import ColdForge.OutreachFixtures
  import Swoosh.TestAssertions

  alias ColdForge.{Contacts, Inbox, Outreach, Repo}
  alias ColdForge.Contacts.{Email, FollowUps}
  alias ColdForge.Workers.SendMessage

  setup do
    project =
      project_fixture(
        from_name: "Kris Allen",
        timezone: "America/Detroit",
        postal_address: "123 Main St, Grand Rapids, MI"
      )

    %{project: project}
  end

  defp replied_contact(project) do
    campaign = campaign_fixture(project, %{from_email: "kris@hello.furizzma.com"})
    step_fixture(campaign, %{"subject" => "Last note", "body" => "Hi"})
    campaign = Outreach.get_campaign!(campaign.id)
    prospect = prospect_fixture(project, email: "deb@wicks.com", first_name: "Deb")
    {:ok, _} = Outreach.send_campaign(campaign, [prospect.id])
    [enrollment] = Outreach.list_enrollments(campaign.id)
    :ok = perform_job(SendMessage, %{enrollment_id: enrollment.id})
    [message] = Outreach.list_messages(project.id)
    assert_email_sent(subject: "Last note")

    {:ok, reply} =
      Inbox.receive_email(%{
        from: "Deb <deb@wicks.com>",
        subject: "Re: Last note",
        body: "Puppies in the spring",
        in_reply_to: "<#{message.rfc_message_id}>",
        rfc_message_id: "<deb1@mail.gmail.com>"
      })

    {:ok, contact} = Contacts.save(prospect, %{status: "later"}, reply_id: reply.id)
    %{contact: contact, reply: reply, prospect: prospect}
  end

  test "goes at 9am on its day in the project's timezone, in their thread", ctx do
    %{contact: contact} = replied_contact(ctx.project)
    send_on = Date.add(Date.utc_today(), 10)

    {:ok, email} =
      FollowUps.schedule(contact, %{"body" => "Hi Deb,\n\nChecking in.", "send_on" => send_on})

    local = DateTime.shift_zone!(email.send_at, "America/Detroit")
    assert {DateTime.to_date(local), local.hour} == {send_on, 9}

    # Not before its time.
    assert FollowUps.send_due(DateTime.add(email.send_at, -60)) == 0
    refute_email_sent()

    assert FollowUps.send_due(email.send_at) == 1
    email = Repo.reload!(email)
    assert email.status == "sent"
    assert email.reply_answer_id

    assert_email_sent(fn sent ->
      assert sent.subject == "Re: Last note"
      assert sent.from == {"Kris Allen", "kris@hello.furizzma.com"}
      assert sent.headers["In-Reply-To"] == "<deb1@mail.gmail.com>"
      assert sent.text_body =~ "Checking in."
      refute sent.text_body =~ "Unsubscribe"
      true
    end)

    # Sent once.
    assert FollowUps.send_due(DateTime.add(email.send_at, 3600)) == 0
  end

  test "someone who never wrote gets a new email with the unsubscribe line", ctx do
    prospect = prospect_fixture(ctx.project, email: "tam@rescue.org")
    {:ok, contact} = Contacts.save(prospect)

    assert {:error, changeset} =
             FollowUps.schedule(contact, %{"body" => "Hi", "send_on" => Date.utc_today()})

    assert %{subject: ["can't be blank"]} = errors_on(changeset)

    {:ok, email} =
      FollowUps.schedule(contact, %{
        "subject" => "Checking back in",
        "body" => "Hi Tamara,\n\nHow's it going?",
        "send_on" => Date.utc_today()
      })

    FollowUps.send_due(DateTime.add(email.send_at, 1))
    assert Repo.reload!(email).status == "sent"

    assert_email_sent(fn sent ->
      assert sent.to == [{"", "tam@rescue.org"}]
      assert sent.subject == "Checking back in"
      assert sent.text_body =~ "How's it going?"
      assert sent.text_body =~ "Unsubscribe"
      assert sent.text_body =~ "123 Main St"
      assert sent.headers["List-Unsubscribe"]
    end)
  end

  test "a day in the past isn't allowed", ctx do
    {:ok, contact} = Contacts.save(prospect_fixture(ctx.project))

    assert {:error, changeset} =
             FollowUps.schedule(contact, %{
               "subject" => "Hi",
               "body" => "Hi",
               "send_on" => Date.add(Date.utc_today(), -1)
             })

    assert %{send_on: ["is in the past"]} = errors_on(changeset)
  end

  test "held when they wrote back after it was written", ctx do
    %{contact: contact, prospect: prospect} = replied_contact(ctx.project)

    {:ok, email} =
      FollowUps.schedule(contact, %{"body" => "Checking in", "send_on" => Date.utc_today()})

    Repo.update_all(Email, set: [inserted_at: DateTime.add(DateTime.utc_now(), -3600)])

    {:ok, _} =
      Inbox.receive_email(%{
        from: prospect.email,
        subject: "Re: Last note",
        body: "Actually, I have a litter now!",
        rfc_message_id: "<deb2@mail.gmail.com>"
      })

    FollowUps.send_due(DateTime.add(DateTime.utc_now(), 86_400))
    email = Repo.reload!(email)
    assert email.status == "held"
    assert email.note =~ "wrote back"
    refute_email_sent()
  end

  test "held when they unsubscribed, or the contact is done; canceled never goes", ctx do
    unsub = prospect_fixture(ctx.project, email: "gone@x.com")
    {:ok, c1} = Contacts.save(unsub)
    done = prospect_fixture(ctx.project, email: "done@x.com")
    {:ok, c2} = Contacts.save(done)
    canceled = prospect_fixture(ctx.project, email: "cancel@x.com")
    {:ok, c3} = Contacts.save(canceled)

    attrs = %{"subject" => "Hi", "body" => "Hi there", "send_on" => Date.utc_today()}
    {:ok, e1} = FollowUps.schedule(c1, attrs)
    {:ok, e2} = FollowUps.schedule(c2, attrs)
    {:ok, e3} = FollowUps.schedule(c3, attrs)

    Outreach.suppress("gone@x.com", "unsubscribed")
    {:ok, _} = Contacts.update(c2, %{status: "done"})
    {:ok, _} = FollowUps.cancel(e3)

    FollowUps.send_due(DateTime.add(DateTime.utc_now(), 86_400))
    assert Repo.reload!(e1).status == "held"
    assert Repo.reload!(e2).status == "held"
    assert Repo.reload!(e3).status == "canceled"
    refute_email_sent()
  end
end
