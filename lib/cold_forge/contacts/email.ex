defmodule ColdForge.Contacts.Email do
  @moduledoc """
  An email to a contact, written now and sent on a day you pick. See
  `ColdForge.Contacts.FollowUps`.
  """
  use ColdForge.Schema
  import Ecto.Changeset

  @statuses ~w(scheduled sent held failed canceled)

  schema "contact_emails" do
    field :subject, :string
    field :body, :string
    field :send_on, :date
    field :send_at, :utc_datetime
    field :status, :string, default: "scheduled"
    field :note, :string
    field :sent_at, :utc_datetime
    field :to_email, :string
    field :rfc_message_id, :string
    field :provider_message_id, :string

    belongs_to :contact, ColdForge.Contacts.Contact
    belongs_to :reply_answer, ColdForge.Inbox.ReplyAnswer

    timestamps(type: :utc_datetime)
  end

  def statuses, do: @statuses

  @doc """
  What's written: the body, the day, and a subject when it's a new email
  (`needs_subject?`). A day already past isn't allowed.
  """
  def changeset(email, attrs, opts \\ []) do
    email
    |> cast(attrs, [:subject, :body, :send_on])
    |> update_change(:subject, &String.trim/1)
    |> validate_required([:body, :send_on])
    |> validate_length(:body, min: 2, max: 20_000)
    |> validate_length(:subject, max: 200)
    |> then(fn cs ->
      if opts[:needs_subject?], do: validate_required(cs, [:subject]), else: cs
    end)
    |> validate_change(:send_on, fn :send_on, date ->
      if Date.compare(date, opts[:today] || Date.utc_today()) == :lt,
        do: [send_on: "is in the past"],
        else: []
    end)
  end
end
