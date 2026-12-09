defmodule ColdForge.Workers.FindOwner do
  @moduledoc """
  Looks up one person's owner name on their website. See `ColdForge.Owners`.

  One at a time per person, on a queue of its own: each job is a few page
  visits and sometimes a Claude call, and nothing is waiting on it but the
  person's first email.
  """
  use Oban.Worker,
    queue: :owners,
    max_attempts: 4,
    unique: [keys: [:prospect_id], states: :incomplete, period: :infinity]

  alias ColdForge.Owners
  alias ColdForge.Outreach.Prospect
  alias ColdForge.Repo

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"prospect_id" => prospect_id}} = job) do
    with %Prospect{} = prospect <- Repo.get(Prospect, prospect_id),
         false <- looked_up?(prospect) do
      case Owners.find(prospect) do
        {:ok, _status} ->
          :ok

        {:wait, ms} ->
          {:snooze, max(div(ms, 1000), 5)}

        # Out of tries: settled as "error", or the half-hourly queueing would
        # find them unlooked-up and start them over for ever.
        {:error, reason} when job.attempt >= job.max_attempts ->
          Owners.give_up(prospect, reason)
          :ok

        {:error, reason} ->
          {:error, reason}
      end
    else
      _gone_or_done -> :ok
    end
  end

  defp looked_up?(prospect), do: Prospect.custom_field(prospect, "owner_status") != nil
end
