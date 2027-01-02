defmodule ColdForge.Social.Delivery do
  @moduledoc """
  A post on one site, and that site's numbers.

  `sent` means the site has it, which can be days before `goes_out_at`: YouTube,
  Facebook and TikTok hold a post until its time. Instagram can't, so it stays
  `waiting` until then.
  """
  use ColdForge.Schema
  import Ecto.Changeset

  @sites ~w(youtube facebook instagram tiktok x linkedin)
  @counts [:views, :reach, :likes, :comments, :shares, :saves]

  schema "social_deliveries" do
    field :site, :string
    field :state, :string
    field :goes_out_at, :utc_datetime
    field :url, :string
    field :views, :integer
    field :reach, :integer
    field :likes, :integer
    field :comments, :integer
    field :shares, :integer
    field :saves, :integer

    belongs_to :post, ColdForge.Social.Post

    timestamps(type: :utc_datetime)
  end

  def label("youtube"), do: "YouTube"
  def label("tiktok"), do: "TikTok"
  def label("linkedin"), do: "LinkedIn"
  def label(site), do: String.capitalize(site)

  @doc false
  def changeset(delivery, attrs) do
    delivery
    |> cast(attrs, [:site, :state, :goes_out_at, :url | @counts])
    |> validate_required([:site, :state, :goes_out_at])
    |> validate_inclusion(:site, @sites)
    |> validate_inclusion(:state, ~w(waiting sent failed))
    |> validate_format(:url, ~r/^https:\/\//)
    |> unique_constraint([:post_id, :site])
  end
end
