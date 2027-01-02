defmodule ColdForgeWeb.AdminLive.MarketShow do
  @moduledoc """
  A campaign's two front pages. "What's next" has each way of reaching people
  and where it stands; "Summary" has the numbers. Renaming and deleting live
  here too.

  Deleting a campaign only removes the label. Its searches and sequences stay
  in the project and keep running, listed as "not in a campaign".
  """
  use ColdForgeWeb, :live_view

  import ColdForgeWeb.ToDo, only: [delimit: 1]

  alias ColdForge.{Flyers, Markets, Outreach, Repo}

  @impl true
  def mount(_params, _session, socket), do: {:ok, socket}

  @impl true
  def handle_params(_params, _uri, socket) do
    market = socket.assigns.current_market
    project = socket.assigns.current_project

    sequences =
      project.id
      |> Outreach.list_campaigns(market_id: market.id)
      |> Repo.preload(:steps)

    socket =
      socket
      |> assign(:page_title, market.name)
      |> assign(:breadcrumbs, [
        {"Projects", ~p"/admin/projects"},
        {project.name, ~p"/admin/p/#{project.id}"}
      ])
      |> assign(:summary, Markets.summary(market))
      |> assign(:to_do, Markets.to_do(project.id, market.id))
      |> assign(:flyers, length(Flyers.list_placements(project.id, market_id: market.id)))
      |> assign(:sequences, sequences)
      |> assign(:stats, Map.new(sequences, &{&1.id, Outreach.campaign_stats(&1.id)}))
      |> assign(:form, to_form(Markets.change_market(market)))

    {:noreply, socket}
  end

  @impl true
  def handle_event("validate", %{"market" => params}, socket) do
    changeset =
      socket.assigns.current_market
      |> Markets.change_market(params)
      |> Map.put(:action, :validate)

    {:noreply, assign(socket, :form, to_form(changeset))}
  end

  def handle_event("save", %{"market" => params}, socket) do
    case Markets.update_market(socket.assigns.current_market, params) do
      {:ok, market} ->
        {:noreply,
         socket
         |> put_flash(:info, "Saved.")
         |> push_navigate(to: ~p"/admin/p/#{market.project_id}/c/#{market.id}")}

      {:error, changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset))}
    end
  end

  def handle_event("delete", _params, socket) do
    market = socket.assigns.current_market
    {:ok, _} = Markets.delete_market(market)

    {:noreply,
     socket
     |> put_flash(
       :info,
       "#{market.name} deleted. Its searches and emails are still in the project."
     )
     |> push_navigate(to: ~p"/admin/p/#{market.project_id}")}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div :if={@live_action == :edit} class="card bg-base-100 shadow-sm mb-6 max-w-xl">
      <div class="card-body">
        <h2 class="card-title text-base">Rename campaign</h2>
        <.form for={@form} id="market-form" phx-change="validate" phx-submit="save" class="space-y-4">
          <.input field={@form[:name]} label="Name" />
          <.input field={@form[:notes]} type="textarea" label="Notes (optional)" rows="2" />
          <div class="flex items-center justify-between gap-2">
            <button
              type="button"
              id="delete-market"
              class="btn btn-ghost btn-sm text-error"
              phx-click="delete"
              data-confirm={"Delete #{@current_market.name}? Its searches and emails stay in the project and keep running."}
            >
              Delete campaign
            </button>
            <div class="flex gap-2">
              <.link navigate={@base} class="btn btn-ghost">Cancel</.link>
              <button type="submit" class="btn btn-primary" phx-disable-with="Saving…">Save</button>
            </div>
          </div>
        </.form>
      </div>
    </div>

    <.numbers :if={@live_action == :results} summary={@summary} base={@base} />
    <.whats_next :if={@live_action != :results} {assigns} />
    """
  end

  attr :summary, :map, required: true
  attr :base, :string, required: true

  defp numbers(assigns) do
    ~H"""
    <div id="market-summary" class="grid grid-cols-2 sm:grid-cols-3 gap-3">
      <.tile label="People" value={delimit(@summary.people)} href={@base <> "/prospects"} />
      <.tile label="Emails sent" value={delimit(@summary.sent)} href={@base <> "/activity"} />
      <.tile label="Opened" value={pct(@summary.opened, @summary.sent)} href={@base <> "/activity"} />
      <.tile label="Replied" value={delimit(@summary.replied)} href={@base <> "/replies"} />
      <.tile label="Calls made" value={delimit(@summary.calls)} href={@base <> "/calls"} />
      <.tile label="Postcards" value={delimit(@summary.postcards)} href={@base <> "/postcards"} />
    </div>
    """
  end

  defp whats_next(assigns) do
    ~H"""
    <div :if={@live_action != :edit} class="flex flex-wrap items-start justify-between gap-2 mb-4">
      <p class="text-base-content/70 max-w-2xl whitespace-pre-line">{@current_market.notes}</p>
      <.link navigate={@base <> "/edit"} class="btn btn-ghost btn-sm">
        <.icon name="hero-pencil-square" class="size-4" /> Rename or delete
      </.link>
    </div>

    <div :if={@summary.people == 0} id="find-people-first" class="card bg-base-100 shadow-sm mb-4">
      <div class="card-body">
        <h2 class="card-title text-lg">First, find some people</h2>
        <p class="text-base-content/70 max-w-xl">
          Say what kind of business and which towns, and Cold Forge looks them up.
          Then you can email, call or mail them from here.
        </p>
        <.link navigate={@base <> "/sourcing/new"} class="btn btn-primary self-start mt-2">
          Find people
        </.link>
      </div>
    </div>

    <.link
      :if={@to_do.replies > 0}
      id="replies-waiting"
      navigate={@base <> "/replies"}
      class="flex items-center gap-3 rounded-box border border-primary bg-base-100 px-4 py-3 mb-4"
    >
      <.icon name="hero-inbox" class="size-5 text-primary" />
      <span class="font-semibold">
        {@to_do.replies} {if @to_do.replies == 1, do: "reply", else: "replies"} to answer
      </span>
    </.link>

    <div class="grid gap-4 lg:grid-cols-2">
      <div id="market-sequences" class="card bg-base-100 shadow-sm lg:row-span-3">
        <div class="card-body">
          <div class="flex items-center justify-between gap-2">
            <h2 class="card-title text-lg">Emails</h2>
            <.link navigate={@base <> "/campaigns/new"} class="btn btn-sm">
              <.icon name="hero-plus" class="size-4" /> New email sequence
            </.link>
          </div>
          <p :if={@sequences == []} class="text-base-content/70">
            None yet. Write one email, or several with days between them.
          </p>
          <ul class="divide-y divide-base-200">
            <li :for={c <- @sequences} class="py-3 flex items-center justify-between gap-3">
              <div class="min-w-0">
                <.link
                  navigate={@base <> "/campaigns/#{c.id}"}
                  class="font-medium hover:text-primary break-words"
                >
                  {c.name}
                </.link>
                <div class="text-sm text-base-content/60">
                  {delimit(@stats[c.id].sent)} sent, {delimit(@stats[c.id].clicked)} clicked
                </div>
              </div>
              <span class={["badge shrink-0", status_class(c.status)]}>{status(c.status)}</span>
            </li>
          </ul>
        </div>
      </div>

      <.way id="next-calls" title="Calls" href={@base <> "/calls"} action="Open the call list">
        {if @to_do.calls == 0,
          do: "Nobody to call right now.",
          else:
            "#{delimit(@to_do.calls)} #{if @to_do.calls == 1, do: "person", else: "people"} ready to call."}
      </.way>
      <.way id="next-postcards" title="Postcards" href={@base <> "/postcards"} action="Open postcards">
        {if @summary.postcards == 0,
          do: "None made yet.",
          else: "#{delimit(@summary.postcards)} made."}
      </.way>
      <.way id="next-flyers" title="Flyers" href={@base <> "/flyers"} action="Open flyers">
        {if @flyers == 0, do: "No places picked yet.", else: "#{delimit(@flyers)} places picked."}
      </.way>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :href, :string, required: true
  attr :action, :string, required: true
  slot :inner_block, required: true

  defp way(assigns) do
    ~H"""
    <div id={@id} class="card bg-base-100 shadow-sm">
      <div class="card-body flex-row flex-wrap items-center justify-between gap-3">
        <div>
          <h2 class="card-title text-lg">{@title}</h2>
          <p class="text-base-content/70">{render_slot(@inner_block)}</p>
        </div>
        <.link navigate={@href} class="btn btn-sm">{@action}</.link>
      </div>
    </div>
    """
  end

  attr :label, :string, required: true
  attr :value, :any, required: true
  attr :href, :string, required: true

  defp tile(assigns) do
    ~H"""
    <.link navigate={@href} class="card bg-base-100 shadow-sm hover:shadow-md transition-shadow">
      <div class="card-body p-4 text-center">
        <div class="text-xl font-semibold tabular-nums">{@value}</div>
        <div class="text-xs text-base-content/50">{@label}</div>
      </div>
    </.link>
    """
  end

  defp pct(_n, 0), do: "–"
  defp pct(n, d), do: "#{round(n * 100 / d)}%"

  defp status("active"), do: "Sending"
  defp status("paused"), do: "Paused"
  defp status("draft"), do: "Not started"
  defp status(other), do: String.capitalize(other)

  defp status_class("active"), do: "badge-success"
  defp status_class("paused"), do: "badge-warning"
  defp status_class(_), do: "badge-ghost"
end
