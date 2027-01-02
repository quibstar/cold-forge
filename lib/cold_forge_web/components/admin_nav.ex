defmodule ColdForgeWeb.AdminNav do
  @moduledoc """
  Where you are in the admin, and the few places you can go from there.

  Three steps down: Projects, one project, one campaign. Each shows its name,
  one row of tabs, and under the open tab a short row of the pages in it. The
  layout renders this, so every page has it and none of them has to ask.
  """
  use ColdForgeWeb, :html

  attr :project, :map, default: nil
  attr :market, :map, default: nil
  attr :current_path, :string, default: nil
  attr :page_title, :string, default: nil
  attr :page_subtitle, :string, default: nil
  attr :breadcrumbs, :list, default: []

  def place(%{project: nil} = assigns) do
    ~H"""
    <div :if={@page_title} class="mb-6">
      <.trail crumbs={@breadcrumbs} id="trail" />
      <h1 class="text-2xl font-bold">{@page_title}</h1>
      <p :if={@page_subtitle not in [nil, ""]} class="text-sm text-base-content/60 mt-0.5">
        {@page_subtitle}
      </p>
    </div>
    """
  end

  def place(assigns) do
    tabs = tabs(assigns.project, assigns.market)
    {tab, page} = find(tabs, assigns.current_path)
    name = if assigns.market, do: assigns.market.name, else: assigns.project.name
    known = Enum.flat_map(tabs, fn t -> Enum.map(t.pages, & &1.path) end)

    above =
      if assigns.market,
        do: [{assigns.project.name, project_path(assigns.project)}],
        else: []

    assigns =
      assigns
      |> assign(:name, name)
      |> assign(:tabs, tabs)
      |> assign(:tab, tab)
      |> assign(:page, page)
      |> assign(:above, [{"Projects", ~p"/admin/projects"} | above])
      # A tab's own page is already named by its tab; anything deeper (one
      # email, one person) says what it is.
      |> assign(:deeper?, assigns.current_path not in known and assigns.page_title != name)
      |> assign(
        :back,
        Enum.reject(assigns.breadcrumbs, fn {_label, path} ->
          path in [~p"/admin/projects", project_path(assigns.project) | known]
        end)
      )

    ~H"""
    <div id="place" class="mb-6">
      <.trail crumbs={@above} id="trail" />
      <h1 class="text-2xl font-bold break-words">{@name}</h1>

      <nav
        id="place-tabs"
        aria-label={@name}
        class="tabs tabs-border mt-3 flex-nowrap overflow-x-auto"
      >
        <.link
          :for={t <- @tabs}
          navigate={hd(t.pages).path}
          aria-current={t == @tab && "page"}
          class={[
            "tab shrink-0 max-sm:px-2 sm:text-base",
            if(t == @tab,
              do: "tab-active text-primary font-semibold",
              else: "text-base-content/70"
            )
          ]}
        >
          {t.label}
        </.link>
      </nav>

      <nav
        :if={@tab && length(@tab.pages) > 1}
        id="place-pages"
        aria-label={@tab.label}
        class="flex flex-wrap gap-1 mt-3"
      >
        <.link
          :for={p <- @tab.pages}
          navigate={p.path}
          aria-current={p == @page && "page"}
          class={[
            "btn btn-sm shrink-0 rounded-full",
            if(p == @page, do: "btn-active", else: "btn-ghost font-normal")
          ]}
        >
          {p.label}
        </.link>
      </nav>

      <div :if={@deeper?} id="page-heading" class="mt-5">
        <.trail crumbs={@back} id="page-trail" />
        <h2 class="text-xl font-semibold break-words">{@page_title}</h2>
      </div>
    </div>
    """
  end

  attr :crumbs, :list, required: true
  attr :id, :string, required: true

  defp trail(assigns) do
    ~H"""
    <nav
      :if={@crumbs != []}
      id={@id}
      aria-label="Breadcrumb"
      class="flex flex-wrap items-center gap-1 text-sm text-base-content/60 mb-1"
    >
      <span :for={{{label, path}, i} <- Enum.with_index(@crumbs)} class="flex items-center gap-1">
        <span :if={i > 0} aria-hidden="true">/</span>
        <.link navigate={path} class="link link-hover">{label}</.link>
      </span>
    </nav>
    """
  end

  defp project_path(project), do: ~p"/admin/p/#{project.id}"

  @doc """
  The tabs of a project, or of one of its campaigns. A tab opens its first
  page. `also` names pages reached from that one rather than from a menu, so
  its tab stays lit on them.
  """
  def tabs(project, nil) do
    base = project_path(project)

    [
      tab("Campaigns", [
        page("Campaigns", base,
          also: ["/c", "/campaigns", "/postcards", "/activity"] |> Enum.map(&(base <> &1))
        ),
        page("Social", base <> "/social")
      ]),
      tab("People", [
        page("Everyone", base <> "/prospects"),
        page("Find people", base <> "/sourcing"),
        page("Do not contact", base <> "/prospects/do-not-contact")
      ]),
      tab("Calls", [page("Calls", base <> "/calls")]),
      tab("Inbox", [
        page("Replies", base <> "/replies"),
        page("Contacts", base <> "/contacts")
      ]),
      # What every campaign in the project shares.
      tab("Settings", [
        page("Details", ~p"/admin/projects/#{project.id}/edit"),
        page("Call scripts", base <> "/scripts"),
        page("Default flyer", base <> "/flyers"),
        page("Surveys", base <> "/surveys")
      ])
    ]
  end

  def tabs(project, market) do
    base = ~p"/admin/p/#{project.id}/c/#{market.id}"

    [
      tab("People", [
        page("Everyone", base <> "/prospects"),
        page("Find people", base <> "/sourcing")
      ]),
      tab("Outreach", [
        page("What's next", base, also: [base <> "/edit"]),
        page("Emails", base <> "/campaigns"),
        page("Calls", base <> "/calls"),
        page("Postcards", base <> "/postcards"),
        page("Flyers", base <> "/flyers")
      ]),
      tab("Results", [
        page("Summary", base <> "/results"),
        page("Replies", base <> "/replies"),
        page("Contacts", base <> "/contacts"),
        page("Sent emails", base <> "/activity")
      ])
    ]
  end

  defp tab(label, pages), do: %{label: label, pages: pages}

  defp page(label, path, opts \\ []),
    do: %{label: label, path: path, also: Keyword.get(opts, :also, [])}

  # The page whose address covers the most of this one, so the project's own
  # address, which starts all the others, only wins on its own page.
  defp find(tabs, path) do
    for(t <- tabs, p <- t.pages, score = score(p, path), do: {score, t, p})
    |> Enum.max_by(&elem(&1, 0), fn -> {0, nil, nil} end)
    |> then(fn {_score, t, p} -> {t, p} end)
  end

  defp score(_page, nil), do: nil

  defp score(page, path) do
    [page.path | page.also]
    |> Enum.filter(&(path == &1 or (&1 != root(page) and String.starts_with?(path, &1 <> "/"))))
    |> Enum.map(&String.length/1)
    |> Enum.max(fn -> nil end)
  end

  # A page with `also` is a front page: only its own address counts as it.
  defp root(%{also: []}), do: nil
  defp root(%{path: path}), do: path
end
