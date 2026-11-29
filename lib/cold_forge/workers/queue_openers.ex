defmodule ColdForge.Workers.QueueOpeners do
  @moduledoc """
  Every half hour, queues an opener for anyone newly added to a campaign that
  has them turned on, so their line is ready before their first email.
  """
  use Oban.Worker, queue: :scheduler, max_attempts: 1

  @impl Oban.Worker
  def perform(_job) do
    ColdForge.Openers.queue_all()
    :ok
  end
end
