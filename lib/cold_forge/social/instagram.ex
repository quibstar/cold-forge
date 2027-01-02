defmodule ColdForge.Social.Instagram do
  @moduledoc """
  Meta's publishing calls for Instagram: make a container from a public link to
  the video or picture, wait until Instagram has processed it, publish it.

  The logins come from `SOCIAL_INSTAGRAM` (see `config/runtime.exs`), one per
  project slug. A project without one can't post.
  """

  @graph "https://graph.facebook.com/v21.0"

  @doc "The project's Instagram login, or nil."
  def login(project_slug),
    do: Application.get_env(:cold_forge, :instagram_logins, %{})[project_slug]

  @doc "Reads the base64 JSON in `SOCIAL_INSTAGRAM`; `%{}` when it isn't set."
  def parse_logins(value) when value in [nil, ""], do: %{}

  def parse_logins(value) do
    for {slug, %{"ig_user_id" => id, "token" => token}} <-
          value |> Base.decode64!() |> Jason.decode!(),
        into: %{},
        do: {slug, %{ig_user_id: id, token: token}}
  end

  @doc "Hands Instagram the file. Returns the container's id."
  def create(login, kind, media_url, text) do
    media =
      if kind == "video",
        do: [media_type: "REELS", video_url: media_url, share_to_feed: "true"],
        else: [image_url: media_url]

    with {:ok, %{"id" => id}} <-
           post(login, "#{login.ig_user_id}/media", media ++ [caption: text]),
         do: {:ok, id}
  end

  @doc "`{:ok, :ready | :processing}` or `{:error, reason}`."
  def status(login, container_id) do
    case get(login, container_id, "status_code,status") do
      {:ok, %{"status_code" => "FINISHED"}} ->
        {:ok, :ready}

      {:ok, %{"status_code" => "IN_PROGRESS"}} ->
        {:ok, :processing}

      {:ok, body} ->
        {:error, {:rejected, body["status"] || body["status_code"] || "No reason given"}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc "Puts the post out. Returns its id."
  def publish(login, container_id) do
    with {:ok, %{"id" => id}} <-
           post(login, "#{login.ig_user_id}/media_publish", creation_id: container_id),
         do: {:ok, id}
  end

  @doc "The post's link, or nil."
  def link(login, media_id) do
    case get(login, media_id, "permalink") do
      {:ok, %{"permalink" => "https://" <> _ = url}} -> url
      _ -> nil
    end
  end

  defp post(login, path, form),
    do:
      request(method: :post, url: "#{@graph}/#{path}", form: form ++ [access_token: login.token])

  defp get(login, path, fields),
    do:
      request(
        method: :get,
        url: "#{@graph}/#{path}",
        params: [fields: fields, access_token: login.token]
      )

  # `{:rejected, message}` is Meta saying no. `:unknown` means no clear answer
  # came back, so the call may have gone through.
  defp request(options) do
    options
    |> Keyword.merge(retry: false, receive_timeout: 60_000)
    |> Keyword.merge(Application.get_env(:cold_forge, :instagram_req_options, []))
    |> Req.request()
    |> case do
      {:ok, %{status: 200, body: %{} = body}} when not is_map_key(body, "error") ->
        {:ok, body}

      {:ok, %{status: status, body: %{"error" => %{"message" => message}}}} when status < 500 ->
        {:error, {:rejected, message}}

      _ ->
        {:error, :unknown}
    end
  end
end
