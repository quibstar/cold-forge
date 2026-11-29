defmodule ColdForge.Repo.Migrations.AddPersonalOpenersToCampaigns do
  use Ecto.Migration

  def change do
    alter table(:campaigns) do
      add :personal_openers, :boolean, null: false, default: false
    end
  end
end
