defmodule ColdForge.Inbox do
  @moduledoc """
  Replies coming back in.

  Matching runs strongest-first:

    1. `In-Reply-To` / `References` against the Message-ID we set on the send.
       Exact — it names one email to one person.
    2. Our own links quoted in the reply: the unsubscribe link (`/u/…`) names
       the prospect, a tracked link (`/c/…`) names the send. For when an email
       app drops the threading headers and the answer comes from another
       address than the one we wrote to (an office address forwarded to
       someone's own AOL account, as Pinellas Animal Foundation's was).
    3. The From address against a prospect. Weaker: it says who wrote, not what
       they were answering, and the same person may be in several campaigns.

  A matched reply stops that person's campaigns, for the same reason answering
  a survey does — following up on somebody who already wrote back is the
  fastest way to look like a machine.

  The exception is automated mail. An out-of-office is not a reply, and
  treating it as one would silently drop people out of campaigns while they are
  on holiday.
  """

  import Ecto.Query, warn: false

  alias ColdForge.Outreach
  alias ColdForge.Outreach.{Message, Project, Prospect}
  alias ColdForge.Tracking.TrackedLink
  alias ColdForge.Inbox.{Reply, ReplyAnswer}
  alias ColdForge.Repo

  @doc """
  Sends a copy of an inbound email to the project's inbox, later.

  `project_id` is the project it belongs to: the matched prospect's, or for mail
  from a stranger, the project whose from address it was sent to. Automated mail
  is not forwarded — an out-of-office is noise in an inbox.
  """
  def forward_later(params, project_id, prospect_id \\ nil) do
    if automated?(params) do
      :ok
    else
      %{
        project_id: project_id,
        prospect_id: prospect_id,
        from: params[:from],
        subject: params[:subject],
        body: params[:body]
      }
      |> ColdForge.Workers.ForwardReply.new()
      |> Oban.insert()

      :ok
    end
  end

  @doc """
  The project a stranger's mail was addressed to, by its from address — the
  project's own, or one of its campaigns' when a campaign sends from another.
  """
  def project_for_recipients(recipients) do
    addresses = recipients |> List.wrap() |> Enum.map(&normalize/1) |> Enum.reject(&is_nil/1)

    if addresses == [] do
      nil
    else
      Repo.one(
        from p in ColdForge.Outreach.Project,
          where: fragment("lower(?)", p.from_email) in ^addresses,
          limit: 1
      ) ||
        Repo.one(
          from p in ColdForge.Outreach.Project,
            join: c in assoc(p, :campaigns),
            where: fragment("lower(?)", c.from_email) in ^addresses,
            limit: 1
        )
    end
  end

  @doc """
  Records an inbound email.

  Takes what every inbound provider gives you, however it spells it:

      %{
        from: "sam@riveraroofing.com",
        subject: "Re: Quick question",
        body: "...",
        in_reply_to: "<token@cold.example>",
        references: ["<token@cold.example>"],
        received_at: ~U[...],
        external_id: "provider-id"
      }

  Returns `{:ok, reply}`, `{:ok, :duplicate}` when the provider redelivers, or
  `{:error, :no_match}` when the sender is nobody we've written to — which is
  most of what arrives at a public address, and is not a failure.
  """
  def receive_email(params) do
    from = normalize(params[:from])
    received_at = params[:received_at] || DateTime.utc_now()

    case match(from, params) do
      nil ->
        {:error, :no_match}

      {prospect, message, matched_by} ->
        attrs = %{
          prospect_id: prospect.id,
          message_id: message && message.id,
          from_email: from,
          subject: params[:subject],
          body: params[:body],
          matched_by: matched_by,
          automated: automated?(params) or bounce_notice?(params),
          received_at: DateTime.truncate(received_at, :second),
          external_id: params[:external_id],
          rfc_message_id: params[:rfc_message_id]
        }

        if already_recorded?(params[:external_id]) do
          {:ok, :duplicate}
        else
          insert_and_apply(attrs, prospect)
        end
    end
  end

  # Providers retry. Asked before opening the transaction rather than caught as
  # a constraint violation inside one: a violation aborts the surrounding
  # transaction, so there is no way to return "that's fine" from within it.
  defp already_recorded?(nil), do: false
  defp already_recorded?(""), do: false

  defp already_recorded?(external_id),
    do: Repo.exists?(from r in Reply, where: r.external_id == ^external_id)

  defp insert_and_apply(attrs, prospect) do
    Repo.transaction(fn ->
      # `mode: :savepoint` so a violation from a redelivery that slipped past the
      # check above rolls back only this insert, leaving the transaction usable.
      case %Reply{} |> Reply.changeset(attrs) |> Repo.insert(mode: :savepoint) do
        {:ok, reply} ->
          cond do
            # The address can't take mail, so nothing more should go to it.
            bounce_notice?(attrs) -> Outreach.mark_bounced(prospect, attrs.subject)
            # An out-of-office says the person is away, not that they answered.
            reply.automated -> :ok
            true -> Outreach.mark_replied(prospect)
          end

          reply

        {:error, changeset} ->
          if Keyword.has_key?(changeset.errors, :external_id),
            do: :duplicate,
            else: Repo.rollback(changeset)
      end
    end)
  end

  # A From header may be `Sam Rivera <sam@example.com>` or a bare address.
  defp normalize(nil), do: nil

  defp normalize(from) when is_binary(from) do
    case Regex.run(~r/<([^>]+)>/, from, capture: :all_but_first) do
      [address] -> clean(address)
      _ -> clean(from)
    end
  end

  defp clean(address), do: address |> String.trim() |> String.downcase()

  ## Matching

  defp match(nil, _params), do: nil

  defp match(from, params) do
    case match_by_message_id(params) do
      {prospect, message} ->
        {prospect, message, "exact"}

      nil ->
        case match_by_quoted_link(params[:body]) do
          {prospect, message} ->
            {prospect, message, "link"}

          nil ->
            case match_by_address(from) do
              nil -> nil
              prospect -> {prospect, nil, "address"}
            end
        end
    end
  end

  # Only links on our own hosts count: the app's, and each project's link host.
  # A token is random, so this is belt and braces, not the matching itself.
  @quoted_link ~r<https?://([A-Za-z0-9.-]+)(?::\d+)?/(u|c)/([A-Za-z0-9_-]{8,})>

  defp match_by_quoted_link(body) when is_binary(body) do
    hosts = our_hosts()

    @quoted_link
    |> Regex.scan(body, capture: :all_but_first)
    |> Enum.filter(fn [host, _kind, _token] -> String.downcase(host) in hosts end)
    |> Enum.find_value(fn [_host, kind, token] -> by_token(kind, token) end)
  end

  defp match_by_quoted_link(_body), do: nil

  defp by_token("u", token) do
    case Repo.get_by(Prospect, unsubscribe_token: token) do
      nil -> nil
      prospect -> {prospect, nil}
    end
  end

  defp by_token("c", token) do
    case Repo.one(from l in TrackedLink, where: l.token == ^token, preload: [message: :prospect]) do
      %TrackedLink{message: %Message{prospect: %Prospect{} = prospect} = message} ->
        {prospect, message}

      _ ->
        nil
    end
  end

  defp our_hosts do
    app = URI.parse(ColdForgeWeb.Endpoint.url()).host

    link_hosts =
      Repo.all(from p in Project, where: not is_nil(p.link_host), select: p.link_host)

    Enum.map([app | link_hosts], &String.downcase/1)
  end

  # `References` carries the whole thread, so a reply to a reply still names our
  # original. `In-Reply-To` is checked first because it names the direct parent.
  defp match_by_message_id(params) do
    ids =
      [params[:in_reply_to] | List.wrap(params[:references])]
      |> Enum.reject(&is_nil/1)
      |> Enum.flat_map(&extract_ids/1)
      |> Enum.uniq()

    case ids do
      [] ->
        nil

      ids ->
        Message
        |> where([m], m.rfc_message_id in ^ids)
        |> order_by([m], desc: m.sent_at)
        |> limit(1)
        |> preload(:prospect)
        |> Repo.one()
        |> case do
          nil -> match_by_answer_id(ids)
          message -> {message.prospect, message}
        end
    end
  end

  # A reply to an answer we sent from the Replies page. Our answer's References
  # names the original send too, so this is only reached when a mail app keeps
  # In-Reply-To and drops the rest.
  defp match_by_answer_id(ids) do
    from(a in ReplyAnswer,
      join: r in assoc(a, :reply),
      where: a.rfc_message_id in ^ids,
      order_by: [desc: a.inserted_at],
      limit: 1,
      preload: [reply: [:prospect, :message]]
    )
    |> Repo.one()
    |> case do
      nil -> nil
      answer -> {answer.reply.prospect, answer.reply.message}
    end
  end

  # Headers arrive as "<a@b> <c@d>" or already split; either way we want the
  # angle-bracketed ids.
  defp extract_ids(value) when is_binary(value) do
    case Regex.scan(~r/<([^>]+)>/, value, capture: :all_but_first) do
      [] -> [String.trim(value)]
      matches -> Enum.map(matches, fn [id] -> id end)
    end
  end

  defp extract_ids(_), do: []

  # Deliberately not scoped to a project: the same person may be a prospect for
  # two ideas, and a reply to either is still a reply from them. The most
  # recently mailed one wins.
  defp match_by_address(from) do
    from_prospect =
      Prospect
      |> where([p], p.email == ^from)
      |> Repo.all()

    case from_prospect do
      [] -> nil
      [only] -> only
      many -> most_recently_mailed(many)
    end
  end

  defp most_recently_mailed(prospects) do
    ids = Enum.map(prospects, & &1.id)

    latest =
      Message
      |> where([m], m.prospect_id in ^ids and not is_nil(m.sent_at))
      |> order_by([m], desc: m.sent_at)
      |> limit(1)
      |> Repo.one()

    case latest do
      nil -> List.first(prospects)
      message -> Enum.find(prospects, &(&1.id == message.prospect_id))
    end
  end

  ## Automated mail

  # Header-based first, because RFC 3834's `Auto-Submitted` and the de-facto
  # `X-Autoreply` are what well-behaved autoresponders set. The subject match is
  # a fallback for the ones that don't.
  @auto_subject ~r/\b(out of (the )?office|automatic reply|auto[- ]?reply|auto[- ]?response|on (annual )?leave|vacation|undeliverable|delivery status notification|mail delivery failed)\b/i

  @doc """
  Whether an inbound message looks like a machine rather than a person.

  Erring toward *not* automated on purpose: mistaking a real reply for an
  auto-responder means chasing somebody who already answered, which is the
  worse failure.
  """
  def automated?(params) do
    headers = params[:headers] || %{}

    auto_submitted =
      headers
      |> Map.new(fn {k, v} -> {String.downcase(to_string(k)), to_string(v)} end)
      |> then(fn h ->
        (h["auto-submitted"] || "") not in ["", "no"] or
          Map.has_key?(h, "x-autoreply") or
          Map.has_key?(h, "x-autorespond") or
          (h["precedence"] || "") in ["auto_reply", "bulk", "junk"]
      end)

    auto_submitted or Regex.match?(@auto_subject, params[:subject] || "")
  end

  # SES only reports a bounce when the receiving server refuses outright. Many
  # accept the mail and send a failure notice back later — a Google Group that
  # won't take outside mail, a mailbox whose forwarding is blocked — and those
  # arrive here as ordinary mail.
  @bounce_sender ~r/^(mailer-daemon|postmaster)@/i
  @bounce_subject ~r/\b(undeliverable|undelivered mail|delivery status notification \(failure\)|(mail )?delivery (has )?failed|delivery failure|returned mail|failure notice)\b/i
  # "Will keep trying" is not a failure.
  @delay_subject ~r/\b(delay(ed)?|warning)\b/i

  @doc """
  Whether an inbound message is a notice that our email couldn't be delivered.
  A delay notice doesn't count: the server is still trying.
  """
  def bounce_notice?(params) do
    subject = params[:subject] || ""
    from = normalize(params[:from_email] || params[:from]) || ""

    not Regex.match?(@delay_subject, subject) and
      (Regex.match?(@bounce_subject, subject) or Regex.match?(@bounce_sender, from))
  end

  ## Reading them

  @doc """
  A project's replies, newest first. `waiting: true` keeps only the ones still
  needing an answer (see `Reply.waiting?/1`).
  """
  def list_replies(project_id, limit \\ 100, opts \\ []) do
    from(r in Reply,
      join: p in assoc(r, :prospect),
      where: p.project_id == ^project_id,
      order_by: [desc: r.received_at],
      limit: ^limit,
      preload: [prospect: p, message: [], answers: []]
    )
    |> then(fn q -> if opts[:waiting], do: waiting(q), else: q end)
    |> ColdForge.Markets.within(opts[:market_id], :prospect_id)
    |> Repo.all()
  end

  @doc "How many replies on this project still need an answer."
  def waiting_count(project_id, opts \\ []) do
    from(r in Reply,
      join: p in assoc(r, :prospect),
      where: p.project_id == ^project_id,
      select: count(r.id)
    )
    |> waiting()
    |> ColdForge.Markets.within(opts[:market_id], :prospect_id)
    |> Repo.one()
  end

  defp waiting(query) do
    where(query, [r], not r.automated and is_nil(r.answered_at) and is_nil(r.dismissed_at))
  end

  def get_reply!(id), do: Repo.get!(Reply, id)

  @doc "Which of these addresses are on the suppression list."
  def suppressed_emails(emails) do
    emails = emails |> Enum.reject(&is_nil/1) |> Enum.map(&String.downcase/1) |> Enum.uniq()

    from(s in ColdForge.Outreach.Suppression, where: s.email in ^emails, select: s.email)
    |> Repo.all()
    |> MapSet.new()
  end

  @doc """
  Everything one person has sent back, oldest first, with the email each one
  answered and our answers to it: the thread the Replies page shows.
  """
  def conversation(prospect_id) do
    Reply
    |> where([r], r.prospect_id == ^prospect_id)
    |> order_by([r], asc: r.received_at)
    |> preload([:prospect, :message, answers: ^from(a in ReplyAnswer, order_by: a.inserted_at)])
    |> Repo.all()
  end

  def list_replies_for_prospect(prospect_id) do
    Reply
    |> where([r], r.prospect_id == ^prospect_id)
    |> order_by([r], desc: r.received_at)
    |> Repo.all()
  end

  @doc "How many people have written back on this project."
  def replied_count(project_id, opts \\ []) do
    from(r in Reply,
      join: p in assoc(r, :prospect),
      where: p.project_id == ^project_id and not r.automated,
      select: count(r.prospect_id, :distinct)
    )
    |> ColdForge.Markets.within(opts[:market_id], :prospect_id)
    |> Repo.one()
  end
end
