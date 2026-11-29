defmodule ColdForge.Workers.WriteOpener do
  @moduledoc """
  Puts one person in their half of the opener test and, for the personal
  half, writes their line. See `ColdForge.Openers`.

  One at a time per person. Its own queue, kept small: each job is a site
  visit and a Claude call, and nothing is waiting on it but the next send.
  """
  use Oban.Worker,
    queue: :openers,
    max_attempts: 4,
    unique: [keys: [:prospect_id], states: :incomplete, period: :infinity]

  alias ColdForge.Openers
  alias ColdForge.Outreach.{Campaign, Prospect}
  alias ColdForge.Repo

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"prospect_id" => prospect_id, "campaign_id" => campaign_id}}) do
    with %Prospect{} = prospect <- Repo.get(Prospect, prospect_id),
         false <- has_arm?(prospect),
         %Campaign{} = campaign <- Campaign |> Repo.get(campaign_id) |> Repo.preload(:project) do
      case Openers.write(prospect, campaign.project) do
        {:ok, _status} -> :ok
        {:wait, ms} -> {:snooze, max(div(ms, 1000), 5)}
        {:error, :no_api_key} -> {:cancel, :no_api_key}
        {:error, reason} -> {:error, reason}
      end
    else
      _gone_or_done -> :ok
    end
  end

  defp has_arm?(prospect), do: Prospect.custom_field(prospect, "opener_arm") != nil
end
