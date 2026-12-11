defmodule ColdForge.Contacts.FollowUps do
  @moduledoc """
  Emails to contacts, written ahead and sent on the day you pick: "I'll check
  back in March" written in December, and sent in March without anyone
  remembering to.

  It goes out at 9am on that day in the project's timezone
  (`ColdForge.Workers.SendContactEmails` looks every 15 minutes):

    * to someone who wrote to us, as an answer to their latest email, in the
      same thread (`ColdForge.Inbox.Answering`), with no footer;
    * to someone who never wrote, as a new email with the subject you gave,
      and the unsubscribe line and postal address cold mail carries.

  Held, not sent, when things changed after it was written: they wrote back
  since (read that first), they unsubscribed, or the contact was marked done.
  A held email stays on the contact with the reason, to cancel or rewrite.
  """
  import Ecto.Query, warn: false
  require Logger

  alias ColdForge.Contacts.{Contact, Email}
  alias ColdForge.Inbox.{Answering, Reply}
  alias ColdForge.{Mailer, Outreach, Repo}
  alias ColdForge.Outreach.{Campaign, Project, Prospect}
  alias ColdForge.Sending
  alias ColdForge.Sending.Renderer

  # The hour it goes out on its day, in the project's timezone.
  @send_hour 9

  @doc "A blank email for the form: a greeting and the project's sign-off."
  def new(%Contact{} = contact) do
    contact = Repo.preload(contact, prospect: :project)
    project = contact.prospect.project

    hello =
      case contact.prospect.first_name do
        name when is_binary(name) and name != "" -> "Hi #{String.trim(name)},"
        _ -> "Hi there,"
      end

    sign_off = present(project.signature) || project.from_name || ""

    %Email{
      contact_id: contact.id,
      send_on: default_day(contact.follow_up_on),
      body: "#{hello}\n\n\n\n#{sign_off}"
    }
  end

  # Their follow-up day, unless it has passed: then tomorrow.
  defp default_day(%Date{} = day) do
    if Date.compare(day, Date.utc_today()) == :gt, do: day, else: default_day(nil)
  end

  defp default_day(nil), do: Date.add(Date.utc_today(), 1)

  def change(%Contact{} = contact, %Email{} = email, attrs \\ %{}) do
    Email.changeset(email, attrs, needs_subject?: is_nil(thread_reply(contact)))
  end

  @doc """
  Schedules an email. `{:ok, email}`, or `{:error, changeset}`.
  """
  def schedule(%Contact{} = contact, attrs) do
    contact = Repo.preload(contact, prospect: :project)

    contact
    |> change(%Email{contact_id: contact.id}, attrs)
    |> then(fn changeset ->
      case Ecto.Changeset.get_field(changeset, :send_on) do
        %Date{} = date ->
          Ecto.Changeset.put_change(changeset, :send_at, send_at(date, contact.prospect.project))

        _ ->
          changeset
      end
    end)
    |> Repo.insert()
  end

  @doc "Stops a scheduled or held email from going out."
  def cancel(%Email{status: status} = email) when status in ["scheduled", "held"],
    do: email |> Ecto.Changeset.change(status: "canceled") |> Repo.update()

  def cancel(%Email{} = email), do: {:ok, email}

  def get!(id), do: Repo.get!(Email, id)

  @doc """
  Whether it goes as an answer in their thread (the reply it answers) or as
  a new email (nil).
  """
  def thread_reply(%Contact{prospect_id: prospect_id}) do
    Repo.one(
      from r in Reply,
        where: r.prospect_id == ^prospect_id and not r.automated,
        order_by: [desc: r.received_at],
        limit: 1
    )
  end

  # 9am on the day, in the project's timezone; already past (scheduled for
  # today, late), it goes at the next look.
  defp send_at(%Date{} = date, %Project{} = project) do
    tz = project.timezone || "Etc/UTC"
    naive = NaiveDateTime.new!(date, Time.new!(@send_hour, 0, 0))

    local =
      case DateTime.from_naive(naive, tz) do
        {:ok, dt} -> dt
        {:ambiguous, first, _} -> first
        {:gap, _, after_gap} -> after_gap
        {:error, _} -> DateTime.from_naive!(naive, "Etc/UTC")
      end

    local |> DateTime.shift_zone!("Etc/UTC") |> DateTime.truncate(:second)
  end

  ## Sending

  @doc "Sends every scheduled email whose time has come. Returns how many it tried."
  def send_due(now \\ DateTime.utc_now()) do
    Email
    |> where([e], e.status == "scheduled" and e.send_at <= ^now)
    |> order_by([e], asc: e.send_at)
    |> Repo.all()
    |> Enum.map(&deliver/1)
    |> length()
  end

  @doc "Sends one, or holds it with the reason. Returns the email as it ends up."
  def deliver(%Email{status: "scheduled"} = email) do
    contact = Repo.get(Contact, email.contact_id) |> Repo.preload(prospect: :project)

    cond do
      contact.status == "done" ->
        hold(email, "The contact was marked done.")

      suppressed?(contact.prospect) ->
        hold(email, "They unsubscribed or are on the do-not-email list.")

      wrote_since = wrote_since(contact, email) ->
        hold(
          email,
          "They wrote back on #{Calendar.strftime(wrote_since.received_at, "%b %-d")}. Read it before sending this."
        )

      reply = thread_reply(contact) ->
        send_in_thread(email, reply)

      true ->
        send_new(email, contact.prospect, contact.prospect.project)
    end
  end

  def deliver(%Email{} = email), do: email

  defp suppressed?(%Prospect{} = prospect),
    do: prospect.status == "unsubscribed" or Outreach.suppressed?(prospect.email)

  defp wrote_since(%Contact{prospect_id: prospect_id}, %Email{inserted_at: written}) do
    Repo.one(
      from r in Reply,
        where: r.prospect_id == ^prospect_id and not r.automated and r.received_at > ^written,
        order_by: [desc: r.received_at],
        limit: 1
    )
  end

  defp send_in_thread(email, reply) do
    case Answering.answer(reply, email.body) do
      {:ok, answer} ->
        sent(email, %{
          reply_answer_id: answer.id,
          to_email: answer.to_email,
          rfc_message_id: answer.rfc_message_id,
          provider_message_id: answer.provider_message_id
        })

      {:error, :suppressed} ->
        hold(email, "They unsubscribed or are on the do-not-email list.")

      {:error, {:delivery, reason}} ->
        failed(email, reason)

      {:error, other} ->
        failed(email, inspect(other))
    end
  end

  defp send_new(email, %Prospect{email: to} = prospect, project)
       when is_binary(to) and to != "" do
    from = {project.from_name, Campaign.sending_address(nil, project)}
    domain = from |> elem(1) |> to_string() |> String.split("@") |> List.last()
    rfc_id = "#{email.id}@#{domain}"
    base_url = Sending.base_url(project)
    body = Renderer.append_footer(email.body, prospect, project, base_url)

    message =
      Swoosh.Email.new()
      |> Swoosh.Email.to(to)
      |> Swoosh.Email.from(from)
      |> Swoosh.Email.subject(email.subject || "")
      |> Swoosh.Email.text_body(body)
      |> Swoosh.Email.header("Message-ID", "<#{rfc_id}>")
      |> Swoosh.Email.header(
        "List-Unsubscribe",
        "<#{Renderer.unsubscribe_url(base_url, prospect)}>"
      )
      |> reply_to(project)

    case Mailer.deliver(message) do
      {:ok, response} ->
        sent(email, %{
          to_email: to,
          rfc_message_id: rfc_id,
          provider_message_id: provider_id(response)
        })

      {:error, reason} ->
        failed(email, inspect(reason))
    end
  end

  defp send_new(email, _prospect, _project), do: failed(email, "They have no email address.")

  defp reply_to(message, %Project{reply_to: r}) when r not in [nil, ""],
    do: Swoosh.Email.reply_to(message, r)

  defp reply_to(message, _project), do: message

  defp sent(email, attrs) do
    email
    |> Ecto.Changeset.change(Map.merge(attrs, %{status: "sent", sent_at: now(), note: nil}))
    |> Repo.update!()
  end

  defp hold(email, note) do
    email |> Ecto.Changeset.change(status: "held", note: note) |> Repo.update!()
  end

  defp failed(email, reason) do
    Logger.warning("contact email #{email.id} failed: #{reason}")
    email |> Ecto.Changeset.change(status: "failed", note: reason) |> Repo.update!()
  end

  defp provider_id(%{id: id}), do: to_string(id)
  defp provider_id(%{"MessageId" => id}), do: to_string(id)
  defp provider_id(_), do: nil

  defp present(nil), do: nil

  defp present(value) do
    case String.trim(value) do
      "" -> nil
      v -> v
    end
  end

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second)
end
