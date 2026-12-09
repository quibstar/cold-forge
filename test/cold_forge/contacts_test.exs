defmodule ColdForge.ContactsTest do
  use ColdForge.DataCase, async: true

  import ColdForge.OutreachFixtures

  alias ColdForge.{Contacts, Outreach, Repo}
  alias ColdForge.Outreach.Enrollment

  setup do
    project = project_fixture(%{name: "Furizzma"})
    campaign = campaign_fixture(project, %{status: "active"})
    step_fixture(campaign)
    %{project: project, campaign: campaign}
  end

  test "saving a contact stops their drips and keeps them out of new ones", ctx do
    prospect = prospect_fixture(ctx.project, %{company: "Wicks Doodles"})
    {:ok, enrollment} = Outreach.enroll_prospect(ctx.campaign, prospect)

    {:ok, contact} = Contacts.save(prospect, %{status: "later", notes: "Spring litter"})
    assert contact.status == "later"

    enrollment = Repo.reload!(enrollment)
    assert {enrollment.status, enrollment.stopped_reason} == {"stopped", "contact"}

    other = campaign_fixture(ctx.project, %{name: "Other", status: "active"})
    step_fixture(other)
    assert {:error, :contact} = Outreach.enroll_prospect(other, prospect)

    # Not suppressed: writing to them by hand still works.
    refute Outreach.suppressed?(prospect.email)
  end

  test "saving again updates the one contact", ctx do
    prospect = prospect_fixture(ctx.project)
    {:ok, first} = Contacts.save(prospect)
    {:ok, second} = Contacts.save(prospect, %{status: "later"})

    assert first.id == second.id
    assert [%{status: "later"}] = Contacts.list(ctx.project.id)
  end

  test "due ones come first; done ones are listed apart and can be dripped again", ctx do
    today = Date.utc_today()
    later = prospect_fixture(ctx.project, %{company: "Later"})
    due = prospect_fixture(ctx.project, %{company: "Due"})
    undated = prospect_fixture(ctx.project, %{company: "Undated"})
    done = prospect_fixture(ctx.project, %{company: "Done"})

    {:ok, _} = Contacts.save(later, %{follow_up_on: Date.add(today, 30)})
    {:ok, due_contact} = Contacts.save(due, %{follow_up_on: Date.add(today, -1)})
    {:ok, _} = Contacts.save(undated)
    {:ok, _} = Contacts.save(done, %{status: "done"})

    assert Enum.map(Contacts.list(ctx.project.id), & &1.prospect.company) ==
             ["Due", "Later", "Undated"]

    assert Contacts.due?(due_contact)
    assert Contacts.counts(ctx.project.id) == %{open: 3, due: 1}
    assert [%{prospect: %{company: "Done"}}] = Contacts.list(ctx.project.id, done: true)
    assert {:ok, %Enrollment{}} = Outreach.enroll_prospect(ctx.campaign, done)
  end

  test "taking someone off the list doesn't restart their drip", ctx do
    prospect = prospect_fixture(ctx.project)
    {:ok, enrollment} = Outreach.enroll_prospect(ctx.campaign, prospect)
    {:ok, contact} = Contacts.save(prospect)
    {:ok, _} = Contacts.remove(contact)

    assert Repo.reload!(enrollment).status == "stopped"
    assert Contacts.list(ctx.project.id) == []
  end

  test "search finds the project's people by company, name or email", ctx do
    prospect_fixture(ctx.project, %{company: "Royal Doodles", email: "royal@example.com"})
    prospect_fixture(project_fixture(%{name: "Other"}), %{company: "Royal Elsewhere"})

    assert [%{company: "Royal Doodles"}] = Contacts.search_prospects(ctx.project.id, "royal")
    assert [_] = Contacts.search_prospects(ctx.project.id, "royal@ex")
  end
end
