defmodule ColdForge.Workers.PostToInstagram do
  @moduledoc """
  Puts one post on Instagram. Instagram takes a while to process a video, so
  this hands it over, then looks back every 20 seconds and publishes it when
  it's ready.

  Uploading can be tried again safely. Publishing can't: when it isn't clear
  whether it went through, the post is marked failed for Kris to look at,
  because posting twice is worse than posting late.
  """
  use Oban.Worker,
    queue: :social,
    max_attempts: 5,
    unique: [
      period: :infinity,
      keys: [:id],
      states: [:available, :scheduled, :executing, :retryable]
    ]

  alias ColdForge.Social
  alias ColdForge.Social.{Delivery, Instagram}

  @look_again 20
  @give_up_after 20 * 60
  @unclear "It may have gone out. Check Instagram before trying again."

  @impl Oban.Worker
  def backoff(_job), do: 60

  @impl Oban.Worker
  def perform(%{args: %{"id" => id}} = job) do
    with %Delivery{} = delivery <- Social.get_delivery(id),
         %{} = login <- Instagram.login(delivery.post.project.slug) do
      step(delivery, login, job)
    else
      # Pulled since it was queued, or not connected: nothing to do.
      nil -> :ok
    end
  end

  # Stopped between asking Instagram to publish and hearing back.
  defp step(%{state: "posting"} = delivery, _login, _job), do: failed(delivery, @unclear)

  defp step(%{state: "waiting", container_id: nil} = delivery, login, job) do
    url = ColdForgeWeb.Endpoint.url() <> "/uploads/" <> delivery.media_path

    case Instagram.create(login, delivery.post.kind, url, delivery.text || "") do
      {:ok, container_id} ->
        Social.update_delivery!(delivery, %{container_id: container_id, container_at: now()})
        {:snooze, @look_again}

      {:error, reason} ->
        try_again(delivery, reason, job)
    end
  end

  defp step(%{state: "waiting"} = delivery, login, job) do
    case Instagram.status(login, delivery.container_id) do
      {:ok, :ready} ->
        publish(delivery, login)

      {:ok, :processing} ->
        if DateTime.diff(now(), delivery.container_at) < @give_up_after,
          do: {:snooze, @look_again},
          else: try_again(delivery, {:rejected, "Instagram was still processing it"}, job)

      {:error, reason} ->
        try_again(delivery, reason, job)
    end
  end

  defp step(_delivery, _login, _job), do: :ok

  defp publish(delivery, login) do
    delivery = Social.update_delivery!(delivery, %{state: "posting"})

    case Instagram.publish(login, delivery.container_id) do
      {:ok, media_id} ->
        # Saved before asking for the link, so a crash there can't lose it.
        delivery =
          Social.update_delivery!(delivery, %{state: "sent", remote_id: media_id, error: nil})

        Social.update_delivery!(delivery, %{url: Instagram.link(login, media_id)})
        :ok

      {:error, {:rejected, message}} ->
        failed(delivery, message)

      {:error, :unknown} ->
        failed(delivery, @unclear)
    end
  end

  # Each try needs a fresh upload.
  defp try_again(delivery, reason, job) do
    message = message(reason)

    if job.attempt >= job.max_attempts do
      failed(delivery, message)
    else
      Social.update_delivery!(delivery, %{container_id: nil, error: message})
      {:error, message}
    end
  end

  defp failed(delivery, message) do
    Social.update_delivery!(delivery, %{state: "failed", error: message})
    {:cancel, message}
  end

  defp message({:rejected, message}), do: message
  defp message(:unknown), do: "Instagram didn't answer."

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second)
end
