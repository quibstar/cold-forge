defmodule ColdForgeWeb.OpenersLiveTest do
  use ColdForgeWeb.ConnCase, async: true
  use Oban.Testing, repo: ColdForge.Repo

  import Phoenix.LiveViewTest
  import ColdForge.AccountsFixtures
  import ColdForge.OutreachFixtures

  alias ColdForge.{Outreach, Repo}
  alias ColdForge.Outreach.Prospect
  alias ColdForge.Workers.WriteOpener

  setup %{conn: conn} do
    project = project_fixture(name: "ExteriorPro")
    campaign = campaign_fixture(project)
    step_fixture(campaign, %{"body" => "Hi {{first_name|there}},\n\nHow do you track jobs?"})

    written =
      prospect_fixture(project, %{
        company: "Summit Roofing",
        custom_fields: %{
          "opener_arm" => "personal",
          "opener_status" => "written",
          "opener" => "Saw you do metal roofs around Grand Rapids.",
          "opener_quote" => "metal roofs around Grand Rapids"
        }
      })

    waiting = prospect_fixture(project)
    {:ok, _} = Outreach.enroll_prospect(campaign, written)
    {:ok, _} = Outreach.enroll_prospect(campaign, waiting)

    %{
      conn: log_in_user(conn, user_fixture()),
      path: "/admin/p/#{project.id}/campaigns/#{campaign.id}/openers",
      campaign: campaign,
      written: written,
      waiting: waiting
    }
  end

  test "shows each line with the words it came from, and warns while email 1 can't show it",
       %{conn: conn, path: path} do
    {:ok, view, html} = live(conn, path)

    assert html =~ "Saw you do metal roofs around Grand Rapids."
    assert html =~ "metal roofs around Grand Rapids"
    assert html =~ "doesn&#39;t show the line yet"
    assert has_element?(view, "button", "Turn on")
  end

  test "turning on queues everyone not yet in a half", %{conn: conn, path: path} = ctx do
    {:ok, view, _html} = live(conn, path)

    assert render_click(view, "turn_on") =~ "Sorting 1 people"
    assert Repo.reload!(ctx.campaign).personal_openers
    assert_enqueued(worker: WriteOpener, args: %{prospect_id: ctx.waiting.id})
  end

  test "taking a line out leaves that person on the plain email",
       %{conn: conn, path: path} = ctx do
    {:ok, view, _html} = live(conn, path)

    view |> element("#opener-#{ctx.written.id} button", "Take out") |> render_click()

    fields = Repo.get!(Prospect, ctx.written.id).custom_fields
    refute fields["opener"]
    assert fields["opener_status"] == "removed"
    assert fields["opener_arm"] == "personal"
    refute render(view) =~ "Saw you do metal roofs"
  end
end
