defmodule ColdForgeWeb.InboundController do
  @moduledoc """
  Where replies arrive.

  Deliberately provider-shaped rather than provider-specific: SES-via-SNS,
  Mailgun, Postmark and SendGrid all POST a JSON body with the same handful of
  facts under different names, so the parsing normalises them and the matching
  never learns which one it is talking to.

  Authenticated by a shared secret in the URL rather than a session — the caller
  is a machine with no cookie. Without a configured secret the endpoint refuses
  everything, so a deploy that forgets to set one fails closed rather than
  accepting mail from anyone who finds the path.
  """
  use ColdForgeWeb, :controller

  require Logger

  alias ColdForge.{Inbox, SNS}

  def create(conn, %{"token" => token} = params) do
    with true <- ColdForgeWeb.WebhookAuth.authorized?(token),
         verdict when verdict in [:ok, :not_signed] <- SNS.Signature.verify(params) do
      params |> SNS.unwrap() |> dispatch(conn)
    else
      false ->
        conn |> put_status(:unauthorized) |> json(%{error: "unauthorized"})

      {:error, reason} ->
        Logger.warning("rejected SNS inbound payload: #{inspect(reason)}")
        conn |> put_status(:forbidden) |> json(%{error: "bad signature"})
    end
  end

  # SES delivers over SNS, which wraps the real payload in its own envelope.
  # Without unwrapping, every field parses to nil and the reply is silently
  # dropped as unmatched.
  defp dispatch({:confirmation, url, topic_arn}, conn) do
    case SNS.confirm(url, topic_arn) do
      :ok ->
        Logger.info("confirmed SNS inbound subscription on #{topic_arn}")
        json(conn, %{status: "confirmed"})

      {:error, reason} ->
        Logger.warning("could not confirm SNS subscription (#{inspect(reason)}): #{url}")
        json(conn, %{status: "confirmation_pending"})
    end
  end

  defp dispatch({:unsubscribe_confirmation, _url}, conn) do
    Logger.warning("SNS unsubscribe confirmation — inbound replies have been detached")
    json(conn, %{status: "ok"})
  end

  defp dispatch({kind, payload}, conn) when kind in [:notification, :raw] do
    payload |> parse() |> handle(conn)
  end

  defp handle(email, conn) do
    case Inbox.receive_email(email) do
      {:ok, :duplicate} ->
        json(conn, %{status: "duplicate"})

      {:ok, reply} ->
        prospect = ColdForge.Repo.get!(ColdForge.Outreach.Prospect, reply.prospect_id)
        :ok = Inbox.forward_later(email, prospect.project_id, prospect.id)
        json(conn, %{status: "recorded", matched_by: reply.matched_by})

      {:error, :no_match} ->
        # Mail from somebody we have never written to. Routine at a public
        # address, and a 200 keeps the provider from retrying it forever. Still
        # forwarded when it was sent to a project's address: a person writing
        # to it is a person, whether or not they are on a list.
        case Inbox.project_for_recipients(email.to) do
          nil -> :ok
          project -> :ok = Inbox.forward_later(email, project.id)
        end

        json(conn, %{status: "ignored"})

      {:error, reason} ->
        Logger.error("inbound reply failed: #{inspect(reason)}")
        conn |> put_status(:unprocessable_entity) |> json(%{error: "could not record"})
    end
  end

  @doc """
  Normalises a provider's payload into what `ColdForge.Inbox` expects.

  Each provider spells the same fields differently; SES wraps them a layer
  deeper again, under an SNS envelope.
  """
  def parse(params) do
    mail = params["mail"] || params

    %{
      # SES's `source` is the envelope sender, which auto-responders leave empty
      # on purpose (`<>`), so the From header stands in for it.
      from:
        first_present([
          params["from"],
          params["sender"],
          params["From"],
          envelope_sender(mail["source"]),
          List.first(List.wrap(get_in(mail, ["commonHeaders", "from"])))
        ]),
      subject:
        first_present([
          params["subject"],
          params["Subject"],
          get_in(mail, ["commonHeaders", "subject"])
        ]),
      body:
        first_present([
          params["text"],
          params["body-plain"],
          params["TextBody"],
          params["stripped-text"],
          readable(params["content"])
        ]),
      to: params["to"] || params["To"] || mail["destination"],
      in_reply_to:
        first_present([
          params["in_reply_to"],
          params["In-Reply-To"],
          get_in(params, ["headers", "In-Reply-To"]),
          header(mail, "in-reply-to")
        ]),
      references:
        first_present([
          params["references"],
          params["References"],
          get_in(params, ["headers", "References"]),
          header(mail, "references")
        ]),
      headers: params["headers"] || headers_map(mail),
      # Their email's own Message-ID, so an answer from the Replies page lands
      # in the same thread. Distinct from `external_id`, which for SES is the
      # provider's handle and never appears in anybody's inbox.
      rfc_message_id:
        first_present([
          get_in(mail, ["commonHeaders", "messageId"]),
          header(mail, "message-id"),
          get_in(params, ["headers", "Message-ID"]),
          get_in(params, ["headers", "Message-Id"]),
          params["Message-Id"]
        ]),
      external_id:
        first_present([
          params["external_id"],
          params["MessageID"],
          params["message-id"],
          mail["messageId"]
        ]),
      received_at:
        parse_time(first_present([params["received_at"], params["Date"], mail["timestamp"]]))
    }
  end

  # SES delivers headers as a list of name/value maps rather than an object.
  defp headers_map(%{"headers" => headers}) when is_list(headers) do
    Map.new(headers, fn h -> {String.downcase(h["name"] || ""), h["value"]} end)
  end

  defp headers_map(_), do: %{}

  defp header(mail, name) do
    mail |> headers_map() |> Map.get(name)
  end

  # SES sends the whole raw message under "content"; keep only what a person
  # wrote.
  defp readable(content) do
    if ColdForge.Inbox.Mime.raw_message?(content),
      do: ColdForge.Inbox.Mime.text_body(content),
      else: content
  end

  defp envelope_sender(source) when is_binary(source) do
    if String.trim(source) in ["", "<>"], do: nil, else: source
  end

  defp envelope_sender(_), do: nil

  defp first_present(values) do
    Enum.find(values, fn v -> is_binary(v) and String.trim(v) != "" end)
  end

  # An unparseable date is not worth rejecting a reply over; "now" is close
  # enough for something that just arrived.
  defp parse_time(nil), do: DateTime.utc_now()

  defp parse_time(value) do
    case DateTime.from_iso8601(value) do
      {:ok, dt, _offset} -> dt
      _ -> DateTime.utc_now()
    end
  end
end
