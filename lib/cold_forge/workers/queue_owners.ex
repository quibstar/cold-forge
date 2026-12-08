defmodule ColdForge.Workers.QueueOwners do
  @moduledoc """
  Every half hour, queues an owner-name lookup for anyone newly added to a
  campaign that has them turned on, so their name is in before their first
  email.
  """
  use Oban.Worker, queue: :scheduler, max_attempts: 1

  @impl Oban.Worker
  def perform(_job) do
    ColdForge.Owners.queue_all()
    :ok
  end
end
