defmodule ColdForgeWeb.AdminLive.Nav do
  @moduledoc """
  Tells the admin layout which project and campaign you're in.

  The layout needs `current_path`, `current_project` and `current_market` to draw
  the tabs. None is derivable from the socket alone, so this runs `on_mount` for
  every admin LiveView instead of being repeated in each one.
  """

  import Phoenix.Component
  import Phoenix.LiveView

  alias ColdForge.{Markets, Outreach}
  alias ColdForge.Markets.Market
  alias ColdForgeWeb.AdminLive.Projects

  def on_mount(:default, params, _session, socket) do
    socket =
      socket
      |> assign_current_project(params)
      |> assign_current_market(params)
      |> Phoenix.Component.assign_new(:breadcrumbs, fn -> [] end)
      |> attach_hook(:track_path, :handle_params, &track_path/3)

    {:cont, socket}
  end

  # `:project_id` is in the route for every project-scoped page, so the tabs
  # follow the URL rather than a stored selection that could go stale.
  defp assign_current_project(socket, %{"project_id" => project_id}) do
    assign(socket, :current_project, Outreach.get_project!(project_id))
  end

  # A project's details form is one of its settings, so it gets the tabs too.
  defp assign_current_project(%{view: Projects} = socket, %{"id" => id}),
    do: assign(socket, :current_project, Outreach.get_project!(id))

  defp assign_current_project(socket, _params), do: assign(socket, :current_project, nil)

  # Inside a campaign the URL carries `:market_id`, and every list narrows to
  # its people. `base` is the prefix the working screens' links are built on —
  # the project's or the campaign's — so a link from a campaign's call list
  # opens that call inside the campaign rather than dropping you back out.
  defp assign_current_market(socket, %{"project_id" => project_id, "market_id" => market_id}) do
    market = Markets.get_market!(market_id)

    # A campaign from another project under this one's URL would show that
    # project's people under this one's name.
    if market.project_id != project_id, do: raise(Ecto.NoResultsError, queryable: Market)

    socket
    |> assign(:current_market, market)
    |> assign(:market_id, market.id)
    |> assign(:base, "/admin/p/#{project_id}/c/#{market.id}")
  end

  defp assign_current_market(socket, %{"project_id" => project_id}) do
    socket
    |> assign(:current_market, nil)
    |> assign(:market_id, nil)
    |> assign(:base, "/admin/p/#{project_id}")
  end

  defp assign_current_market(socket, _params),
    do: socket |> assign(:current_market, nil) |> assign(:market_id, nil)

  defp track_path(_params, uri, socket) do
    {:cont, assign(socket, :current_path, URI.parse(uri).path)}
  end
end
