defmodule ColdForge.Inbox.Answering do
  @moduledoc """
  Answering a reply from the Replies page.

  The answer goes out from the address the person was written to, threaded
  under their email, so in their inbox it reads as the next message in the
  same conversation rather than a new pitch. It carries no tracking and no
  unsubscribe footer: it is one person answering another who wrote first.

  Anybody on the suppression list is refused. They asked not to hear from us
  again, and a reply they sent before or after that doesn't undo it.
  """

  import Ecto.Query, warn: false

  alias ColdForge.Inbox.{Reply, ReplyAnswer}
  alias ColdForge.Mailer
  alias ColdForge.Outreach
  alias ColdForge.Outreach.{Campaign, Message, Project}
  alias ColdForge.Repo

  @doc """
  Sends `body` as an answer to `reply` and marks the reply answered.

  Returns `{:ok, answer}`, `{:error, :suppressed}`, `{:error, changeset}` for a
  blank answer, or `{:error, {:delivery, reason}}` when the provider refused it
  (the failed answer is kept so the attempt is visible).
  """
  def answer(%Reply{} = reply, body) do
    reply = Repo.preload(reply, [:message, prospect: :project], force: true)
    project = reply.prospect.project
    # An address-matched reply isn't tied to a send; their latest one is the
    # best guess at what they were answering.
    reply = %{reply | message: reply.message || latest_message(reply.prospect_id)}
    {from_name, from_email} = sender(reply, project)

    attrs = %{
      to_email: reply.from_email,
      from_email: from_email,
      subject: subject(reply),
      body: body || ""
    }

    changeset = ReplyAnswer.changeset(%ReplyAnswer{reply_id: reply.id}, attrs)

    cond do
      Outreach.suppressed?(reply.from_email) or Outreach.suppressed?(reply.prospect.email) ->
        {:error, :suppressed}

      not changeset.valid? ->
        {:error, %{changeset | action: :insert}}

      true ->
        send_answer(changeset, reply, project, {from_name, from_email})
    end
  end

  defp send_answer(changeset, reply, project, from) do
    # Inserted before delivery, like a campaign send, so a crash mid-send
    # leaves a row to look at rather than nothing.
    answer = Repo.insert!(changeset)

    answer =
      answer
      |> Ecto.Changeset.change(rfc_message_id: rfc_message_id(answer, elem(from, 1)))
      |> Repo.update!()

    case deliver(answer, reply, project, from) do
      {:ok, provider_id} ->
        now = now()

        {:ok, answer} =
          Repo.transaction(fn ->
            # Their earlier notes too: answering the latest answers the
            # conversation, and leaving the rest "waiting" would nag forever.
            Repo.update_all(
              from(r in Reply,
                where:
                  r.prospect_id == ^reply.prospect_id and r.received_at <= ^reply.received_at and
                    is_nil(r.answered_at)
              ),
              set: [answered_at: now]
            )

            answer
            |> Ecto.Changeset.change(
              status: "sent",
              sent_at: now,
              provider_message_id: provider_id
            )
            |> Repo.update!()
          end)

        {:ok, answer}

      {:error, reason} ->
        answer
        |> Ecto.Changeset.change(status: "failed", error: reason)
        |> Repo.update!()

        {:error, {:delivery, reason}}
    end
  end

  @doc "Sets a reply aside as needing no answer: a \"stop\", or one answered elsewhere."
  def dismiss(%Reply{} = reply),
    do: reply |> Ecto.Changeset.change(dismissed_at: now()) |> Repo.update()

  @doc "Puts a set-aside reply back in the waiting list."
  def reopen(%Reply{} = reply),
    do: reply |> Ecto.Changeset.change(dismissed_at: nil) |> Repo.update()

  @doc "The subject an answer to this reply goes out with."
  def subject(%Reply{} = reply) do
    message =
      case reply.message do
        %Message{} = message -> message
        _ -> latest_message(reply.prospect_id)
      end

    original =
      present(reply.subject) || (message && present(message.subject)) || "your note"

    "Re: " <> strip_re(original)
  end

  defp strip_re(subject) do
    case Regex.run(~r/^\s*((re|fwd?|aw|sv)\s*:\s*)+/i, subject) do
      [prefix | _] -> String.slice(subject, String.length(prefix)..-1//1)
      nil -> subject
    end
  end

  defp deliver(answer, reply, project, from) do
    thread =
      Enum.reject(
        [reply.message && reply.message.rfc_message_id, reply.rfc_message_id],
        &is_nil/1
      )

    text = text_body(answer.body, reply)

    email =
      Swoosh.Email.new()
      |> Swoosh.Email.to(answer.to_email)
      |> Swoosh.Email.from(from)
      |> Swoosh.Email.subject(answer.subject)
      |> Swoosh.Email.text_body(text)
      |> Swoosh.Email.html_body(html_body(answer.body, reply))
      |> maybe_reply_to(project)
      |> Swoosh.Email.header("Message-ID", "<#{answer.rfc_message_id}>")
      |> thread_headers(thread)

    case Mailer.deliver(email) do
      {:ok, response} -> {:ok, provider_message_id(response)}
      {:error, reason} -> {:error, inspect(reason)}
    end
  end

  # In-Reply-To names their email when we know its id, else our send they
  # answered; References carries both so every mail app finds the thread.
  defp thread_headers(email, []), do: email

  defp thread_headers(email, ids) do
    email
    |> Swoosh.Email.header("In-Reply-To", "<#{List.last(ids)}>")
    |> Swoosh.Email.header("References", Enum.map_join(ids, " ", &"<#{&1}>"))
  end

  defp text_body(body, %Reply{} = reply) do
    case present(reply.body) do
      nil ->
        body

      theirs ->
        quoted = theirs |> String.split(~r/\r?\n/) |> Enum.map_join("\n", &("> " <> &1))
        "#{body}\n\n#{attribution(reply)}\n#{quoted}\n"
    end
  end

  defp html_body(body, %Reply{} = reply) do
    mine = paragraphs(body)

    case present(reply.body) do
      nil ->
        wrap(mine)

      theirs ->
        wrap("""
        #{mine}
        <p style="color:#6b7280;margin:16px 0 4px">#{escape(attribution(reply))}</p>
        <blockquote style="margin:0;padding-left:12px;border-left:2px solid #d1d5db;color:#4b5563">#{paragraphs(theirs)}</blockquote>
        """)
    end
  end

  defp wrap(inner),
    do:
      ~s(<div style="font-family:-apple-system,Segoe UI,Helvetica,Arial,sans-serif;font-size:15px;line-height:1.5;color:#111827">#{inner}</div>)

  defp paragraphs(text) do
    text
    |> String.split(~r/\r?\n\s*\r?\n/)
    |> Enum.map_join("", fn para ->
      "<p style=\"margin:0 0 12px\">" <>
        (para |> escape() |> String.replace(~r/\r?\n/, "<br>")) <> "</p>"
    end)
  end

  defp escape(text), do: text |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()

  defp attribution(%Reply{} = reply) do
    "On #{Calendar.strftime(reply.received_at, "%b %-d, %Y")}, #{reply.from_email} wrote:"
  end

  # The address they were written from: the campaign's own when there is a
  # send to go by, else the project's.
  defp sender(%Reply{message: message}, %Project{} = project) do
    campaign =
      case message do
        %Message{enrollment_id: id} when not is_nil(id) ->
          Repo.one(
            from c in Campaign,
              join: e in assoc(c, :enrollments),
              where: e.id == ^id
          )

        _ ->
          nil
      end

    {project.from_name, Campaign.sending_address(campaign, project)}
  end

  defp latest_message(prospect_id) do
    Repo.one(
      from m in Message,
        where: m.prospect_id == ^prospect_id and not is_nil(m.sent_at),
        order_by: [desc: m.sent_at],
        limit: 1
    )
  end

  defp rfc_message_id(answer, from_email) do
    domain =
      case String.split(from_email || "", "@") do
        [_local, domain] when domain != "" -> domain
        _ -> "cold-forge.invalid"
      end

    "#{answer.id}@#{domain}"
  end

  defp maybe_reply_to(email, %Project{reply_to: reply_to}) when reply_to not in [nil, ""],
    do: Swoosh.Email.reply_to(email, reply_to)

  defp maybe_reply_to(email, _project), do: email

  defp provider_message_id(%{id: id}), do: to_string(id)
  defp provider_message_id(%{"MessageId" => id}), do: to_string(id)
  defp provider_message_id(_), do: nil

  defp present(nil), do: nil

  defp present(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second)
end
