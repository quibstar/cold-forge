defmodule ColdForge.Repo.Migrations.AddAlreadyListedCampaignToCampaigns do
  use Ecto.Migration

  def change do
    alter table(:campaigns) do
      # Where someone already on Furizzma goes instead of getting this
      # campaign's next email. See ColdForge.Furizzma.
      add :already_listed_campaign_id, references(:campaigns, on_delete: :nilify_all)
    end
  end
end
