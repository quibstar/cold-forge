defmodule ColdForge.Workers.SendContactEmails do
  @moduledoc """
  Every 15 minutes, sends the contact emails whose day and hour have come
  (`ColdForge.Contacts.FollowUps`).
  """
  use Oban.Worker, queue: :scheduler, max_attempts: 1

  @impl Oban.Worker
  def perform(_job) do
    ColdForge.Contacts.FollowUps.send_due()
    :ok
  end
end
