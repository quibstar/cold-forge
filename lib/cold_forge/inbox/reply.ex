defmodule ColdForge.Inbox.Reply do
  @moduledoc """
  A reply that came back from a prospect.

  Stored rather than merely acted on: the whole point of cold outreach is the
  conversations it starts, and "12 sent, 1 replied" is worth nothing without
  being able to read the one.
  """
  use ColdForge.Schema
  import Ecto.Changeset

  @matched_by ~w(exact link address)

  schema "replies" do
    field :from_email, :string
    field :subject, :string
    field :body, :string
    field :matched_by, :string
    field :automated, :boolean, default: false
    field :received_at, :utc_datetime
    field :external_id, :string
    field :rfc_message_id, :string
    field :answered_at, :utc_datetime
    field :dismissed_at, :utc_datetime

    belongs_to :prospect, ColdForge.Outreach.Prospect
    belongs_to :message, ColdForge.Outreach.Message
    has_many :answers, ColdForge.Inbox.ReplyAnswer, preload_order: [asc: :inserted_at]

    timestamps(type: :utc_datetime)
  end

  def matched_by_values, do: @matched_by

  @doc """
  Whether it still needs an answer from us: a person wrote, and nobody has
  answered or set it aside yet.
  """
  def waiting?(%__MODULE__{automated: true}), do: false
  def waiting?(%__MODULE__{answered_at: nil, dismissed_at: nil}), do: true
  def waiting?(%__MODULE__{}), do: false

  @doc false
  def changeset(reply, attrs) do
    reply
    |> cast(attrs, [
      :prospect_id,
      :message_id,
      :from_email,
      :subject,
      :body,
      :matched_by,
      :automated,
      :received_at,
      :external_id,
      :rfc_message_id
    ])
    |> validate_required([:prospect_id, :from_email, :matched_by, :received_at])
    |> validate_inclusion(:matched_by, @matched_by)
    |> update_change(:from_email, &(&1 |> String.trim() |> String.downcase()))
    |> update_change(:rfc_message_id, &strip_brackets/1)
    |> unique_constraint(:external_id)
    |> foreign_key_constraint(:prospect_id)
  end

  defp strip_brackets(nil), do: nil

  defp strip_brackets(id) do
    case Regex.run(~r/<([^>]+)>/, id, capture: :all_but_first) do
      [inner] -> inner
      _ -> String.trim(id)
    end
  end
end
