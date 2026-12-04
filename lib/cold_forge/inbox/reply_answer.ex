defmodule ColdForge.Inbox.ReplyAnswer do
  @moduledoc """
  An answer sent from Cold Forge to somebody who wrote back.

  Kept apart from `ColdForge.Outreach.Message` on purpose: messages are the
  campaign's sends, and counting a one-to-one answer as one would inflate every
  "sent" number used to judge a drip.
  """
  use ColdForge.Schema
  import Ecto.Changeset

  @statuses ~w(pending sent failed)

  schema "reply_answers" do
    field :to_email, :string
    field :from_email, :string
    field :subject, :string
    field :body, :string
    field :rfc_message_id, :string
    field :provider_message_id, :string
    field :status, :string, default: "pending"
    field :sent_at, :utc_datetime
    field :error, :string

    belongs_to :reply, ColdForge.Inbox.Reply

    timestamps(type: :utc_datetime)
  end

  @doc false
  def changeset(answer, attrs) do
    answer
    |> cast(attrs, [:to_email, :from_email, :subject, :body])
    |> update_change(:body, &String.trim/1)
    |> validate_required([:to_email, :from_email, :body], message: "can't be blank")
    |> validate_inclusion(:status, @statuses)
  end
end
