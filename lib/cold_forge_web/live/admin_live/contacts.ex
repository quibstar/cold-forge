defmodule ColdForgeWeb.AdminLive.Contacts do
  @moduledoc """
  A project's warm people: interested, or asked to be contacted later. See
  `ColdForge.Contacts`.

  Due ones (their follow-up date has come) come first. Each row edits in
  place: status, follow-up date and a note. People are added from a reply
  ("Save as contact"), from their own page, or by name here.

  "Schedule email" writes an email now to go out on a day you pick
  (`ColdForge.Contacts.FollowUps`): in their thread if they wrote to us.
  """
  use ColdForgeWeb, :live_view

  import ColdForgeWeb.ProjectTabs

  alias ColdForge.Contacts
  alias ColdForge.Contacts.{Contact, FollowUps}
  alias ColdForge.Outreach
  alias ColdForge.Outreach.Prospect

  @impl true
  def mount(%{"project_id" => project_id}, _session, socket) do
    {:ok,
     socket
     |> assign(:project_id, project_id)
     |> assign(:page_title, "Contacts")
     |> assign(:breadcrumbs, [{"Projects", ~p"/admin/projects"}])
     |> assign(:show, :open)
     |> assign(:editing, nil)
     |> assign(:form, nil)
     |> assign(:writing, nil)
     |> assign(:email_form, nil)
     |> assign(:email_thread, nil)
     |> assign(:query, "")
     |> assign(:matches, [])
     |> load()}
  end

  defp load(socket) do
    opts = [market_id: socket.assigns.market_id]
    project_id = socket.assigns.project_id

    socket
    |> assign(
      :contacts,
      Contacts.list(project_id, Keyword.put(opts, :done, socket.assigns.show == :done))
    )
    |> assign(:counts, Contacts.counts(project_id, opts))
  end

  @impl true
  def handle_event("show", %{"show" => show}, socket) do
    show = if show == "done", do: :done, else: :open
    {:noreply, socket |> assign(show: show, editing: nil, form: nil) |> load()}
  end

  def handle_event("search", %{"query" => query}, socket) do
    matches =
      if String.length(String.trim(query)) < 2,
        do: [],
        else:
          Contacts.search_prospects(socket.assigns.project_id, query,
            market_id: socket.assigns.market_id
          )

    {:noreply, assign(socket, query: query, matches: matches)}
  end

  def handle_event("add", %{"id" => prospect_id}, socket) do
    prospect = Outreach.get_prospect!(prospect_id)

    if prospect.project_id != socket.assigns.project_id, do: raise(Ecto.NoResultsError)

    {:ok, contact} = Contacts.save(prospect, %{status: "interested"})

    {:noreply,
     socket
     |> put_flash(
       :info,
       "#{prospect.company || Prospect.display_name(prospect)} is a contact. Their drips are stopped."
     )
     |> assign(query: "", matches: [], show: :open)
     |> load()
     |> edit(contact)}
  end

  def handle_event("edit", %{"id" => id}, socket) do
    {:noreply, edit(socket, Contacts.get!(id))}
  end

  def handle_event("cancel", _params, socket) do
    {:noreply, assign(socket, editing: nil, form: nil)}
  end

  def handle_event("validate", %{"contact" => params}, socket) do
    form =
      Contacts.get!(socket.assigns.editing)
      |> Contacts.change(params)
      |> Map.put(:action, :validate)
      |> to_form()

    {:noreply, assign(socket, :form, form)}
  end

  def handle_event("save", %{"contact" => params}, socket) do
    case Contacts.update(Contacts.get!(socket.assigns.editing), params) do
      {:ok, _contact} ->
        {:noreply, socket |> assign(editing: nil, form: nil) |> load()}

      {:error, changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset))}
    end
  end

  def handle_event("done", %{"id" => id}, socket) do
    {:ok, _} = id |> Contacts.get!() |> Contacts.update(%{status: "done"})
    {:noreply, socket |> assign(editing: nil, form: nil) |> load()}
  end

  def handle_event("reopen", %{"id" => id}, socket) do
    {:ok, _} = id |> Contacts.get!() |> Contacts.update(%{status: "interested"})
    {:noreply, socket |> put_flash(:info, "Back on the open list.") |> load()}
  end

  def handle_event("remove", %{"id" => id}, socket) do
    contact = Contacts.get!(id)
    {:ok, _} = Contacts.remove(contact)

    {:noreply,
     socket
     |> put_flash(
       :info,
       "Took #{contact.prospect.company || Prospect.display_name(contact.prospect)} off the list."
     )
     |> assign(editing: nil, form: nil)
     |> load()}
  end

  def handle_event("write", %{"id" => id}, socket) do
    contact = Contacts.get!(id)
    email = FollowUps.new(contact)

    {:noreply,
     assign(socket,
       writing: contact.id,
       editing: nil,
       form: nil,
       email_thread: FollowUps.thread_reply(contact),
       email_form: to_form(FollowUps.change(contact, email), as: :email)
     )}
  end

  def handle_event("cancel_email", _params, socket) do
    {:noreply, assign(socket, writing: nil, email_form: nil, email_thread: nil)}
  end

  def handle_event("validate_email", %{"email" => params}, socket) do
    contact = Contacts.get!(socket.assigns.writing)

    form =
      contact
      |> FollowUps.change(%ColdForge.Contacts.Email{contact_id: contact.id}, params)
      |> Map.put(:action, :validate)
      |> to_form(as: :email)

    {:noreply, assign(socket, :email_form, form)}
  end

  def handle_event("schedule_email", %{"email" => params}, socket) do
    contact = Contacts.get!(socket.assigns.writing)

    case FollowUps.schedule(contact, params) do
      {:ok, email} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           "Scheduled for #{Calendar.strftime(email.send_on, "%b %-d, %Y")}, 9am."
         )
         |> assign(writing: nil, email_form: nil, email_thread: nil)
         |> load()}

      {:error, changeset} ->
        {:noreply, assign(socket, :email_form, to_form(changeset, as: :email))}
    end
  end

  def handle_event("cancel_scheduled", %{"id" => id}, socket) do
    email = FollowUps.get!(id)
    contact = Contacts.get!(email.contact_id)

    if contact.prospect.project_id != socket.assigns.project_id, do: raise(Ecto.NoResultsError)

    {:ok, _} = FollowUps.cancel(email)
    {:noreply, socket |> put_flash(:info, "Canceled. It won't be sent.") |> load()}
  end

  defp edit(socket, %Contact{} = contact) do
    assign(socket,
      editing: contact.id,
      form: to_form(Contacts.change(contact)),
      writing: nil,
      email_form: nil
    )
  end

  defp email_class("scheduled"), do: "badge-info"
  defp email_class("sent"), do: "badge-success"
  defp email_class("held"), do: "badge-warning"
  defp email_class("failed"), do: "badge-error"
  defp email_class(_), do: "badge-ghost"

  defp email_label("scheduled"), do: "Scheduled"
  defp email_label("sent"), do: "Sent"
  defp email_label("held"), do: "Held"
  defp email_label("failed"), do: "Failed"
  defp email_label(_), do: "Canceled"

  defp first_line(body) do
    body
    |> String.split(~r/\r?\n/)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == "" or String.match?(&1, ~r/^(hi|hello|hey)\b/i)))
    |> List.first("")
  end

  defp status_class("interested"), do: "badge-success"
  defp status_class("later"), do: "badge-info"
  defp status_class(_), do: "badge-ghost"

  @impl true
  def render(assigns) do
    ~H"""
    <.project_tabs project={@current_project} market={@current_market} current_path={@current_path} />

    <div class="flex flex-wrap items-center justify-between gap-3 mb-4">
      <p class="text-sm text-base-content/60" id="contacts-summary">
        {@counts.open} {if @counts.open == 1, do: "contact", else: "contacts"}
        <span :if={@counts.due > 0} class="font-medium text-error">
          · {@counts.due} due
        </span>
      </p>

      <div role="tablist" class="join">
        <button
          id="show-open"
          phx-click="show"
          phx-value-show="open"
          class={["btn btn-sm join-item", @show == :open && "btn-active"]}
        >
          Open <span class="badge badge-sm">{@counts.open}</span>
        </button>
        <button
          id="show-done"
          phx-click="show"
          phx-value-show="done"
          class={["btn btn-sm join-item", @show == :done && "btn-active"]}
        >
          Done
        </button>
      </div>
    </div>

    <div class="card bg-base-100 shadow-sm mb-4">
      <div class="card-body gap-2 py-4">
        <form id="contact-search" phx-change="search" phx-submit="search">
          <label class="input input-sm w-full max-w-md">
            <.icon name="hero-magnifying-glass" class="size-4 opacity-50" />
            <input
              type="search"
              name="query"
              value={@query}
              placeholder="Add someone: company, name or email"
              phx-debounce="250"
              autocomplete="off"
            />
          </label>
        </form>
        <p
          :if={@query != "" and @matches == [] and String.length(String.trim(@query)) >= 2}
          class="text-xs opacity-60"
        >
          Nobody in this project matches.
        </p>
        <ul :if={@matches != []} id="contact-matches" class="text-sm divide-y divide-base-200">
          <li :for={p <- @matches} class="flex items-center justify-between gap-3 py-1.5">
            <span class="min-w-0 truncate">
              <span class="font-medium">{p.company || Prospect.display_name(p)}</span>
              <span class="text-xs opacity-50 ml-1">{Prospect.contact_name(p)} {p.email}</span>
            </span>
            <button
              id={"add-#{p.id}"}
              phx-click="add"
              phx-value-id={p.id}
              class="btn btn-xs btn-primary btn-outline shrink-0"
            >
              <.icon name="hero-plus" class="size-3.5" /> Add
            </button>
          </li>
        </ul>
      </div>
    </div>

    <div :if={@contacts == []} class="card bg-base-100 shadow-sm">
      <div class="card-body items-center text-center py-16">
        <.icon name="hero-star" class="size-10 text-base-content/30" />
        <h2 class="card-title mt-2">
          {if @show == :done, do: "Nothing marked done", else: "No contacts yet"}
        </h2>
        <p :if={@show == :open} class="text-base-content/60 max-w-md">
          People who are interested, or asked to hear back later. Save one from a
          reply with "Save as contact", or add someone above. Contacts are taken
          out of cold email while they're here.
        </p>
      </div>
    </div>

    <div :if={@contacts != []} class="space-y-3" id="contacts">
      <div
        :for={c <- @contacts}
        id={"contact-#{c.id}"}
        class={["card bg-base-100 shadow-sm", Contacts.due?(c) && "border-l-4 border-error"]}
      >
        <div class="card-body py-4">
          <div class="flex items-start justify-between gap-3">
            <div class="min-w-0">
              <.link
                navigate={@base <> "/prospects/#{c.prospect_id}/edit"}
                class="font-medium hover:text-primary"
              >
                {c.prospect.company || Prospect.display_name(c.prospect)}
              </.link>
              <div class="text-xs text-base-content/60">
                {[Prospect.contact_name(c.prospect), c.prospect.email, c.prospect.phone]
                |> Enum.reject(&(&1 in [nil, ""]))
                |> Enum.join(" · ")}
              </div>
            </div>
            <div class="flex flex-wrap items-center justify-end gap-2 shrink-0">
              <span class={["badge badge-sm", status_class(c.status)]}>{Contact.label(c.status)}</span>
              <span
                :if={c.follow_up_on}
                class={[
                  "text-xs",
                  if(Contacts.due?(c), do: "text-error font-medium", else: "opacity-60")
                ]}
              >
                {if Contacts.due?(c), do: "Due", else: "Follow up"} {Calendar.strftime(
                  c.follow_up_on,
                  "%b %-d, %Y"
                )}
              </span>
            </div>
          </div>

          <p
            :if={c.notes not in [nil, ""] and @editing != c.id}
            class="text-sm whitespace-pre-line mt-1"
          >
            {c.notes}
          </p>

          <details :if={c.reply && @editing != c.id} class="text-xs mt-1">
            <summary class="cursor-pointer opacity-60">
              Their reply, {Calendar.strftime(c.reply.received_at, "%b %-d")}
            </summary>
            <p class="whitespace-pre-line mt-1 opacity-80">{c.reply.body}</p>
          </details>

          <ul
            :if={Enum.any?(c.emails, &(&1.status != "canceled"))}
            id={"emails-#{c.id}"}
            class="text-xs mt-2 space-y-1"
          >
            <li
              :for={e <- Enum.reject(c.emails, &(&1.status == "canceled"))}
              id={"email-#{e.id}"}
              class="flex flex-wrap items-center gap-2"
            >
              <.icon name="hero-envelope" class="size-3.5 opacity-50" />
              <span class={["badge badge-xs", email_class(e.status)]}>{email_label(e.status)}</span>
              <span class="opacity-70">
                {if e.status == "sent",
                  do: Calendar.strftime(e.sent_at, "%b %-d, %Y"),
                  else: Calendar.strftime(e.send_on, "%b %-d, %Y")}
              </span>
              <span class="truncate max-w-md opacity-80">{e.subject || first_line(e.body)}</span>
              <span :if={e.note} class="text-warning">{e.note}</span>
              <button
                :if={e.status in ["scheduled", "held"]}
                id={"cancel-email-#{e.id}"}
                phx-click="cancel_scheduled"
                phx-value-id={e.id}
                class="btn btn-ghost btn-xs text-error"
                data-confirm="Cancel this email? It won't be sent."
              >
                Cancel
              </button>
            </li>
          </ul>

          <.form
            :if={@writing == c.id}
            for={@email_form}
            id="email-form"
            phx-change="validate_email"
            phx-submit="schedule_email"
            class="grid gap-2 sm:grid-cols-[1fr_12rem] mt-2"
          >
            <p class="sm:col-span-2 text-xs opacity-70">
              <%= if @email_thread do %>
                Goes as an answer to their email of {Calendar.strftime(
                  @email_thread.received_at,
                  "%b %-d"
                )}, in the same thread, from the address they wrote to.
              <% else %>
                Goes as a new email to {c.prospect.email}, with the unsubscribe line.
              <% end %>
              It's held, not sent, if they write back before then or unsubscribe.
            </p>
            <div :if={is_nil(@email_thread)}>
              <.input field={@email_form[:subject]} label="Subject" />
            </div>
            <div :if={@email_thread} class="text-sm self-end pb-2 opacity-70">
              Re: {@email_thread.subject}
            </div>
            <.input field={@email_form[:send_on]} type="date" label="Send on (9am)" />
            <div class="sm:col-span-2">
              <.input field={@email_form[:body]} type="textarea" rows="8" label="Email" />
            </div>
            <div class="sm:col-span-2 flex gap-2">
              <button type="submit" class="btn btn-sm btn-primary" phx-disable-with="Scheduling…">
                Schedule
              </button>
              <button type="button" phx-click="cancel_email" class="btn btn-sm btn-ghost">
                Cancel
              </button>
            </div>
          </.form>

          <.form
            :if={@editing == c.id}
            for={@form}
            id="contact-form"
            phx-change="validate"
            phx-submit="save"
            class="grid gap-2 sm:grid-cols-[1fr_1fr] mt-2"
          >
            <.input
              field={@form[:status]}
              type="select"
              label="Status"
              options={Enum.map(Contact.statuses(), &{Contact.label(&1), &1})}
            />
            <.input field={@form[:follow_up_on]} type="date" label="Follow up on" />
            <div class="sm:col-span-2">
              <.input
                field={@form[:notes]}
                type="textarea"
                rows="3"
                label="Note"
                placeholder="What they said, what to send them, when to call"
              />
            </div>
            <div class="sm:col-span-2 flex gap-2">
              <button type="submit" class="btn btn-sm btn-primary" phx-disable-with="Saving…">
                Save
              </button>
              <button type="button" phx-click="cancel" class="btn btn-sm btn-ghost">Cancel</button>
              <button
                type="button"
                phx-click="remove"
                phx-value-id={c.id}
                class="btn btn-sm btn-ghost text-error ml-auto"
                data-confirm="Take them off the contact list? Drips that were stopped stay stopped."
              >
                Remove
              </button>
            </div>
          </.form>

          <div :if={@editing != c.id and @writing != c.id} class="flex flex-wrap gap-2 mt-2">
            <button
              id={"edit-#{c.id}"}
              phx-click="edit"
              phx-value-id={c.id}
              class="btn btn-xs btn-ghost"
            >
              <.icon name="hero-pencil-square" class="size-3.5" /> Edit
            </button>
            <button
              :if={c.status != "done" and @writing != c.id}
              id={"write-#{c.id}"}
              phx-click="write"
              phx-value-id={c.id}
              class="btn btn-xs btn-ghost"
            >
              <.icon name="hero-clock" class="size-3.5" /> Schedule email
            </button>
            <button
              :if={c.status != "done"}
              id={"done-#{c.id}"}
              phx-click="done"
              phx-value-id={c.id}
              class="btn btn-xs btn-ghost"
            >
              <.icon name="hero-check" class="size-3.5" /> Done
            </button>
            <button
              :if={c.status == "done"}
              id={"reopen-#{c.id}"}
              phx-click="reopen"
              phx-value-id={c.id}
              class="btn btn-xs btn-ghost"
            >
              Reopen
            </button>
          </div>
        </div>
      </div>
    </div>
    """
  end
end
