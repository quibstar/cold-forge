defmodule ColdForgeWeb.AdminLive.Replies do
  @moduledoc """
  What came back, laid out like a mail client.

  On the left, one row per person who wrote back: who, what about, and the
  first words of what they said. On the right, the whole conversation with the
  selected person: the email of ours they answered, everything they sent, and
  everything we sent back, oldest first.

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
     # Waiting when someone is owed an answer; otherwise everything, so the
     # page opens on conversations rather than an empty list.
     |> assign(
       :show,
       if(Inbox.waiting_count(project_id, market_id: socket.assigns.market_id) > 0,
         do: :waiting,
         else: :all
       )
     )
     |> assign(:selected, nil)
     |> assign(:picked, false)
     |> assign(:answering, nil)
     |> assign(:form, nil)}
  end

  # `?p=` names the person whose conversation is open, so a thread can be
  # linked to and the back button works.
  @impl true
  def handle_params(params, _uri, socket) do
    {:noreply,
     socket
     |> assign(:selected, params["p"])
     |> assign(:picked, params["p"] != nil)
     |> assign(answering: nil, form: nil)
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

    conversations = conversations(replies)

    # Nothing picked, or the one picked has just left the list (answered, or
    # set aside, while looking at Waiting): open the next one, as a mail client
    # moves on after archiving.
    selected =
      if Enum.any?(conversations, &(&1.prospect.id == socket.assigns.selected)),
        do: socket.assigns.selected,
        else: conversations |> List.first() |> then(&(&1 && &1.prospect.id))

    thread = if selected, do: Inbox.conversation(selected), else: []

    socket
    |> assign(:conversations, conversations)
    |> assign(:selected, selected)
    |> assign(:thread, thread)
    |> assign(:waiting, Inbox.waiting_count(socket.assigns.project_id, opts))
    |> assign(:people, Inbox.replied_count(socket.assigns.project_id, opts))
    |> assign(
      :contacts,
      MapSet.new(ColdForge.Contacts.prospect_ids(Enum.map(thread, & &1.prospect_id)))
    )
    |> assign(
      :suppressed,
      Inbox.suppressed_emails(Enum.flat_map(thread, &[&1.from_email, &1.prospect.email]))
    )
  end

  # One row per person, newest conversation first; the row shows their latest
  # message and whether anything from them still needs an answer.
  defp conversations(replies) do
    replies
    |> Enum.group_by(& &1.prospect_id)
    |> Enum.map(fn {_id, [latest | _] = theirs} ->
      %{
        prospect: latest.prospect,
        latest: latest,
        count: length(theirs),
        waiting: Enum.any?(theirs, &Reply.waiting?/1)
      }
    end)
    |> Enum.sort_by(& &1.latest.received_at, {:desc, DateTime})
  end

  @impl true
  def handle_event("show", %{"show" => show}, socket) do
    show = if show == "all", do: :all, else: :waiting
    {:noreply, socket |> assign(show: show, answering: nil, form: nil) |> load()}
  end

  def handle_event("answer", %{"id" => id}, socket) do
    reply = Enum.find(socket.assigns.thread, &(&1.id == id))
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

  ## Quoted text

  # Where the earlier emails they quoted begin: Gmail's "On … wrote:",
  # Outlook's rule-and-"From:" block or "Original Message", or "> " lines.
  @quote_starts [
    ~r/(^|\n)On [^\n]{0,200}\n?[^\n]{0,100}wrote:/,
    ~r/(^|\n)_{8,}\s*\n\s*From:/,
    ~r/(^|\n)-{2,} ?Original Message/i,
    ~r/(^|\n)From: [^\n]+\n\s*Sent: /,
    ~r/(^|\n)>/
  ]

  @doc false
  # What they wrote, and the quoted history under it, kept apart so the thread
  # shows the new words and folds the rest away.
  def split_quote(nil), do: {"", ""}

  def split_quote(body) do
    body = body |> String.replace("\r\n", "\n") |> String.replace("\r", "\n")

    cut =
      @quote_starts
      |> Enum.flat_map(fn re ->
        case Regex.run(re, body, return: :index) do
          [{at, _} | _] -> [at]
          _ -> []
        end
      end)
      |> Enum.min(fn -> nil end)

    case cut do
      nil ->
        {String.trim(body), ""}

      at ->
        {body |> binary_part(0, at) |> String.trim(),
         body |> binary_part(at, byte_size(body) - at) |> String.trim()}
    end
  end

  defp snippet(body) do
    {said, _quoted} = split_quote(body)
    said = said |> String.replace(~r/\s+/, " ") |> String.trim()
    if String.length(said) > 110, do: String.slice(said, 0, 110) <> "…", else: said
  end

  defp when_label(%DateTime{} = at) do
    if DateTime.to_date(at) == Date.utc_today(),
      do: Calendar.strftime(at, "%H:%M"),
      else: Calendar.strftime(at, "%b %-d")
  end

  defp thread_link(base, prospect_id), do: base <> "/replies?p=#{prospect_id}"

  @impl true
  def render(assigns) do
    assigns =
      assign(
        assigns,
        :person,
        case assigns.thread do
          [first | _] -> first.prospect
          [] -> nil
        end
      )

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

    <div :if={@show == :all and @conversations == []} class="card bg-base-100 shadow-sm">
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

    <div
      :if={@show == :waiting or @conversations != []}
      id="mailbox"
      class="grid gap-4 sm:grid-cols-[14rem_1fr] lg:grid-cols-[18rem_1fr] sm:h-[calc(100vh-13rem)] sm:min-h-[28rem]"
    >
      <%!-- The list. On a phone it gives way to the thread once one is picked. --%>
      <nav
        id="conversations"
        aria-label="Conversations"
        class={[
          "card bg-base-100 shadow-sm overflow-hidden sm:flex sm:flex-col sm:min-h-0",
          @picked && "hidden"
        ]}
      >
        <div
          :if={@conversations == []}
          class="p-6 text-center text-sm text-base-content/60"
        >
          <.icon name="hero-check-circle" class="size-8 text-success/60" />
          <p class="mt-2 font-medium text-base-content">All caught up</p>
          <p>Everyone who wrote back has an answer or doesn't need one.</p>
        </div>
        <ul class="divide-y divide-base-200 sm:flex-1 sm:overflow-y-auto">
          <li :for={c <- @conversations} id={"conversation-#{c.prospect.id}"}>
            <.link
              patch={thread_link(@base, c.prospect.id)}
              class={[
                "block px-4 py-3 hover:bg-base-200/60 border-l-4",
                if(c.prospect.id == @selected,
                  do: "bg-base-200 border-primary",
                  else: "border-transparent"
                )
              ]}
            >
              <div class="flex items-baseline justify-between gap-2">
                <span class={["truncate", c.waiting && "font-semibold"]}>
                  {Prospect.display_name(c.prospect)}
                </span>
                <span class="text-xs text-base-content/50 shrink-0">
                  {when_label(c.latest.received_at)}
                </span>
              </div>
              <div class="flex items-center gap-1.5 text-sm">
                <span :if={c.waiting} class="size-2 rounded-full bg-info shrink-0" title="Waiting" />
                <span class={[
                  "truncate",
                  if(c.waiting, do: "font-medium", else: "text-base-content/70")
                ]}>
                  {c.latest.subject || "(no subject)"}
                </span>
                <span :if={c.count > 1} class="text-xs text-base-content/50 shrink-0">
                  {c.count}
                </span>
              </div>
              <div class="text-xs text-base-content/50 line-clamp-2 mt-0.5">
                <span :if={c.latest.automated} class="badge badge-xs badge-warning mr-1">
                  automated
                </span>
                {snippet(c.latest.body)}
              </div>
            </.link>
          </li>
        </ul>
      </nav>

      <section
        :if={is_nil(@person)}
        id="no-thread"
        class="card bg-base-100 shadow-sm hidden sm:flex items-center justify-center text-center p-10 text-sm text-base-content/50"
      >
        <.icon name="hero-envelope-open" class="size-8 mb-2" />
        <p :if={@conversations == []}>
          Nothing waiting. Click <span class="font-medium">All</span> to read past conversations.
        </p>
        <p :if={@conversations != []}>Pick a conversation on the left.</p>
      </section>

      <%!-- The open conversation. --%>
      <section
        :if={@person}
        id="thread"
        class={[
          "card bg-base-100 shadow-sm overflow-hidden sm:flex sm:flex-col sm:min-h-0",
          not @picked && "hidden"
        ]}
      >
        <header class="px-5 py-4 border-b border-base-200 flex flex-wrap items-start justify-between gap-3">
          <div class="min-w-0">
            <.link
              patch={@base <> "/replies"}
              class="sm:hidden text-sm link link-hover mb-1 inline-block"
            >
              <.icon name="hero-arrow-left" class="size-3.5" /> All replies
            </.link>
            <h2 class="text-lg font-semibold truncate">
              <.link navigate={@base <> "/prospects/#{@person.id}/edit"} class="hover:text-primary">
                {Prospect.display_name(@person)}
              </.link>
            </h2>
            <div class="text-xs text-base-content/50 truncate">
              {@person.email}<span :if={
                @person.company && Prospect.display_name(@person) != @person.company
              }> · {@person.company}</span>
            </div>
          </div>
          <div class="flex flex-wrap items-center gap-2">
            <.link
              :if={MapSet.member?(@contacts, @person.id)}
              navigate={@base <> "/contacts"}
              class="badge badge-sm badge-success gap-1"
            >
              <.icon name="hero-star" class="size-3" /> Contact
            </.link>
            <%!-- An out-of-office that slipped through, or a reply matched to
            the wrong person, should not cost somebody the rest of the
            sequence. --%>
            <button
              :if={@person.status == "replied"}
              phx-click="undo_reply"
              phx-value-id={@person.id}
              class="btn btn-xs btn-ghost"
              title="Not a real reply — resume their campaign"
            >
              Undo
            </button>
          </div>
        </header>

        <div class="p-5 space-y-4 sm:flex-1 sm:overflow-y-auto">
          <div :for={reply <- @thread} class="space-y-3">
            <%!-- The email of ours they were answering, folded: it's context. --%>
            <details
              :if={reply.message && reply.message.sent_at}
              id={"sent-#{reply.id}"}
              class="rounded-box border border-base-200 px-4 py-2 text-sm"
            >
              <summary class="cursor-pointer text-base-content/60">
                You sent “{reply.message.subject}” · {Calendar.strftime(
                  reply.message.sent_at,
                  "%b %-d, %H:%M"
                )}
              </summary>
              <p class="whitespace-pre-line mt-2 text-base-content/70">{reply.message.body}</p>
            </details>

            <article id={"reply-#{reply.id}"} class="rounded-box border border-base-300 p-4">
              <div class="flex flex-wrap items-start justify-between gap-2">
                <div class="min-w-0">
                  <div class="font-medium">{reply.subject || "(no subject)"}</div>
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
                </div>
              </div>

              <% {said, quoted} = split_quote(reply.body) %>
              <p :if={said != ""} class="text-sm whitespace-pre-line mt-3">{said}</p>
              <details :if={quoted != ""} class="mt-2">
                <summary class="cursor-pointer text-xs text-base-content/50">
                  Show quoted text
                </summary>
                <p class="text-xs text-base-content/50 whitespace-pre-line mt-1">{quoted}</p>
              </details>

              <div :if={not reply.automated} class="flex flex-wrap gap-2 mt-3">
                <%= if suppressed?(reply, @suppressed) do %>
                  <span class="text-xs text-base-content/50">
                    On the do-not-contact list, so it can't be answered from here.
                  </span>
                <% else %>
                  <button
                    :if={@answering != reply.id}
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
            </article>

            <article
              :for={answer <- reply.answers}
              id={"answer-#{answer.id}"}
              class={[
                "rounded-box p-4 ml-6 sm:ml-12",
                if(answer.status == "failed",
                  do: "border border-error bg-error/5",
                  else: "bg-primary/5 border border-primary/20"
                )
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
            </article>

            <.form
              :if={@answering == reply.id}
              for={@form}
              id="answer-form"
              phx-change="draft"
              phx-submit="send"
              class="ml-6 sm:ml-12 space-y-2"
            >
              <div class="text-xs text-base-content/50">
                To {reply.from_email} · {Answering.subject(reply)}
              </div>
              <.input
                field={@form[:body]}
                type="textarea"
                rows="8"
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
          </div>
        </div>
      </section>
    </div>
    """
  end
end
