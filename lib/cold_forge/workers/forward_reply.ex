defmodule ColdForge.Workers.ForwardReply do
  @moduledoc """
  Sends a reply on to a person's own inbox.

  Replies come back to the sending domain so the app can see them and stop the
  drip; without this they would land there and nowhere else. The copy is sent
  from the project's own address — the only domain SES will send as — with
  Reply-To set to whoever wrote, so answering it from the inbox answers them.

  A job rather than a call in the request: SNS waits on the response, and a
  slow or failed send should be retried, not lose the reply.
  """
  use Oban.Worker, queue: :sending, max_attempts: 5

  alias ColdForge.{Mailer, Outreach}

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"project_id" => project_id} = args}) do
    project = Outreach.get_project!(project_id)

    case present(project.forward_replies_to) do
      nil ->
        :ok

      to ->
        sender = present(args["from"])

        email =
          Swoosh.Email.new()
          |> Swoosh.Email.to(to)
          |> Swoosh.Email.from(
            {"#{sender || "Unknown sender"} via Cold Forge", project.from_email}
          )
          |> reply_to(sender)
          |> Swoosh.Email.subject(subject(args["subject"]))
          |> Swoosh.Email.text_body(body(args, project, sender))

        case Mailer.deliver(email) do
          {:ok, _} -> :ok
          {:error, reason} -> {:error, reason}
        end
    end
  end

  # Mail with no address to answer still deserves a copy: without Reply-To,
  # answering the copy goes to the project's own address, which is harmless.
  defp reply_to(email, nil), do: email
  defp reply_to(email, sender), do: Swoosh.Email.reply_to(email, sender)

  defp subject(nil), do: "Reply to your outreach"
  defp subject(subject), do: "Reply: " <> String.replace_prefix(subject, "Re: ", "")

  defp body(args, project, sender) do
    link =
      case args["prospect_id"] do
        nil ->
          "They aren't one of your prospects in #{project.name}."

        id ->
          "Their drip has stopped. Prospect: " <>
            ColdForgeWeb.Endpoint.url() <> "/admin/p/#{project.id}/prospects/#{id}/edit"
      end

    # Answering from the Replies page keeps the thread on the address they were
    # written from and marks the reply answered; answering this email does
    # neither, so it is offered second.
    answer =
      case args["prospect_id"] do
        nil when is_nil(sender) ->
          "It came with no sender address, so it can't be answered from here."

        nil ->
          "Reply to this email to answer them directly."

        _ ->
          "Answer in Cold Forge: " <>
            ColdForgeWeb.Endpoint.url() <>
            "/admin/p/#{project.id}/replies\n" <>
            "Or reply to this email (it won't show as answered there)."
      end

    """
    #{sender || "Someone with no sender address"} replied:

    #{args["body"] || "(no text)"}

    ---
    #{link}
    #{answer}
    """
  end

  defp present(nil), do: nil

  defp present(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end
end
