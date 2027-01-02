defmodule ColdForgeWeb.AdminLive.Social do
  @moduledoc """
  A project's social media: what's coming up, what went out and how many people
  saw it. A post that failed can be sent again. See `ColdForge.Social`.
  """
  use ColdForgeWeb, :live_view

  alias ColdForge.Social
  alias ColdForge.Social.Delivery

  @days 30
  @page 20

  @impl true
  def mount(%{"project_id" => project_id}, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Social")
     |> assign(:breadcrumbs, [{"Projects", ~p"/admin/projects"}])
     |> assign(:days, @days)
     |> assign(:timezone, socket.assigns.current_project.timezone)
     |> assign(:upcoming, Social.upcoming(project_id))
     |> assign(:totals, Social.totals(project_id, @days))
     |> assign(:synced_at, Social.synced_at(project_id))
     |> load_past(@page)}
  end

  @impl true
  def handle_event("more", _params, socket) do
    {:noreply, load_past(socket, socket.assigns.limit + @page)}
  end

  def handle_event("try-again", %{"id" => id}, socket) do
    project_id = socket.assigns.current_project.id

    socket =
      case Social.try_again(project_id, id) do
        :ok -> put_flash(socket, :info, "It'll go out in the next few minutes.")
        :error -> put_flash(socket, :error, "That post has changed. Here's how it stands now.")
      end

    {:noreply,
     socket
     |> assign(:upcoming, Social.upcoming(project_id))
     |> load_past(socket.assigns.limit)}
  end

  # One more than is shown, to know whether there's anything left.
  defp load_past(socket, limit) do
    posts = Social.past(socket.assigns.current_project.id, limit + 1)

    assign(socket, limit: limit, past: Enum.take(posts, limit), more?: length(posts) > limit)
  end

  defp at(datetime, timezone, format),
    do: datetime |> DateTime.shift_zone!(timezone) |> Calendar.strftime(format)

  defp late?(%{state: "waiting", goes_out_at: at}), do: DateTime.before?(at, DateTime.utc_now())
  defp late?(_delivery), do: false

  defp seen(%{views: 1}), do: "1 view"
  defp seen(%{views: views}) when is_integer(views), do: "#{views} views"
  defp seen(_delivery), do: nil

  @impl true
  def render(assigns) do
    ~H"""
    <div :if={is_nil(@synced_at)} id="social-empty" class="card bg-base-100 shadow-sm">
      <div class="card-body items-center text-center py-16">
        <.icon name="hero-megaphone" class="size-10 text-base-content/30" />
        <h2 class="card-title mt-2">No posts yet</h2>
        <p class="text-base-content/60 max-w-md">
          Posts for {@current_project.name} show up here once there are some.
        </p>
      </div>
    </div>

    <div :if={@synced_at} class="space-y-8">
      <section id="social-totals">
        <div class="flex flex-wrap items-baseline justify-between gap-x-3 mb-2">
          <h2 class="font-semibold">Last {@days} days</h2>
          <p class="text-xs text-base-content/60">
            Updated {at(@synced_at, @timezone, "%b %-d, %-I:%M %p")}
          </p>
        </div>
        <div class="card bg-base-100 shadow-sm">
          <p :if={@totals == []} class="p-4 text-sm text-base-content/60">Nothing went out.</p>
          <table :if={@totals != []} class="table table-sm">
            <thead>
              <tr>
                <th>Site</th>
                <th class="text-right">Posts</th>
                <th class="text-right">Views in first week</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={t <- @totals} id={"total-#{t.site}"}>
                <td>{Delivery.label(t.site)}</td>
                <td class="text-right">{t.posts}</td>
                <td class="text-right">{t.views || "Not counted"}</td>
              </tr>
            </tbody>
          </table>
        </div>
      </section>

      <section id="social-upcoming">
        <h2 class="font-semibold mb-2">Coming up</h2>
        <p :if={@upcoming == []} class="text-sm text-base-content/60">Nothing is scheduled.</p>
        <.posts posts={@upcoming} timezone={@timezone} />
      </section>

      <section id="social-past">
        <h2 class="font-semibold mb-2">Posted</h2>
        <p :if={@past == []} class="text-sm text-base-content/60">Nothing has gone out yet.</p>
        <.posts posts={@past} timezone={@timezone} />
        <button :if={@more?} id="more-posts" phx-click="more" class="btn btn-sm mt-3">
          Show more
        </button>
      </section>
    </div>
    """
  end

  attr :posts, :list, required: true
  attr :timezone, :string, required: true

  defp posts(assigns) do
    ~H"""
    <ul :if={@posts != []} class="card bg-base-100 shadow-sm divide-y divide-base-200">
      <li :for={post <- @posts} id={"post-#{post.id}"} class="flex gap-3 p-3 sm:p-4">
        <div class="w-14 h-20 shrink-0 rounded bg-base-200 overflow-hidden">
          <img
            :if={post.image_path}
            src={"/uploads/#{post.image_path}"}
            alt=""
            loading="lazy"
            class="w-full h-full object-cover"
          />
        </div>
        <div class="min-w-0 flex-1">
          <p class="text-xs text-base-content/60">
            {at(post.publish_at, @timezone, "%a, %b %-d, %-I:%M %p")}
          </p>
          <p class="font-medium break-words">{post.title}</p>
          <ul class="flex flex-wrap gap-x-4 gap-y-1 mt-1 text-sm">
            <li :for={d <- post.deliveries} class="whitespace-nowrap">
              <.delivery delivery={d} />
            </li>
          </ul>
          <div
            :for={d <- post.deliveries}
            :if={d.state == "failed" and d.media_path}
            id={"failed-#{d.id}"}
            class="mt-2 text-sm"
          >
            <p class="text-base-content/60 break-words">{d.error}</p>
            <button
              phx-click="try-again"
              phx-value-id={d.id}
              data-confirm={"Post this to #{Delivery.label(d.site)} again?"}
              class="btn btn-sm mt-1"
            >
              Try again
            </button>
          </div>
        </div>
      </li>
    </ul>
    """
  end

  attr :delivery, :map, required: true

  defp delivery(assigns) do
    ~H"""
    <span :if={@delivery.state == "failed"} class="text-error">
      {Delivery.label(@delivery.site)} failed
    </span>
    <span :if={late?(@delivery)} class="text-error">{Delivery.label(@delivery.site)} is late</span>
    <span :if={@delivery.state != "failed" and not late?(@delivery)}>
      <a
        :if={@delivery.url}
        href={@delivery.url}
        target="_blank"
        rel="noopener"
        class="link link-hover text-primary"
      >{Delivery.label(@delivery.site)}</a><span :if={is_nil(@delivery.url)}>{Delivery.label(
        @delivery.site
      )}</span>
      <span :if={seen(@delivery)} class="text-base-content/60">{seen(@delivery)}</span>
    </span>
    """
  end
end
