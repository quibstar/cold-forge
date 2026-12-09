defmodule ColdForgeWeb.AdminLive.Replies do
  @moduledoc """
  What came back.

  The reply text is shown in full rather than as a subject line, because the
  whole point of the outreach is the conversation, and a list of names tells
  you nothing about what anybody said.

  Each reply can be answered here (see `ColdForge.Inbox.Answering`) or set
  aside as needing no answer, so "Waiting" is the list of people still owed a
  response.
  """
  use ColdForgeWeb, :live_view

  import ColdForgeWeb.ProjectTabs

  alias ColdForge.{Inbox, Outreach}
  alias ColdForge.Inbox.{Answering, Reply}
  alias ColdForge.Outreach.Prospect

  @impl true
  def mount(%{"project_id" => project_id}, _session, socket) do
    {:ok,
     socket
     |> assign(:project_id, project_id)
     |> assign(:page_title, "Replies")
     |> assign(:breadcrumbs, [{"Projects", ~p"/admin/projects"}])
     |> assign(:show, :waiting)
     |> assign(:answering, nil)
     |> assign(:form, nil)
     |> load()}
  end

  defp load(socket) do
    opts = [market_id: socket.assigns.market_id]

    replies =
      Inbox.list_replies(
        socket.assigns.project_id,
        100,
        Keyword.put(opts, :waiting, socket.assigns.show == :waiting)
      )

    socket
    |> assign(:replies, replies)
    |> assign(:waiting, Inbox.waiting_count(socket.assigns.project_id, opts))
    |> assign(:people, Inbox.replied_count(socket.assigns.project_id, opts))
    |> assign(
      :contacts,
      MapSet.new(ColdForge.Contacts.prospect_ids(Enum.map(replies, & &1.prospect_id)))
    )
    |> assign(
      :suppressed,
      Inbox.suppressed_emails(Enum.flat_map(replies, &[&1.from_email, &1.prospect.email]))
    )
  end

  @impl true
  def handle_event("show", %{"show" => show}, socket) do
    show = if show == "all", do: :all, else: :waiting
    {:noreply, socket |> assign(show: show, answering: nil, form: nil) |> load()}
  end

  def handle_event("answer", %{"id" => id}, socket) do
    reply = Enum.find(socket.assigns.replies, &(&1.id == id))
    {:noreply, assign(socket, answering: id, form: answer_form(draft(reply, socket)))}
  end

  def handle_event("cancel", _params, socket) do
    {:noreply, assign(socket, answering: nil, form: nil)}
  end

  def handle_event("draft", %{"answer" => %{"body" => body}}, socket) do
    {:noreply, assign(socket, :form, answer_form(body))}
  end

  def handle_event("send", %{"answer" => %{"body" => body}}, socket) do
    reply = Inbox.get_reply!(socket.assigns.answering)

    case Answering.answer(reply, body) do
      {:ok, answer} ->
        {:noreply,
         socket
         |> put_flash(:info, "Sent to #{answer.to_email} from #{answer.from_email}.")
         |> assign(answering: nil, form: nil)
         |> load()}

      {:error, :suppressed} ->
        {:noreply,
         put_flash(socket, :error, "They're on the do-not-contact list, so nothing was sent.")}

      {:error, %Ecto.Changeset{}} ->
        {:noreply,
         socket
         |> put_flash(:error, "Write something first.")
         |> assign(:form, answer_form(body))}

      {:error, {:delivery, reason}} ->
        {:noreply,
         socket
         |> put_flash(:error, "The mail provider refused it: #{reason}")
         |> assign(:form, answer_form(body))
         |> load()}
    end
  end

  # Someone worth following up by hand: onto the Contacts list, out of cold
  # email. Saving is all it takes; status, date and a note go on there.
  def handle_event("save_contact", %{"id" => id}, socket) do
    reply = id |> Inbox.get_reply!() |> ColdForge.Repo.preload(:prospect)
    {:ok, _} = ColdForge.Contacts.save(reply.prospect, %{}, reply_id: reply.id)

    {:noreply,
     socket
     |> put_flash(
       :info,
       "Saved #{reply.prospect.company || Prospect.display_name(reply.prospect)} as a contact. Add a follow-up date on Contacts."
     )
     |> load()}
  end

  def handle_event("dismiss", %{"id" => id}, socket) do
    {:ok, _} = id |> Inbox.get_reply!() |> Answering.dismiss()
    {:noreply, load(socket)}
  end

  def handle_event("reopen", %{"id" => id}, socket) do
    {:ok, _} = id |> Inbox.get_reply!() |> Answering.reopen()
    {:noreply, load(socket)}
  end

  def handle_event("undo_reply", %{"id" => id}, socket) do
    {:ok, _} = id |> Outreach.get_prospect!() |> Outreach.undo_reply()

    {:noreply,
     socket
     |> put_flash(:info, "Reply undone. Their campaign picks up at the next send window.")
     |> load()}
  end

  defp answer_form(body), do: to_form(%{"body" => body}, as: :answer)

  # A greeting and the sender's name, with the cursor's place left empty
  # between them.
  defp draft(%Reply{} = reply, socket) do
    hello =
      case reply.prospect.first_name do
        name when is_binary(name) and name != "" -> "Hi #{String.trim(name)},"
        _ -> "Hi there,"
      end

    "#{hello}\n\n\n\n#{socket.assigns.current_project.from_name}"
  end

  defp suppressed?(reply, suppressed),
    do:
      reply.from_email in suppressed or String.downcase(reply.prospect.email || "") in suppressed

  @impl true
  def render(assigns) do
    ~H"""
    <.project_tabs project={@current_project} market={@current_market} current_path={@current_path} />

    <div class="flex flex-wrap items-center justify-between gap-3 mb-4">
      <p class="text-sm text-base-content/60">
        {@people} {if @people == 1, do: "person has", else: "people have"} written back.
        <span :if={@waiting > 0} class="font-medium text-base-content">
          {@waiting} still {if @waiting == 1, do: "needs", else: "need"} an answer.
        </span>
      </p>

      <div role="tablist" id="reply-filter" class="join">
        <button
          id="show-waiting"
          phx-click="show"
          phx-value-show="waiting"
          class={["btn btn-sm join-item", @show == :waiting && "btn-active"]}
        >
          Waiting <span class="badge badge-sm">{@waiting}</span>
        </button>
        <button
          id="show-all"
          phx-click="show"
          phx-value-show="all"
          class={["btn btn-sm join-item", @show == :all && "btn-active"]}
        >
          All
        </button>
      </div>
    </div>

    <div :if={@replies == []} class="card bg-base-100 shadow-sm">
      <div class="card-body items-center text-center py-16">
        <%= if @show == :waiting and @people > 0 do %>
          <.icon name="hero-check-circle" class="size-10 text-success/60" />
          <h2 class="card-title mt-2">All caught up</h2>
          <p class="text-base-content/60 max-w-md">
            Everyone who wrote back has an answer or doesn't need one.
          </p>
        <% else %>
          <.icon name="hero-inbox" class="size-10 text-base-content/30" />
          <h2 class="card-title mt-2">Nothing back yet</h2>
          <p class="text-base-content/60 max-w-md">
            Replies land here once your mail provider is forwarding them. Until
            then you can still mark someone as replied by hand from the prospect
            list. <.link navigate={~p"/admin/guide"} class="link">How to set it up</.link>
          </p>
        <% end %>
      </div>
    </div>

    <div :if={@replies != []} class="space-y-3">
      <div :for={reply <- @replies} id={"reply-#{reply.id}"} class="card bg-base-100 shadow-sm">
        <div class="card-body">
          <div class="flex items-start justify-between gap-3">
            <div class="min-w-0">
              <.link
                navigate={@base <> "/prospects/#{reply.prospect_id}/edit"}
                class="font-medium hover:text-primary"
              >
                {Prospect.display_name(reply.prospect)}
              </.link>
              <div class="text-xs text-base-content/50">
                {reply.from_email} · {Calendar.strftime(reply.received_at, "%b %-d, %H:%M")}
              </div>
            </div>

            <div class="flex flex-wrap items-center justify-end gap-2 shrink-0">
              <%= cond do %>
                <% reply.automated -> %>
                  <span class="badge badge-sm badge-warning">automated</span>
                <% reply.answered_at -> %>
                  <span class="badge badge-sm badge-success">
                    Answered {Calendar.strftime(reply.answered_at, "%b %-d")}
                  </span>
                <% reply.dismissed_at -> %>
                  <span class="badge badge-sm badge-ghost">No reply needed</span>
                <% true -> %>
                  <span class="badge badge-sm badge-info">Waiting</span>
              <% end %>
              <%!-- An address match says who wrote, not what they answered.
              Worth flagging, because a run of them usually means the
              Message-ID header isn't surviving the round trip. --%>
              <span
                :if={reply.matched_by == "address"}
                class="badge badge-sm badge-ghost"
                title="Matched on the sender's address — not tied to a specific email"
              >
                by address
              </span>
              <%!-- An out-of-office that slipped through, or a reply matched
              to the wrong person, should not cost somebody the rest of the
              sequence. --%>
              <button
                :if={reply.prospect.status == "replied"}
                phx-click="undo_reply"
                phx-value-id={reply.prospect_id}
                class="btn btn-xs btn-ghost"
                title="Not a real reply — resume their campaign"
              >
                Undo
              </button>
            </div>
          </div>

          <div :if={reply.subject} class="text-sm font-medium mt-2">{reply.subject}</div>
          <p
            :if={reply.body not in [nil, ""]}
            class="text-sm text-base-content/70 whitespace-pre-line mt-1"
          >
            {reply.body}
          </p>

          <div
            :for={answer <- reply.answers}
            id={"answer-#{answer.id}"}
            class={[
              "mt-3 ml-4 border-l-2 pl-3",
              if(answer.status == "failed", do: "border-error", else: "border-primary/40")
            ]}
          >
            <div class="text-xs text-base-content/50">
              You · {answer.from_email} · {Calendar.strftime(
                answer.sent_at || answer.inserted_at,
                "%b %-d, %H:%M"
              )}
              <span :if={answer.status == "failed"} class="text-error">
                · not sent: {answer.error}
              </span>
            </div>
            <p class="text-sm whitespace-pre-line mt-1">{answer.body}</p>
          </div>

          <%= if @answering == reply.id do %>
            <.form
              for={@form}
              id="answer-form"
              phx-change="draft"
              phx-submit="send"
              class="mt-3 space-y-2"
            >
              <div class="text-xs text-base-content/50">
                To {reply.from_email} · {Answering.subject(reply)}
              </div>
              <.input
                field={@form[:body]}
                type="textarea"
                rows="7"
                phx-mounted={JS.focus()}
                class="textarea w-full text-sm leading-relaxed"
              />
              <p class="text-xs text-base-content/50">
                Their email is quoted underneath when it goes out.
              </p>
              <div class="flex gap-2">
                <button
                  type="submit"
                  id="send-answer"
                  class="btn btn-sm btn-primary"
                  phx-disable-with="Sending…"
                >
                  <.icon name="hero-paper-airplane" class="size-4" /> Send
                </button>
                <button type="button" phx-click="cancel" class="btn btn-sm btn-ghost">Cancel</button>
              </div>
            </.form>
          <% else %>
            <div :if={not reply.automated} class="flex flex-wrap gap-2 mt-3">
              <%= if suppressed?(reply, @suppressed) do %>
                <span class="text-xs text-base-content/50">
                  On the do-not-contact list, so it can't be answered from here.
                </span>
              <% else %>
                <button
                  id={"answer-#{reply.id}-button"}
                  phx-click="answer"
                  phx-value-id={reply.id}
                  class="btn btn-xs btn-primary btn-outline"
                >
                  <.icon name="hero-arrow-uturn-left" class="size-3.5" /> Reply
                </button>
              <% end %>
              <button
                :if={not MapSet.member?(@contacts, reply.prospect_id)}
                id={"save-contact-#{reply.id}"}
                phx-click="save_contact"
                phx-value-id={reply.id}
                class="btn btn-xs btn-ghost"
                title="Interested, or asked to hear back later: keep them on the Contacts list"
              >
                <.icon name="hero-star" class="size-3.5" /> Save as contact
              </button>
              <.link
                :if={MapSet.member?(@contacts, reply.prospect_id)}
                navigate={@base <> "/contacts"}
                class="badge badge-sm badge-success gap-1"
              >
                <.icon name="hero-star" class="size-3" /> Contact
              </.link>
              <button
                :if={Reply.waiting?(reply)}
                id={"dismiss-#{reply.id}"}
                phx-click="dismiss"
                phx-value-id={reply.id}
                class="btn btn-xs btn-ghost"
                title="A 'stop', or already answered from another inbox"
              >
                No reply needed
              </button>
              <button
                :if={reply.dismissed_at && is_nil(reply.answered_at)}
                id={"reopen-#{reply.id}"}
                phx-click="reopen"
                phx-value-id={reply.id}
                class="btn btn-xs btn-ghost"
              >
                Move back to waiting
              </button>
            </div>
          <% end %>
        </div>
      </div>
    </div>
    """
  end
end
