defmodule ColdForgeWeb.AlreadyListedLiveTest do
  use ColdForgeWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import ColdForge.AccountsFixtures
  import ColdForge.OutreachFixtures

  alias ColdForge.Repo

  setup %{conn: conn}, do: %{conn: log_in_user(conn, user_fixture())}

  test "a Furizzma drip is told where rescues already there go", %{conn: conn} do
    project = project_fixture(name: "Furizzma", slug: "furizzma")
    note = campaign_fixture(project, %{name: "Already on Furizzma"})
    drip = campaign_fixture(project, %{name: "Shelters"})

    {:ok, page, _} = live(conn, ~p"/admin/p/#{project.id}/campaigns/#{drip.id}")

    page
    |> form("#already-listed-form", campaign: %{already_listed_campaign_id: note.id})
    |> render_change()

    assert Repo.reload!(drip).already_listed_campaign_id == note.id
    assert render(page) =~ "checked on Furizzma before its next email"

    page
    |> form("#already-listed-form", campaign: %{already_listed_campaign_id: ""})
    |> render_change()

    assert Repo.reload!(drip).already_listed_campaign_id == nil
  end

  test "other projects don't see it", %{conn: conn} do
    project = project_fixture()
    campaign_fixture(project, %{name: "Other"})
    drip = campaign_fixture(project)
    {:ok, page, _} = live(conn, ~p"/admin/p/#{project.id}/campaigns/#{drip.id}")
    refute has_element?(page, "#already-listed-form")
  end
end
