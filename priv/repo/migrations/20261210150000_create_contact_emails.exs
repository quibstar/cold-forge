defmodule ColdForge.Repo.Migrations.CreateContactEmails do
  use Ecto.Migration

  def change do
    # An email to a contact, written ahead and sent on its day. See
    # ColdForge.Contacts.FollowUps.
    create table(:contact_emails) do
      add :contact_id, references(:contacts, on_delete: :delete_all), null: false
      # Only for a new email; one that answers their reply takes "Re: <theirs>".
      add :subject, :string
      add :body, :text, null: false
      add :send_on, :date, null: false
      # 9am on send_on in the project's timezone.
      add :send_at, :utc_datetime, null: false
      # scheduled | sent | held | failed | canceled
      add :status, :string, null: false, default: "scheduled"
      # Why it was held or failed.
      add :note, :text
      add :sent_at, :utc_datetime
      add :to_email, :citext
      add :reply_answer_id, references(:reply_answers, on_delete: :nilify_all)
      add :rfc_message_id, :string
      add :provider_message_id, :string

      timestamps(type: :utc_datetime)
    end

    create index(:contact_emails, [:status, :send_at])
    create index(:contact_emails, [:contact_id])
  end
end
