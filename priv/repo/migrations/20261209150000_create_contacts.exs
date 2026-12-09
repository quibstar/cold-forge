defmodule ColdForge.Repo.Migrations.CreateContacts do
  use Ecto.Migration

  def change do
    # People in a project who are warm: interested, or asked to be contacted
    # later. One row per person; see ColdForge.Contacts.
    create table(:contacts) do
      add :project_id, references(:projects, on_delete: :delete_all), null: false
      add :prospect_id, references(:prospects, on_delete: :delete_all), null: false
      # interested | later | done
      add :status, :string, null: false, default: "interested"
      add :follow_up_on, :date
      add :notes, :text
      # The reply they were saved from, when there was one.
      add :reply_id, references(:replies, on_delete: :nilify_all)

      timestamps(type: :utc_datetime)
    end

    create unique_index(:contacts, [:prospect_id])
    create index(:contacts, [:project_id, :status, :follow_up_on])
  end
end
