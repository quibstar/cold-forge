defmodule ColdForge.Repo.Migrations.PostToInstagram do
  use Ecto.Migration

  def change do
    alter table(:social_deliveries) do
      # The words for this site, as they'll be posted.
      add :text, :text
      # The video or picture, under ColdForge.Uploads. Only set on a post the
      # server puts out itself.
      add :media_path, :string
      # Instagram's id for the upload, then for the post.
      add :container_id, :string
      add :container_at, :utc_datetime
      add :remote_id, :string
      add :error, :text
    end
  end
end
