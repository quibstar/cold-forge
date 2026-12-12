defmodule ColdForge.FurizzmaTest do
  @moduledoc """
  A rescue already on Furizzma is never sent the sign-up pitch: it's moved to
  the campaign that links its page. When Furizzma can't say, nothing goes.
  """
  use ColdForge.DataCase, async: true
  use Oban.Testing, repo: ColdForge.Repo

  import ColdForge.OutreachFixtures
  import Swoosh.TestAssertions

  alias ColdForge.{Contacts, Furizzma, Outreach}
  alias ColdForge.Outreach.Enrollment
  alias ColdForge.Workers.SendMessage

  @page "https://furizzma.com/profile/happy-tails"

  setup do
    project = project_fixture(name: "Furizzma")
    note = campaign_fixture(project, %{name: "Already on Furizzma", status: "active"})

    step_fixture(note, %{
      "subject" => "You're already here",
      "body" => "Your page: {{furizzma_page}}"
    })

    drip =
      campaign_fixture(project, %{
        name: "Shelters",
        status: "active",
        merge_defaults: %{"state" => "Texas"},
        already_listed_campaign_id: note.id
      })

    step_fixture(drip, %{"subject" => "Sign up", "body" => "Hi"})

    prospect =
      prospect_fixture(project, %{
        company: "Happy Tails",
        website: "https://happytails.example",
        phone: "(214) 555-0100"
      })

    {:ok, enrollment} = Outreach.enroll_prospect(Outreach.get_campaign!(drip.id), prospect)
    %{project: project, note: note, drip: drip, prospect: prospect, enrollment: enrollment}
  end

  defp furizzma(data) do
    test = self()

    Req.Test.stub(Furizzma, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(test, {:asked, Jason.decode!(body)})
      Req.Test.json(conn, %{"data" => data})
    end)
  end

  defp send_next(enrollment), do: perform_job(SendMessage, %{enrollment_id: enrollment.id})

  defp in_note(ctx),
    do: Repo.get_by(Enrollment, campaign_id: ctx.note.id, prospect_id: ctx.prospect.id)

  test "one that isn't there gets the drip's email", ctx do
    furizzma(nil)
    assert :ok = send_next(ctx.enrollment)

    assert_received {:asked,
                     %{
                       "name" => "Happy Tails",
                       "website" => "https://happytails.example",
                       "phone_number" => "(214) 555-0100",
                       "state" => "Texas"
                     }}

    assert_email_sent(subject: "Sign up")
    refute in_note(ctx)
  end

  test "one that is there leaves the drip and gets the note with its page", ctx do
    furizzma(%{"url" => @page, "pets" => 12})
    assert :ok = send_next(ctx.enrollment)
    refute_email_sent()

    assert %{status: "stopped", stopped_reason: "on_furizzma"} = Repo.reload!(ctx.enrollment)
    assert %{status: "active"} = note = in_note(ctx)
    assert Repo.reload!(ctx.prospect).status == "active"

    assert :ok = send_next(note)

    assert_email_sent(fn email ->
      assert email.subject == "You're already here"
      assert email.text_body =~ "Your page: "
      true
    end)

    assert Repo.reload!(ctx.prospect).custom_fields["furizzma_page"] =~ @page
  end

  test "one that had the note already only leaves the drip", ctx do
    {:ok, earlier} = Outreach.enroll_prospect(Outreach.get_campaign!(ctx.note.id), ctx.prospect)
    furizzma(%{"url" => @page})

    assert :ok = send_next(ctx.enrollment)
    assert Repo.reload!(ctx.enrollment).status == "stopped"
    assert in_note(ctx).id == earlier.id
    refute_email_sent()
  end

  test "nothing goes while Furizzma doesn't answer, and it's tried again", ctx do
    Req.Test.stub(Furizzma, &Plug.Conn.send_resp(&1, 500, ""))
    assert :ok = send_next(ctx.enrollment)
    refute_email_sent()
    assert %{status: "active", current_position: 0} = Repo.reload!(ctx.enrollment)

    furizzma(nil)
    assert :ok = send_next(ctx.enrollment)
    assert_email_sent(subject: "Sign up")
  end

  test "a campaign that doesn't ask sends as before", ctx do
    {:ok, _} = Outreach.update_campaign(ctx.drip, %{already_listed_campaign_id: nil})
    # No stub: asking would raise.
    assert :ok = send_next(ctx.enrollment)
    assert_email_sent(subject: "Sign up")
  end

  test "someone who unsubscribed is stopped without asking", ctx do
    Outreach.suppress(ctx.prospect.email, "unsubscribed")
    assert :ok = send_next(ctx.enrollment)
    refute_email_sent()
    assert Repo.reload!(ctx.enrollment).stopped_reason == "suppressed"
  end

  test "one that can't join the note still leaves the drip", ctx do
    {:ok, _} = Contacts.save(ctx.prospect)
    ctx.enrollment |> Repo.reload!() |> Ecto.Changeset.change(status: "active") |> Repo.update!()
    furizzma(%{"url" => @page})

    assert :ok = send_next(ctx.enrollment)
    assert Repo.reload!(ctx.enrollment).stopped_reason == "on_furizzma"
    refute in_note(ctx)
    refute_email_sent()
  end
end
