defmodule ColdForgeWeb.FlyersWebTest do
  @moduledoc """
  The two ends of a printed flyer — the scan from a stranger's phone, and the
  sheet you print — plus the page that manages them.
  """
  use ColdForgeWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import ColdForge.AccountsFixtures
  import ColdForge.OutreachFixtures

  alias ColdForge.{Flyers, Repo}

  setup %{conn: conn} do
    project = project_fixture(name: "ExteriorPro")

    {:ok, project} =
      Flyers.update_content(project, %{
        "url" => "https://exteriorpro.io/pro",
        "headline" => "Run the job.\nNot the paperwork.",
        "highlights" => "Offline mobile app\n\nSuper easy to use",
        "terms" => "Free for 30 days. No credit card."
      })

    {:ok, placement} =
      Flyers.create_placement(project, %{venue_name: "ABC Supply", address: "Wyoming, MI"})

    %{conn: conn, project: project, placement: placement}
  end

  describe "a scan" do
    test "is counted, then sent on to the landing page", %{conn: conn, placement: placement} do
      conn = get(conn, ~p"/f/#{placement.code}")

      assert redirected_to(conn, 302) == "https://exteriorpro.io/pro?s=#{placement.code}"
      assert Repo.reload(placement).scans_count == 1
    end

    test "needs no login — it's a stranger's phone", %{placement: placement} do
      conn = get(build_conn(), ~p"/f/#{placement.code}")
      assert redirected_to(conn, 302) =~ "exteriorpro.io"
    end

    test "of an unknown code is a 404", %{conn: conn} do
      assert conn |> get(~p"/f/nope") |> response(404) =~ "isn't active"
    end
  end

  describe "printing" do
    test "is a Letter sheet per place, each with its own QR", %{
      conn: conn,
      project: project,
      placement: placement
    } do
      {:ok, other} =
        Flyers.create_placement(project, %{venue_name: "Beacon", address: "Holland, MI"})

      html =
        conn
        |> log_in_user(user_fixture())
        |> get(~p"/admin/p/#{project.id}/flyers/print?#{[ids: "#{placement.id},#{other.id}"]}")
        |> html_response(200)

      assert html =~ "2 flyers ready"
      assert html =~ ~s(id="flyer-#{placement.code}")
      assert html =~ ~s(id="flyer-#{other.code}")
      assert length(Regex.scan(~r/<svg class="qr"/, html)) == 2
      assert html =~ "Run the job.<br/>Not the paperwork." or html =~ "Not the paperwork."
      assert html =~ "exteriorpro.io/pro"
      # Each highlight a badge, blank lines dropped.
      assert length(Regex.scan(~r/Offline mobile app/, html)) == 2
      assert length(Regex.scan(~r/Super easy to use/, html)) == 2
      # The logo on every sheet.
      assert length(Regex.scan(~r/aria-label="ExteriorPro"/, html)) == 2
      # Standalone: none of the admin chrome.
      refute html =~ "admin-drawer"
    end

    test "a preview says it's a preview", %{conn: conn, project: project, placement: placement} do
      html =
        conn
        |> log_in_user(user_fixture())
        |> get(~p"/admin/p/#{project.id}/flyers/print?#{[ids: placement.id, preview: 1]}")
        |> html_response(200)

      assert html =~ "Preview."
      assert html =~ ~s(id="flyer-#{placement.code}")
    end

    test "a Pet CoParenting project prints in its own logo, photo and rose", %{conn: conn} do
      project = project_fixture(name: "Pet CoParenting", slug: "petcoparenting")

      html =
        conn
        |> log_in_user(user_fixture())
        |> get(~p"/admin/p/#{project.id}/flyers/print?#{[mode: "shop"]}")
        |> html_response(200)

      assert html =~ "/images/flyers/petcoparenting-logo.png"
      assert html =~ "/images/flyers/petcoparenting-photo.webp"
      assert html =~ "--band-bg: #E11D48;"
      refute html =~ "exteriorpro-avatar"
    end

    test "for a print shop, one sheet with the QR square empty", %{
      conn: conn,
      project: project,
      placement: placement
    } do
      html =
        conn
        |> log_in_user(user_fixture())
        |> get(~p"/admin/p/#{project.id}/flyers/print?#{[mode: "shop"]}")
        |> html_response(200)

      assert html =~ ~s(class="mode-shop")
      assert length(Regex.scan(~r/class="sheet"/, html)) == 1
      assert html =~ ~s(class="qr-slot per-card")
      refute html =~ ~s(<svg class="qr")
      refute html =~ placement.code
    end

    test "QR codes only, one per ticked place, in the same layout", %{
      conn: conn,
      project: project,
      placement: placement
    } do
      html =
        conn
        |> log_in_user(user_fixture())
        |> get(~p"/admin/p/#{project.id}/flyers/print?#{[ids: placement.id, mode: "overlay"]}")
        |> html_response(200)

      assert html =~ ~s(class="mode-overlay")
      assert length(Regex.scan(~r/<svg class="qr"/, html)) == 1
      assert html =~ ~s(id="flyer-#{placement.code}")
    end

    test "needs a login", %{conn: conn, project: project} do
      conn = get(conn, ~p"/admin/p/#{project.id}/flyers/print")
      assert redirected_to(conn) == ~p"/users/log-in"
    end
  end

  describe "the Flyers tab" do
    setup %{conn: conn} do
      %{conn: log_in_user(conn, user_fixture())}
    end

    test "lists places with their scans and a print link once ticked", %{
      conn: conn,
      project: project,
      placement: placement
    } do
      {:ok, _} = Flyers.record_scan(placement.code)
      {:ok, live, _html} = live(conn, ~p"/admin/p/#{project.id}/flyers")

      assert has_element?(live, "#placement-#{placement.id}", "ABC Supply")
      refute has_element?(live, "#print-flyers")

      live |> element("#placement-#{placement.id} input[type=checkbox]") |> render_click()
      assert has_element?(live, "#print-flyers[href*='#{placement.id}']")
    end

    test "every place has a preview, no ticking needed", %{
      conn: conn,
      project: project,
      placement: placement
    } do
      {:ok, live, _html} = live(conn, ~p"/admin/p/#{project.id}/flyers")

      assert has_element?(
               live,
               "#preview-#{placement.id}[target=_blank][href*='ids=#{placement.id}'][href*='preview=1']"
             )
    end

    test "adds a place by hand", %{conn: conn, project: project} do
      {:ok, live, _html} = live(conn, ~p"/admin/p/#{project.id}/flyers")

      live
      |> form("#new-place-form",
        place: %{venue_name: "SRS Distribution", address: "Grandville, MI"}
      )
      |> render_submit()

      assert Enum.any?(
               Flyers.list_placements(project.id),
               &(&1.code == "srs-distribution-grandville")
             )
    end

    test "changes a place's status from the list", %{
      conn: conn,
      project: project,
      placement: placement
    } do
      {:ok, live, _html} = live(conn, ~p"/admin/p/#{project.id}/flyers")

      live
      |> form("#status-#{placement.id}", %{placement_id: placement.id, status: "posted"})
      |> render_change()

      assert Repo.reload(placement).status == "posted"
    end

    test "saves what the flyer says", %{conn: conn, project: project} do
      {:ok, live, _html} = live(conn, ~p"/admin/p/#{project.id}/flyers")

      live
      |> form("#flyer-form", flyer: %{footer: "ExteriorPro — built by a contractor."})
      |> render_submit()

      assert Flyers.content(Repo.reload(project)).footer == "ExteriorPro — built by a contractor."
    end

    test "won't delete a place that's been scanned", %{
      conn: conn,
      project: project,
      placement: placement
    } do
      {:ok, _} = Flyers.record_scan(placement.code)
      {:ok, live, _html} = live(conn, ~p"/admin/p/#{project.id}/flyers/#{placement.id}/edit")

      refute has_element?(live, "button[phx-click='delete_place']")
    end

    test "pages a long list, keeping ticks across pages", %{conn: conn, project: project} do
      # 60 places with the one from setup: a full first page and a short second.
      for n <- 1..59 do
        {:ok, _} =
          Flyers.create_placement(project, %{venue_name: "Supply #{n}", address: "Town #{n}, MI"})
      end

      {:ok, live, _html} = live(conn, ~p"/admin/p/#{project.id}/flyers")

      assert has_element?(live, "#placements-pages")

      assert live
             |> render()
             |> LazyHTML.from_document()
             |> LazyHTML.query("#placements tbody tr")
             |> Enum.count() == 50

      first =
        live
        |> render()
        |> LazyHTML.from_document()
        |> LazyHTML.query("#placements tbody tr")
        |> Enum.at(0)
        |> LazyHTML.attribute("id")
        |> hd()

      live |> element("##{first} input[type=checkbox]") |> render_click()

      live |> element("#placements-pages button[aria-label='Page 2']") |> render_click()

      assert live
             |> render()
             |> LazyHTML.from_document()
             |> LazyHTML.query("#placements tbody tr")
             |> Enum.count() == 10

      refute has_element?(live, "##{first}")

      live |> element("#tick-page") |> render_click()
      assert has_element?(live, "#print-flyers", "Print 11 flyers")
      assert has_element?(live, "#print-flyer-qr[href*='mode=overlay']")
      assert has_element?(live, "#print-shop-flyer[href*='mode=shop']")
    end
  end
end
