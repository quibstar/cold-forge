defmodule ColdForge.Repo.Migrations.AddAnswersToReplies do
  use Ecto.Migration

  def change do
    alter table(:replies) do
      # The inbound email's own Message-ID, so an answer can name it in
      # In-Reply-To and land in the same thread in their inbox. Null for replies
      # recorded before this column existed; those thread on our original send.
      add :rfc_message_id, :string
      # When it was dealt with: answered from Cold Forge, or marked as needing no
      # answer (a "stop", or one already answered from another inbox). A reply
      # with neither is waiting on us.
      add :answered_at, :utc_datetime
      add :dismissed_at, :utc_datetime
    end

    create table(:reply_answers) do
      add :reply_id, references(:replies, on_delete: :delete_all), null: false
      add :to_email, :citext, null: false
      add :from_email, :string, null: false
      add :subject, :string
      add :body, :text, null: false
      # Ours, so a reply to the answer matches the prospect exactly, the same
      # way a reply to a campaign send does.
      add :rfc_message_id, :string
      add :provider_message_id, :string
      add :status, :string, null: false, default: "pending"
      add :sent_at, :utc_datetime
      add :error, :text

      timestamps(type: :utc_datetime)
    end

    create index(:reply_answers, [:reply_id])
    create unique_index(:reply_answers, [:rfc_message_id])
  end
end
