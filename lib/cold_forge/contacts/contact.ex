defmodule ColdForge.Contacts.Contact do
  @moduledoc """
  One warm person in a project: interested, or asked to hear back later. See
  `ColdForge.Contacts`.
  """
  use ColdForge.Schema
  import Ecto.Changeset

  @statuses ~w(interested later done)

  schema "contacts" do
    field :status, :string, default: "interested"
    field :follow_up_on, :date
    field :notes, :string

    belongs_to :project, ColdForge.Outreach.Project
    belongs_to :prospect, ColdForge.Outreach.Prospect
    belongs_to :reply, ColdForge.Inbox.Reply
    has_many :emails, ColdForge.Contacts.Email, preload_order: [asc: :send_at]

    timestamps(type: :utc_datetime)
  end

  def statuses, do: @statuses

  def label("interested"), do: "Interested"
  def label("later"), do: "Contact later"
  def label("done"), do: "Done"

  @doc false
  def changeset(contact, attrs) do
    contact
    |> cast(attrs, [:status, :follow_up_on, :notes])
    |> validate_required([:status])
    |> validate_inclusion(:status, @statuses)
    |> validate_length(:notes, max: 5_000)
    |> unique_constraint(:prospect_id, message: "is already a contact")
  end
end
