defmodule ColdForgeWeb.AdminLiveTest do
  @moduledoc """
  Walks every admin screen. A route that 404s or a LiveView that raises on
  mount is invisible until somebody clicks it, which is exactly the failure
  these catch.
  """
  use ColdForgeWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import ColdForge.AccountsFixtures
  import ColdForge.OutreachFixtures

  alias ColdForge.Outreach
  alias ColdForge.Outreach.Project

  setup %{conn: conn} do
    project = project_fixture(name: "ExteriorPro")
    campaign = campaign_fixture(project)
    step = step_fixture(campaign)
    prospect = prospect_fixture(project, first_name: "Dana", company: "Northside Siding")

    %{
      conn: log_in_user(conn, user_fixture()),
      project: project,
      campaign: campaign,
      step: step,
      prospect: prospect
    }
  end

  test "the admin requires a signed-in operator" do
    conn = Phoenix.ConnTest.build_conn()
    assert {:error, {:redirect, %{to: "/users/log-in"}}} = live(conn, ~p"/admin")
  end

  test "the front page says what's waiting in each project", ctx do
    prospect_fixture(ctx.project, company: "Herbert Roofing", phone: "616-555-0100")
    quiet = project_fixture(name: "Quiet")
    resting = project_fixture(name: "A resting one", active: false)

    for path <- [~p"/admin", ~p"/admin/projects"] do
      {:ok, view, _html} = live(ctx.conn, path)
      calls = ~s|#to-do-#{ctx.project.id} a[href="/admin/p/#{ctx.project.id}/calls"]|
      assert has_element?(view, calls, "1 person ready to call")
      assert has_element?(view, "#to-do-#{quiet.id}", "Nothing is waiting")
      assert has_element?(view, "#project-#{resting.id}", "Paused")
    end
  end

  test "pausing a project, from its settings", ctx do
    {:ok, view, _html} = live(ctx.conn, ~p"/admin/projects/#{ctx.project.id}/edit")
    view |> element("#toggle-active") |> render_click()
    refute Outreach.get_project!(ctx.project.id).active
    view |> element("#toggle-active", "Start") |> render_click()
    assert Outreach.get_project!(ctx.project.id).active
  end

  test "there's no sidebar, and the odd jobs are in the menu", ctx do
    {:ok, view, _html} = live(ctx.conn, ~p"/admin")
    refute has_element?(view, "aside")

    for path <- [~p"/admin/report", ~p"/admin/suppressions", ~p"/admin/guide", ~p"/admin/oban"],
        do: assert(has_element?(view, ~s|#account-menu a[href="#{path}"]|))
  end

  test "every destination renders", ctx do
    paths = [
      ~p"/admin",
      ~p"/admin/projects",
      ~p"/admin/projects/new",
      ~p"/admin/suppressions",
      ~p"/admin/guide",
      ~p"/admin/p/#{ctx.project.id}/prospects",
      ~p"/admin/p/#{ctx.project.id}/prospects/new",
      ~p"/admin/p/#{ctx.project.id}/prospects/#{ctx.prospect.id}/edit",
      ~p"/admin/p/#{ctx.project.id}/prospects/import",
      ~p"/admin/p/#{ctx.project.id}",
      ~p"/admin/p/#{ctx.project.id}/c/new",
      ~p"/admin/p/#{ctx.project.id}/campaigns",
      ~p"/admin/p/#{ctx.project.id}/campaigns/new",
      ~p"/admin/p/#{ctx.project.id}/campaigns/#{ctx.campaign.id}",
      ~p"/admin/p/#{ctx.project.id}/campaigns/#{ctx.campaign.id}/people",
      ~p"/admin/p/#{ctx.project.id}/campaigns/#{ctx.campaign.id}/emails/new",
      ~p"/admin/p/#{ctx.project.id}/campaigns/#{ctx.campaign.id}/emails/#{ctx.step.id}",
      ~p"/admin/p/#{ctx.project.id}/calls",
      ~p"/admin/p/#{ctx.project.id}/activity"
    ]

    for path <- paths do
      assert {:ok, _view, _html} = live(ctx.conn, path), "#{path} failed to render"
    end
  end

  describe "navigating into a project" do
    test "the projects list links into each project", ctx do
      {:ok, _view, html} = live(ctx.conn, ~p"/admin/projects")
      assert html =~ ~s|href="/admin/p/#{ctx.project.id}"|
    end

    test "every page of a project is under one of five tabs", ctx do
      base = "/admin/p/#{ctx.project.id}"

      for {path, tab} <- [
            {base, "Campaigns"},
            {base <> "/c/new", "Campaigns"},
            {base <> "/campaigns/#{ctx.campaign.id}", "Campaigns"},
            {base <> "/prospects", "People"},
            {base <> "/prospects/#{ctx.prospect.id}/edit", "People"},
            {base <> "/prospects/do-not-contact", "People"},
            {base <> "/sourcing", "People"},
            {base <> "/calls/#{ctx.prospect.id}", "Calls"},
            {base <> "/replies", "Inbox"},
            {base <> "/contacts", "Inbox"},
            {"/admin/projects/#{ctx.project.id}/edit", "Settings"},
            {base <> "/scripts", "Settings"},
            {base <> "/flyers", "Settings"},
            {base <> "/surveys", "Settings"}
          ] do
        {:ok, view, _html} = live(ctx.conn, path)
        assert has_element?(view, "#place h1", ctx.project.name)
        tabs = view |> render() |> LazyHTML.from_document() |> LazyHTML.query("#place-tabs a")
        assert Enum.count(tabs) == 5

        assert has_element?(view, "#place-tabs a[aria-current=page]", tab),
               "#{path} should be under #{tab}"
      end
    end

    test "a page inside a tab says what it is", ctx do
      base = "/admin/p/#{ctx.project.id}"
      {:ok, view, _html} = live(ctx.conn, base <> "/prospects")
      refute has_element?(view, "#page-heading")
      {:ok, view, _html} = live(ctx.conn, base <> "/campaigns/#{ctx.campaign.id}")
      assert has_element?(view, "#page-heading h2", ctx.campaign.name)
    end

    test "editing a project has a way back to the list", ctx do
      for path <- [~p"/admin/projects/new", ~p"/admin/projects/#{ctx.project.id}/edit"] do
        {:ok, _view, html} = live(ctx.conn, path)

        assert html =~ ~s|href="/admin/projects"|,
               "#{path} has no breadcrumb back to the project list"
      end
    end

    test "the trail down to an email says where you are", ctx do
      {:ok, _view, html} =
        live(
          ctx.conn,
          ~p"/admin/p/#{ctx.project.id}/campaigns/#{ctx.campaign.id}/emails/#{ctx.step.id}"
        )

      assert html =~ "Projects"
      assert html =~ ctx.project.name
      assert html =~ ctx.campaign.name
      assert html =~ "Email 1"
    end
  end

  describe "search palette" do
    test "finds a prospect from anywhere, not just its own project", ctx do
      {:ok, view, _html} = live(ctx.conn, ~p"/admin/suppressions")

      # The header's button hands over to the palette's own script, which sends
      # this. The click itself is covered in test/browser.
      assert has_element?(view, "header button[phx-click*='palette:open']", "Search")
      html = view |> with_target("#search-palette") |> render_hook("open")

      assert html =~ "Search everything"

      html =
        view
        |> form("#search-palette-form", %{"q" => "Northside"})
        |> render_change()

      assert html =~ "Dana Rivera"
      assert html =~ "Northside Siding"
    end
  end

  describe "campaign editor" do
    test "refuses to start a campaign with no emails", ctx do
      empty = campaign_fixture(ctx.project, name: "Empty")
      {:ok, view, _html} = live(ctx.conn, ~p"/admin/p/#{ctx.project.id}/campaigns/#{empty.id}")

      html = view |> element("button", "Start") |> render_click()

      assert html =~ "Write at least one email"
      assert Outreach.get_campaign!(empty.id).status == "draft"
    end

    test "previews the email as it will actually be sent", ctx do
      {:ok, _view, html} =
        live(
          ctx.conn,
          ~p"/admin/p/#{ctx.project.id}/campaigns/#{ctx.campaign.id}/emails/#{ctx.step.id}"
        )

      # Merge tags resolved, not shown raw.
      assert html =~ "Quick question about Northside Siding"
      assert html =~ "Hi Dana,"
      # The link shows where it actually goes, and the compliance footer that
      # gets added on send is there too.
      assert html =~ "https://exteriorpro.io/demo"
      refute html =~ "/c/preview"
      assert html =~ "Unsubscribe"
    end

    test "a drip can send from its own address, and blank goes back to the project's", ctx do
      path = ~p"/admin/p/#{ctx.project.id}/campaigns/#{ctx.campaign.id}"
      {:ok, view, html} = live(ctx.conn, path)

      assert html =~ "Leave blank to use the project&#39;s address (kris@exteriorpro.io)"
      assert view |> element("#sending-from") |> render() =~ "kris@exteriorpro.io"

      html =
        view
        |> form("#campaign-from-form", campaign: %{from_email: "not an address"})
        |> render_submit()

      assert html =~ "must be a valid email"
      assert Outreach.get_campaign!(ctx.campaign.id).from_email == nil

      view
      |> form("#campaign-from-form", campaign: %{from_email: "kris@get.exteriorpro.io"})
      |> render_submit()

      assert Outreach.get_campaign!(ctx.campaign.id).from_email == "kris@get.exteriorpro.io"
      assert view |> element("#sending-from") |> render() =~ "kris@get.exteriorpro.io"

      # The preview shows the address it will really go out from.
      {:ok, _view, html} = live(ctx.conn, path <> "/emails/#{ctx.step.id}")
      assert html =~ "From Kris Utter &lt;kris@get.exteriorpro.io&gt;"

      view |> form("#campaign-from-form", campaign: %{from_email: ""}) |> render_submit()
      assert Outreach.get_campaign!(ctx.campaign.id).from_email == nil
    end

    test "a new sequence can be given its own address", ctx do
      {:ok, view, html} = live(ctx.conn, ~p"/admin/p/#{ctx.project.id}/campaigns/new")
      assert html =~ "Send from (optional)"

      view
      |> form("#campaign-form",
        campaign: %{name: "Warm-up", from_email: "kris@get.exteriorpro.io"}
      )
      |> render_submit()

      campaign = Enum.find(Outreach.list_campaigns(ctx.project.id), &(&1.name == "Warm-up"))
      assert campaign.from_email == "kris@get.exteriorpro.io"
    end
  end

  describe "email preview" do
    test "previewing a step from the campaign page shows the sent form", ctx do
      {:ok, view, html} =
        live(ctx.conn, ~p"/admin/p/#{ctx.project.id}/campaigns/#{ctx.campaign.id}")

      refute html =~ "Plain-text part"

      html = view |> element("button[phx-click='preview_email']") |> render_click()

      # Merge tags resolved, the link pointing at its real destination, footer
      # attached — the whole point of previewing rather than re-reading the body.
      assert html =~ "Quick question about Northside Siding"
      assert html =~ "https://exteriorpro.io/demo"
      refute html =~ "/c/preview"
      assert html =~ "Unsubscribe"

      html = view |> element("button[phx-click='close_preview']") |> render_click()
      refute html =~ "modal-open"
    end
  end

  describe "project branding" do
    test "an uploaded logo becomes an absolute URL in the email", ctx do
      {:ok, project} =
        Outreach.update_project(ctx.project, %{
          logo_path: "/uploads/logos/abc.png",
          brand_color: "#0f766e"
        })

      # A mail client fetches this from the open internet with no page to
      # resolve a relative path against.
      assert Project.logo_src(project, "https://cold.example") ==
               "https://cold.example/uploads/logos/abc.png"
    end

    test "an uploaded logo wins over a typed URL", ctx do
      {:ok, project} =
        Outreach.update_project(ctx.project, %{
          logo_url: "https://elsewhere.example/old.png",
          logo_path: "/uploads/logos/new.png"
        })

      assert Project.logo_src(project, "https://cold.example") =~ "new.png"
    end
  end

  describe "survey preview" do
    setup ctx do
      {:ok, survey} =
        ColdForge.Survey.create_survey(%{project_id: ctx.project.id, name: "What hurts"})

      {:ok, _q} =
        ColdForge.Survey.create_question(survey, %{
          "position" => 1,
          "kind" => "choice",
          "prompt" => "Worst bit?",
          "options" => "Scheduling\nInvoicing"
        })

      %{survey: survey}
    end

    test "shows the real answer page, inert", ctx do
      conn = get(ctx.conn, ~p"/admin/p/#{ctx.project.id}/surveys/#{ctx.survey.id}/preview")
      html = html_response(conn, 200)

      assert html =~ "Worst bit?"
      assert html =~ "Scheduling"
      # The recipient arrives having clicked an answer, so it starts selected.
      assert html =~ "checked"
      # And nothing here can be submitted.
      assert html =~ "disabled"
      assert html =~ "nothing is recorded"
    end

    test "previewing records no answer and creates no link", ctx do
      get(ctx.conn, ~p"/admin/p/#{ctx.project.id}/surveys/#{ctx.survey.id}/preview")

      assert ColdForge.Survey.answered_count(ctx.survey.id) == 0
      assert ColdForge.Repo.aggregate(ColdForge.Survey.Link, :count) == 0
    end

    test "the preview needs a signed-in operator", ctx do
      conn = Phoenix.ConnTest.build_conn()
      conn = get(conn, ~p"/admin/p/#{ctx.project.id}/surveys/#{ctx.survey.id}/preview")

      assert redirected_to(conn) == ~p"/users/log-in"
    end
  end

  describe "markup that browsers reject" do
    # A `<select>` may only contain `<option>` and `<optgroup>`. Anything else —
    # a hidden input, most temptingly — is dropped by the parser along with
    # every option that follows it, leaving an empty dropdown. It looks like
    # valid markup in a string assertion, which is why this checks structure.
    test "no select contains an input", ctx do
      paths = [
        ~p"/admin/p/#{ctx.project.id}/prospects",
        ~p"/admin/p/#{ctx.project.id}/campaigns/#{ctx.campaign.id}/emails/new",
        ~p"/admin/projects/new"
      ]

      for path <- paths do
        {:ok, _view, html} = live(ctx.conn, path)
        assert_selects_are_clean(html, path)
      end
    end

    test "the CSV column mapping renders options inside its selects", ctx do
      # Five columns plus "not in this file" is six choices: a select.
      html =
        upload_csv(ctx, "Email,First Name,Last Name,Company,Phone\nsam@example.com,Sam,R,Co,1\n")

      assert_selects_are_clean(html, "import mapping")

      # And the guessed column is actually offered, pre-selected.
      assert html =~ ~r{<option(?=[^>]*\bselected)(?=[^>]*value="0")[^>]*>\s*Email\s*</option>}
    end

    test "a narrow file's column mapping is radio buttons", ctx do
      # Two columns plus "not in this file" is three choices — under five, so
      # radios rather than a select that hides them.
      html = upload_csv(ctx, "Email,First Name\nsam@example.com,Sam\n")

      refute html =~ ~r{<select[^>]*name="index"}
      assert html =~ ~r{id="map-email-index_0"[^>]*checked}
    end
  end

  defp upload_csv(ctx, csv) do
    {:ok, view, _html} = live(ctx.conn, ~p"/admin/p/#{ctx.project.id}/prospects/import")

    entry =
      file_input(view, "#csv-upload-form", :csv, [
        %{name: "leads.csv", content: csv, type: "text/csv"}
      ])

    render_upload(entry, "leads.csv")
    view |> element("#csv-upload-form") |> render_submit()
  end

  # Every `<select>` must still contain its options once the HTML has been
  # parsed. Checking for a stray `<input>` inside one does not work: the parser
  # has already ejected it — along with every option after it — which is
  # precisely the damage. An empty select is what that damage looks like.
  defp assert_selects_are_clean(html, where) do
    ~r{<select\b[^>]*>(.*?)</select>}s
    |> Regex.scan(html, capture: :all_but_first)
    |> Enum.each(fn [inner] ->
      assert inner =~ ~r{<option\b},
             "a <select> on #{where} rendered with no options — something invalid inside it " <>
               "(an <input>, most likely) made the parser drop them"
    end)
  end

  describe "multi-line placeholders" do
    # In HEEx a plain attribute is literal text, so `placeholder="a\nb"` puts a
    # backslash and an n in front of the user rather than a line break — and
    # then teaches them to type it. An Elixir expression is interpreted.
    test "render as newlines, not as a backslash and an n", ctx do
      {:ok, _view, html} = live(ctx.conn, ~p"/admin/projects/#{ctx.project.id}/edit")

      refute html =~ ~S(placeholder="Kris Utter\n)
      assert html =~ "Kris Utter\nExteriorPro"
    end

    test "no placeholder anywhere carries a literal escape", ctx do
      paths = [
        ~p"/admin/projects/new",
        ~p"/admin/projects/#{ctx.project.id}/edit",
        ~p"/admin/p/#{ctx.project.id}/prospects/new",
        ~p"/admin/p/#{ctx.project.id}/campaigns/new",
        ~p"/admin/p/#{ctx.project.id}/campaigns/#{ctx.campaign.id}/emails/new"
      ]

      for path <- paths do
        {:ok, _view, html} = live(ctx.conn, path)

        refute html =~ ~r/placeholder="[^"]*\\n/,
               "a placeholder on #{path} contains a literal \\n instead of a line break"
      end
    end
  end

  describe "csv import" do
    test "walks upload, mapping and review without writing until committed", ctx do
      {:ok, view, html} = live(ctx.conn, ~p"/admin/p/#{ctx.project.id}/prospects/import")
      assert html =~ "Drop a CSV here"

      csv = """
      Email,First Name,Company,Roof Type
      marcus@webbroofing.com,Marcus,Webb Roofing,Asphalt
      dana@northsidesiding.com,Dana,Northside,Metal
      """

      entry =
        file_input(view, "#csv-upload-form", :csv, [
          %{name: "leads.csv", content: csv, type: "text/csv"}
        ])

      render_upload(entry, "leads.csv")
      html = view |> element("#csv-upload-form") |> render_submit()

      # Mapping step: guessed from the headers.
      assert html =~ "Map the columns"
      assert html =~ "Roof Type"

      before = length(Outreach.list_prospects(ctx.project.id))
      html = view |> element("button", "Review import") |> render_click()

      # Review step reports what *would* happen, having written nothing.
      assert html =~ "Will be added"
      assert length(Outreach.list_prospects(ctx.project.id)) == before

      view |> element("button[phx-click='commit']") |> render_click()

      emails = Outreach.list_prospects(ctx.project.id) |> Enum.map(& &1.email)
      assert "marcus@webbroofing.com" in emails
      assert "dana@northsidesiding.com" in emails

      # Unmapped columns survive the round trip as merge-tag data.
      marcus =
        Enum.find(
          Outreach.list_prospects(ctx.project.id),
          &(&1.email == "marcus@webbroofing.com")
        )

      assert marcus.custom_fields == %{"roof_type" => "Asphalt"}
    end
  end

  test "the guide renders", ctx do
    {:ok, _view, html} = live(ctx.conn, ~p"/admin/guide")
    assert html =~ "How this works"
    assert html =~ "Do not contact"
  end

  describe "trade filter" do
    setup %{project: project} do
      roofer =
        prospect_fixture(project,
          company: "Peak Roofers",
          industry: "roofers",
          phone: "6165550111"
        )

      glass =
        prospect_fixture(project,
          company: "Clear Glass",
          industry: "window and glass",
          phone: "6165550112"
        )

      %{roofer: roofer, glass: glass}
    end

    test "narrows the prospect list", %{conn: conn, project: project} do
      {:ok, live, _} = live(conn, ~p"/admin/p/#{project.id}/prospects")
      assert has_element?(live, "#prospect-trade")

      live
      |> form("#prospect-filters", %{search: "", status: "all", trade: "roofing"})
      |> render_change()

      assert render(live) =~ "Peak Roofers"
      refute render(live) =~ "Clear Glass"
    end

    test "narrows the call queue", %{conn: conn, project: project} = ctx do
      {:ok, live, _} = live(conn, ~p"/admin/p/#{project.id}/calls")
      assert has_element?(live, "#queue-#{ctx.roofer.id}")

      live |> form("#call-trade-filter", %{trade: "window and glass"}) |> render_change()

      assert has_element?(live, "#queue-#{ctx.glass.id}")
      refute has_element?(live, "#queue-#{ctx.roofer.id}")
    end
  end

  describe "prospects" do
    test "unsubscribing from the list suppresses globally", ctx do
      {:ok, view, _html} = live(ctx.conn, ~p"/admin/p/#{ctx.project.id}/prospects")

      view
      |> element("button[phx-value-id='#{ctx.prospect.id}']", "Unsubscribe")
      |> render_click()

      assert Outreach.suppressed?(ctx.prospect.email)
    end

    test "search filters the list", ctx do
      prospect_fixture(ctx.project, first_name: "Zed", company: "Zenith Gutters")
      {:ok, view, _html} = live(ctx.conn, ~p"/admin/p/#{ctx.project.id}/prospects")

      html =
        view
        |> form("#prospect-filters", %{"search" => "Zenith", "status" => "all"})
        |> render_change()

      assert html =~ "Zenith Gutters"
      refute html =~ "Northside Siding"
    end
  end

  test "the daily report shows each project's drips and sending addresses", %{
    conn: conn,
    campaign: campaign
  } do
    {:ok, _} = Outreach.activate_campaign(Outreach.get_campaign!(campaign.id))

    {:ok, view, html} = live(conn, ~p"/admin/report")
    assert html =~ "Daily report"
    assert has_element?(view, "#addresses", "exteriorpro.io")
    assert has_element?(view, "section", campaign.name)
  end

  test "the report's period and project filters change the URL and the window", %{
    conn: conn,
    project: project
  } do
    other = project_fixture(name: "Furizzma", from_email: "hello@hello.furizzma.com")
    {:ok, view, _html} = live(conn, ~p"/admin/report")

    view
    |> element("#report-filters")
    |> render_change(%{"range" => "last_month", "project" => project.id})

    assert_patch(view, ~p"/admin/report?#{%{"project" => project.id, "range" => "last_month"}}")
    refute has_element?(view, "#addresses", "hello.furizzma.com")

    {:ok, view, _html} =
      live(
        conn,
        ~p"/admin/report?#{%{"range" => "custom", "from" => "2026-10-01", "to" => "2026-10-31"}}"
      )

    assert has_element?(view, "input[name=from][value='2026-10-01']")
    assert has_element?(view, "#addresses", "hello.furizzma.com")
    assert other.id
  end

  test "the shared pages don't say trades: a venue list has none", %{conn: conn} do
    project = project_fixture(name: "Venues wording test")
    prospect_fixture(project, company: "The Tip Top", phone: "616-555-0101", industry: "bar")
    prospect_fixture(project, company: "Pyramid", phone: "616-555-0102", industry: "music venue")

    for page <- ~w(calls postcards prospects sourcing/new flyers) do
      {:ok, view, _html} = live(conn, "/admin/p/#{project.id}/#{page}")
      text = view |> render() |> LazyHTML.from_document() |> LazyHTML.text()
      refute text =~ ~r/\btrades?\b/i, "#{page} says trade"
    end

    {:ok, calls, _html} = live(conn, ~p"/admin/p/#{project.id}/calls")
    assert has_element?(calls, "#call-trade-filter", "All")
  end
end
