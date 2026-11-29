defmodule ColdForgeWeb.AdminLive.Openers do
  @moduledoc """
  One campaign's personal opening lines: turning them on, reading what was
  written before it goes out, taking a bad one back, and the half-and-half
  result. See `ColdForge.Openers`.
  """
  use ColdForgeWeb, :live_view

  alias ColdForge.{Openers, Outreach}

  @statuses [
    {"written", "Line written"},
    {"nothing_specific", "Nothing specific on the site"},
    {"site_unreadable", "Site couldn't be read"},
    {"no_website", "No website"},
    {"rejected", "Line failed the checks"},
    {"removed", "Taken out by you"},
    {"control", "Plain email (the other half)"}
  ]

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    {:ok, socket |> assign(:campaign_id, id) |> load()}
  end

  defp load(socket) do
    campaign = Outreach.get_campaign!(socket.assigns.campaign_id)
    path = socket.assigns.base <> "/campaigns/#{campaign.id}"

    socket
    |> assign(:campaign, campaign)
    |> assign(:campaign_path, path)
    |> assign(:page_title, "Personal openers")
    |> assign(:breadcrumbs, [
      {"Projects", ~p"/admin/projects"},
      {socket.assigns.current_project.name, ~p"/admin/p/#{campaign.project_id}"},
      {campaign.name, path}
    ])
    |> assign(:in_email?, in_first_email?(campaign))
    |> assign(:counts, Openers.counts(campaign.id))
    |> assign(:results, Openers.results(campaign.id))
    |> assign(:written, Openers.written(campaign.id))
    |> assign(:statuses, @statuses)
  end

  defp in_first_email?(campaign) do
    case Enum.find(campaign.steps, &(&1.position == 1)) do
      nil -> false
      step -> String.contains?(step.body || "", "{{opener}}")
    end
  end

  @impl true
  def handle_event("turn_on", _params, socket) do
    {:ok, campaign} = Outreach.update_campaign(socket.assigns.campaign, %{personal_openers: true})
    queued = Openers.queue(campaign)

    {:noreply,
     socket
     |> put_flash(:info, "On. Sorting #{queued} people into halves and writing lines now.")
     |> load()}
  end

  def handle_event("turn_off", _params, socket) do
    {:ok, _} = Outreach.update_campaign(socket.assigns.campaign, %{personal_openers: false})

    {:noreply,
     socket
     |> put_flash(:info, "Off. No new lines will be written; ones already written stay.")
     |> load()}
  end

  def handle_event("remove", %{"id" => prospect_id}, socket) do
    {:ok, _} = Openers.remove(prospect_id)
    {:noreply, socket |> put_flash(:info, "Taken out. They'll get the plain email.") |> load()}
  end

  def handle_event("refresh", _params, socket), do: {:noreply, load(socket)}

  @impl true
  def render(assigns) do
    ~H"""
    <div class="grid gap-4 max-w-4xl">
      <div class="card bg-base-100 shadow-sm">
        <div class="card-body gap-3">
          <div class="flex items-start justify-between gap-3">
            <div>
              <h2 class="card-title text-base">Personal openers</h2>
              <p class="text-xs opacity-60 mt-1">
                For half of the people not emailed yet, Claude reads their website and
                writes one opening line from a fact on it. The other half get the email
                as it is, so the replies can be compared. A line is only kept if the
                words it rests on are on their site.
              </p>
            </div>
            <div class="flex gap-2 shrink-0">
              <button phx-click="refresh" class="btn btn-sm btn-ghost">Refresh</button>
              <button
                :if={!@campaign.personal_openers}
                phx-click="turn_on"
                class="btn btn-sm btn-primary"
              >
                Turn on
              </button>
              <button
                :if={@campaign.personal_openers}
                phx-click="turn_off"
                class="btn btn-sm btn-ghost"
              >
                Turn off
              </button>
            </div>
          </div>

          <div :if={!@in_email?} class="alert alert-warning text-sm">
            <.icon name="hero-exclamation-triangle" class="size-5 shrink-0" />
            <span>
              Email 1 doesn't show the line yet, so nothing written here has gone out.
              Once you've read them, put <code>{"{{opener}}"}</code>
              on a line of its own above the first paragraph. People without a line
              don't see a gap.
            </span>
          </div>

          <div class="flex flex-wrap gap-2 text-sm">
            <span
              :for={{status, label} <- @statuses}
              :if={Map.get(@counts, status, 0) > 0}
              class="badge badge-ghost"
            >
              {label}: {Map.get(@counts, status)}
            </span>
            <span :if={@counts == %{}} class="opacity-60">Nothing written yet.</span>
          </div>
        </div>
      </div>

      <div class="card bg-base-100 shadow-sm">
        <div class="card-body gap-2">
          <h2 class="card-title text-base">Replies so far</h2>
          <p class="text-xs opacity-60 -mt-1">
            First emails sent since the test started. Real replies only, not
            auto-replies. A fair read needs about a thousand in each half.
          </p>
          <table class="table table-sm">
            <thead>
              <tr>
                <th></th>
                <th>First emails sent</th>
                <th>Replied</th>
                <th>Reply rate</th>
              </tr>
            </thead>
            <tbody>
              <tr>
                <td>
                  Personal half
                  <span class="block text-xs opacity-60">
                    {@results["personal"].with_line} got a line
                  </span>
                </td>
                <td>{@results["personal"].sent}</td>
                <td>{@results["personal"].replied}</td>
                <td>{@results["personal"].rate}%</td>
              </tr>
              <tr>
                <td>Plain half</td>
                <td>{@results["control"].sent}</td>
                <td>{@results["control"].replied}</td>
                <td>{@results["control"].rate}%</td>
              </tr>
            </tbody>
          </table>
        </div>
      </div>

      <div class="card bg-base-100 shadow-sm">
        <div class="card-body gap-2">
          <h2 class="card-title text-base">Lines written ({length(@written)})</h2>
          <ul class="divide-y divide-base-200">
            <li :for={row <- @written} id={"opener-#{row.prospect.id}"} class="py-3">
              <div class="flex items-start justify-between gap-3">
                <div class="min-w-0">
                  <div class="text-xs opacity-60 truncate">
                    {row.prospect.company}
                    <a
                      :if={row.prospect.website}
                      href={row.prospect.website}
                      target="_blank"
                      rel="noopener"
                      class="link ml-1"
                    >
                      site
                    </a>
                    <span :if={row.sent?} class="badge badge-xs ml-1">sent</span>
                  </div>
                  <div class="font-medium">{row.prospect.custom_fields["opener"]}</div>
                  <div class="text-xs opacity-60 mt-1">
                    From their site: “{row.prospect.custom_fields["opener_quote"]}”
                  </div>
                </div>
                <button
                  :if={!row.sent?}
                  phx-click="remove"
                  phx-value-id={row.prospect.id}
                  class="btn btn-xs btn-ghost text-error shrink-0"
                >
                  Take out
                </button>
              </div>
            </li>
          </ul>
        </div>
      </div>
    </div>
    """
  end
end
