defmodule ColdForge.Social.Post do
  @moduledoc "One video or picture a project puts out. See `ColdForge.Social`."
  use ColdForge.Schema
  import Ecto.Changeset

  schema "social_posts" do
    field :slug, :string
    field :kind, :string
    field :title, :string
    field :caption, :string
    field :publish_at, :utc_datetime
    # Under `ColdForge.Uploads`, like "social/furizzma/fee-vs-price.jpg".
    field :image_path, :string
    field :synced_at, :utc_datetime

    belongs_to :project, ColdForge.Outreach.Project
    has_many :deliveries, ColdForge.Social.Delivery, preload_order: [asc: :site]

    timestamps(type: :utc_datetime)
  end

  @fields [:slug, :kind, :title, :caption, :publish_at, :image_path, :synced_at]

  @doc false
  def changeset(post, attrs) do
    post
    |> cast(attrs, @fields)
    |> validate_required([:slug, :kind, :title, :publish_at, :synced_at])
    |> validate_inclusion(:kind, ~w(video image))
    |> unique_constraint([:project_id, :slug])
  end
end
