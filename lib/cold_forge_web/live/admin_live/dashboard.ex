defmodule ColdForgeWeb.AdminLive.Dashboard do
  @moduledoc """
  The front page: every project, and what's waiting on you in each.
  """
  use ColdForgeWeb, :live_view

  import ColdForgeWeb.ToDo

  alias ColdForge.{Markets, Outreach}

  @impl true
  def mount(_params, _session, socket) do
    # Paused ones last; by name within each, as the list comes.
    projects = Outreach.list_projects() |> Enum.sort_by(&(not &1.active))

    {:ok,
     socket
     |> assign(:page_title, "Projects")
     |> assign(:projects, projects)
     |> assign(:to_do, Map.new(projects, &{&1.id, Markets.to_do(&1.id)}))
     |> assign(:sending, Map.new(projects, &{&1.id, Markets.sending_count(&1.id)}))}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div :if={@projects == []} class="card bg-base-100 shadow-sm">
      <div class="card-body items-center text-center py-16">
        <h2 class="card-title">No projects yet</h2>
        <p class="text-base-content/60 max-w-md">
          A project is one business or idea. It has its own people, campaigns and
          sending address.
        </p>
        <.link navigate={~p"/admin/projects/new"} class="btn btn-primary mt-4">New project</.link>
      </div>
    </div>

    <div id="projects" class="grid gap-4 md:grid-cols-2 xl:grid-cols-3">
      <div :for={project <- @projects} id={"project-#{project.id}"} class="card bg-base-100 shadow-sm">
        <div class="card-body gap-3">
          <div class="flex items-start justify-between gap-2">
            <h2 class="text-lg font-semibold min-w-0">
              <.link navigate={~p"/admin/p/#{project.id}"} class="hover:text-primary break-words">
                {project.name}
              </.link>
            </h2>
            <span :if={not project.active} class="badge badge-ghost shrink-0">Paused</span>
          </div>

          <.to_do
            id={"to-do-#{project.id}"}
            base={~p"/admin/p/#{project.id}"}
            counts={@to_do[project.id]}
          />

          <div class="flex items-center justify-between gap-2 mt-auto pt-2">
            <span class="text-sm text-base-content/60">{sending(@sending[project.id])}</span>
            <.link navigate={~p"/admin/p/#{project.id}"} class="btn btn-sm btn-primary">
              Open<span class="sr-only">{project.name}</span>
            </.link>
          </div>
        </div>
      </div>
    </div>

    <.link :if={@projects != []} navigate={~p"/admin/projects/new"} class="btn btn-ghost mt-4">
      <.icon name="hero-plus" class="size-4" /> New project
    </.link>
    """
  end

  defp sending(0), do: "No emails sending"
  defp sending(1), do: "1 email sequence sending"
  defp sending(n), do: "#{n} email sequences sending"
end
