defmodule ColdForgeWeb.OwnersLiveTest do
  use ColdForgeWeb.ConnCase, async: true
  use Oban.Testing, repo: ColdForge.Repo

  import Phoenix.LiveViewTest
  import ColdForge.AccountsFixtures
  import ColdForge.OutreachFixtures

  alias ColdForge.{Outreach, Repo}
  alias ColdForge.Workers.FindOwner

  test "the Owner names switch turns lookups on and off", %{conn: conn} do
    project = project_fixture(name: "ExteriorPro")
    campaign = campaign_fixture(project)
    step_fixture(campaign)
    unnamed = prospect_fixture(project, %{first_name: nil, website: "https://summit.test"})
    {:ok, _} = Outreach.enroll_prospect(campaign, unnamed)

    conn = log_in_user(conn, user_fixture())
    {:ok, view, _html} = live(conn, "/admin/p/#{project.id}/campaigns/#{campaign.id}")

    assert render_click(view, "toggle_owners") =~ "Looking up 1 people now"
    assert Repo.reload!(campaign).find_owners
    assert_enqueued(worker: FindOwner, args: %{prospect_id: unnamed.id})

    assert render_click(view, "toggle_owners") =~ "Names already found stay"
    refute Repo.reload!(campaign).find_owners
  end
end
