defmodule ColdForge.Workers.QueueSocialPosts do
  @moduledoc """
  Every five minutes: queues each post whose time has come, and clears out
  videos that are no longer needed.
  """
  use Oban.Worker, queue: :scheduler, max_attempts: 1

  alias ColdForge.Social
  alias ColdForge.Workers.PostToInstagram

  @impl Oban.Worker
  def perform(_job) do
    for delivery <- Social.due(), do: Oban.insert!(PostToInstagram.new(%{id: delivery.id}))

    Social.clear_media()
    :ok
  end
end
