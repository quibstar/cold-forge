defmodule ColdForgeWeb.Layouts do
  @moduledoc """
  This module holds layouts and related functionality
  used by your application.
  """
  use ColdForgeWeb, :html

  # Embed all files in layouts/* within this module.
  # The default root.html.heex file contains the HTML
  # skeleton of your application, namely HTML headers
  # and other static content.
  embed_templates "layouts/*"

  @doc """
  Renders your app layout.

  This function is typically invoked from every template,
  and it often contains your application menu, sidebar,
  or similar.

  ## Examples

      <Layouts.app flash={@flash}>
        <h1>Content</h1>
      </Layouts.app>

  """
  attr :flash, :map, required: true, doc: "the map of flash messages"

  attr :current_scope, :map,
    default: nil,
    doc: "the current [scope](https://phoenix.hexdocs.pm/scopes.html)"

  slot :inner_block, required: true

  def app(assigns) do
    ~H"""
    <main class="px-4 py-20 sm:px-6 lg:px-8">
      <div class="mx-auto max-w-2xl space-y-4">
        {render_slot(@inner_block)}
      </div>
    </main>

    <.flash_group flash={@flash} />
    """
  end

  @doc """
  The admin shell: a slim bar with the logo, search and the account menu, then
  the page. No sidebar. `ColdForgeWeb.AdminNav` says where you are and what's
  next to it, and the odd jobs live in the account menu.

  Used as a *live_session layout* (`layout: {Layouts, :admin}`), so it renders
  `@inner_content` and receives the LiveView's assigns directly rather than
  declaring its own attrs.
  """
  def admin(assigns) do
    assigns =
      assigns
      |> assign_new(:current_scope, fn -> nil end)
      |> assign_new(:current_path, fn -> nil end)
      |> assign_new(:current_url, fn -> nil end)
      |> assign_new(:stale_page, fn -> nil end)
      |> assign_new(:current_project, fn -> nil end)
      |> assign_new(:current_market, fn -> nil end)
      |> assign_new(:breadcrumbs, fn -> [] end)
      |> assign_new(:page_title, fn -> nil end)
      |> assign_new(:page_subtitle, fn -> nil end)

    ~H"""
    <div class="h-dvh flex flex-col bg-base-200">
      <header
        id="admin-header"
        class="z-30 shrink-0 bg-base-100 border-b border-base-300 px-4 sm:px-6"
      >
        <div class="mx-auto max-w-7xl h-14 flex items-center gap-2">
          <.link navigate={~p"/admin"} id="home-link" class="flex items-center gap-2">
            <.icon name="hero-fire" class="size-6 text-primary" />
            <span class="font-bold logo-color">Cold Forge</span>
          </.link>

          <div class="flex-1"></div>

          <%!-- Global command palette trigger (⌘K). The palette itself renders
          at the bottom, outside this header, which is its own stacking context. --%>
          <button
            type="button"
            phx-click={JS.dispatch("palette:open", to: "#search-palette")}
            class="btn btn-ghost btn-sm font-normal"
          >
            <.icon name="hero-magnifying-glass" class="size-5" />
            <span class="max-sm:sr-only">Search</span>
            <kbd class="kbd kbd-sm max-sm:hidden">⌘K</kbd>
          </button>

          <div :if={@current_scope && @current_scope.user} class="dropdown dropdown-end">
            <div
              tabindex="0"
              role="button"
              id="account-menu-button"
              aria-label="Menu"
              class="btn btn-ghost btn-sm btn-square"
            >
              <.icon name="hero-bars-3" class="size-5" />
            </div>
            <ul
              tabindex="0"
              id="account-menu"
              class="dropdown-content menu w-64 mt-2 p-2 bg-base-100 rounded-box border border-base-300 z-40"
            >
              <li :for={{label, path, icon} <- menu()}>
                <.link navigate={path} class={@current_path == path && "menu-active"}>
                  <.icon name={icon} class="size-4" /> {label}
                </.link>
              </li>
              <%!-- A plain link in a new tab: the dashboard is its own app,
              with no way back to this one, so it opens beside it. --%>
              <li>
                <a href={~p"/admin/oban"} id="nav-job-queues" target="_blank" rel="noopener">
                  <.icon name="hero-queue-list" class="size-4" /> Job queues
                </a>
              </li>
              <li>
                <.link navigate={~p"/users/settings"}>
                  <.icon name="hero-cog-8-tooth" class="size-4" /> Account settings
                </.link>
              </li>
              <li>
                <.link href={~p"/users/log-out"} method="delete">
                  <.icon name="hero-arrow-right-start-on-rectangle" class="size-4" /> Log out
                </.link>
              </li>
              <li class="menu-disabled px-3 pt-2 text-xs break-all">{@current_scope.user.email}</li>
              <li class="px-3 py-2">
                <div class="p-0 hover:bg-transparent"><.theme_toggle /></div>
              </li>
            </ul>
          </div>
        </div>
      </header>

      <%!-- Shown while the browser still has the stylesheet from before a deploy,
      so it may only use classes that were already in use. --%>
      <div
        :if={@stale_page == :notice}
        id="update-notice"
        role="status"
        class="shrink-0 bg-base-100 border-b border-base-300 px-4 sm:px-6"
      >
        <div class="mx-auto max-w-7xl py-2 flex items-center gap-2">
          <p class="flex-1 text-sm">
            Cold Forge was updated. Finish what you're typing, then refresh.
          </p>
          <.link href={@current_url} class="btn btn-primary btn-sm">Refresh</.link>
        </div>
      </div>

      <main class="flex-1 overflow-y-auto px-4 sm:px-6 py-5">
        <div class="mx-auto max-w-7xl">
          <.flash_group flash={@flash} />
          <ColdForgeWeb.AdminNav.place
            project={@current_project}
            market={@current_market}
            current_path={@current_path}
            page_title={@page_title}
            page_subtitle={@page_subtitle}
            breadcrumbs={@breadcrumbs}
          />
          {@inner_content}
        </div>
      </main>

      <.live_component module={ColdForgeWeb.SearchPalette} id="search-palette" />
    </div>
    """
  end

  # Pages that belong to no one project.
  defp menu do
    [
      {"Projects", ~p"/admin", "hero-squares-2x2"},
      {"Daily report", ~p"/admin/report", "hero-clipboard-document-check"},
      {"Blocked emails", ~p"/admin/suppressions", "hero-no-symbol"},
      {"How this works", ~p"/admin/guide", "hero-book-open"}
    ]
  end

  @doc """
  Shows the flash group with standard titles and content.

  ## Examples

      <.flash_group flash={@flash} />
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"

  def flash_group(assigns) do
    ~H"""
    <div id={@id} aria-live="polite">
      <.flash kind={:info} flash={@flash} />
      <.flash kind={:error} flash={@flash} />

      <.flash
        id="client-error"
        kind={:error}
        title={gettext("We can't find the internet")}
        phx-disconnected={
          show(".phx-client-error #client-error")
          |> JS.remove_attribute("hidden", to: ".phx-client-error #client-error")
        }
        phx-connected={hide("#client-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>

      <.flash
        id="server-error"
        kind={:error}
        title={gettext("Something went wrong!")}
        phx-disconnected={
          show(".phx-server-error #server-error")
          |> JS.remove_attribute("hidden", to: ".phx-server-error #server-error")
        }
        phx-connected={hide("#server-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>
    </div>
    """
  end

  @doc """
  Provides dark vs light theme toggle based on themes defined in app.css.

  See <head> in root.html.heex which applies the theme before page load.
  """
  def theme_toggle(assigns) do
    ~H"""
    <div class="card relative flex flex-row items-center border-2 border-base-300 bg-base-300 rounded-full">
      <div class="absolute w-1/3 h-full rounded-full border-1 border-base-200 bg-base-100 brightness-200 left-0 [[data-theme=light]_&]:left-1/3 [[data-theme=dark]_&]:left-2/3 [[data-theme-source=system]_&]:!left-0 transition-[left]" />

      <button
        class="flex p-2 cursor-pointer w-1/3"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="system"
      >
        <.icon name="hero-computer-desktop-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>

      <button
        class="flex p-2 cursor-pointer w-1/3"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="light"
      >
        <.icon name="hero-sun-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>

      <button
        class="flex p-2 cursor-pointer w-1/3"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="dark"
      >
        <.icon name="hero-moon-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>
    </div>
    """
  end
end
