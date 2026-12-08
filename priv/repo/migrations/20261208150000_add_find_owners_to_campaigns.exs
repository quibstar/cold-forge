defmodule ColdForge.Repo.Migrations.AddFindOwnersToCampaigns do
  use Ecto.Migration

  def change do
    alter table(:campaigns) do
      add :find_owners, :boolean, null: false, default: false
    end
  end
end
