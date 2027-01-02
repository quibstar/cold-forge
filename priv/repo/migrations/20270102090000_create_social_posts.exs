defmodule ColdForge.Repo.Migrations.CreateSocialPosts do
  use Ecto.Migration

  def change do
    # One video or picture a project puts out. See ColdForge.Social.
    create table(:social_posts) do
      add :project_id, references(:projects, on_delete: :delete_all), null: false
      add :slug, :string, null: false
      # video | image
      add :kind, :string, null: false
      add :title, :text, null: false
      add :caption, :text
      add :publish_at, :utc_datetime, null: false
      add :image_path, :string
      add :synced_at, :utc_datetime, null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:social_posts, [:project_id, :slug])
    create index(:social_posts, [:project_id, :publish_at])

    # The same post on one site, with that site's numbers.
    create table(:social_deliveries) do
      add :post_id, references(:social_posts, on_delete: :delete_all), null: false
      add :site, :string, null: false
      # waiting | sent | failed
      add :state, :string, null: false
      add :goes_out_at, :utc_datetime, null: false
      add :url, :text
      add :views, :integer
      add :reach, :integer
      add :likes, :integer
      add :comments, :integer
      add :shares, :integer
      add :saves, :integer

      timestamps(type: :utc_datetime)
    end

    create unique_index(:social_deliveries, [:post_id, :site])
  end
end
