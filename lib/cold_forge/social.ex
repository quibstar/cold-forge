defmodule ColdForge.Social do
  @moduledoc """
  What each project has on social media: what went out, what's coming up, and
  how many people saw it.

  The uploader on Kris's Mac makes the posts and hands over everything it knows
  with `sync/2`. YouTube, Facebook, TikTok and LinkedIn hold a post until its
  time, so the Mac gives them theirs directly. Instagram can't, so Cold Forge
  puts those out itself: `ColdForge.Workers.QueueSocialPosts`.
  """
  import Ecto.Query

  alias ColdForge.Outreach.Project
  alias ColdForge.Repo
  alias ColdForge.Social.{Delivery, Post}
  alias ColdForge.Uploads

  @doc """
  Brings one project's posts in line with the uploader's list. Each post is a
  map with string keys: the fields of `Post`, plus `"deliveries"`.

  A post that's gone from the list was pulled before it went out, so it's
  deleted, unless a site already has it. All or nothing: one bad post leaves
  everything as it was.
  """
  def sync(project_slug, posts) when is_list(posts) do
    project = Repo.get_by!(Project, slug: project_slug)
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    Repo.transact(fn ->
      existing =
        from(p in Post, where: p.project_id == ^project.id, preload: :deliveries)
        |> Repo.all()
        |> Map.new(&{&1.slug, &1})

      with :ok <- save_all(posts, existing, project, now) do
        pulled = Map.drop(existing, Enum.map(posts, & &1["slug"]))

        for {_slug, post} <- pulled,
            Enum.all?(post.deliveries, &(&1.state in ~w(waiting failed))) do
          Repo.delete!(post)
        end

        {:ok, length(posts)}
      end
    end)
  end

  defp save_all(posts, existing, project, now) do
    Enum.reduce_while(posts, :ok, fn attrs, :ok ->
      post = existing[attrs["slug"]] || %Post{project_id: project.id, deliveries: []}

      with {:ok, saved} <-
             post |> Post.changeset(Map.put(attrs, "synced_at", now)) |> Repo.insert_or_update(),
           :ok <- save_deliveries(attrs["deliveries"] || [], post.deliveries, saved) do
        {:cont, :ok}
      else
        {:error, changeset} -> {:halt, {:error, {attrs["slug"], changeset.errors}}}
      end
    end)
  end

  defp save_deliveries(deliveries, existing, post) do
    Enum.reduce_while(deliveries, :ok, fn attrs, :ok ->
      delivery =
        Enum.find(existing, %Delivery{post_id: post.id}, &(&1.site == attrs["site"]))

      case delivery
           |> Delivery.changeset(keep_ours(delivery, attrs))
           |> Repo.insert_or_update() do
        {:ok, _} -> {:cont, :ok}
        {:error, changeset} -> {:halt, {:error, changeset}}
      end
    end)
  end

  # The Mac hears about a post Cold Forge put out (or couldn't) on its next run.
  # Until then it still calls it waiting, which mustn't send it out again.
  defp keep_ours(%{state: state}, %{"state" => "waiting"} = attrs)
       when state in ~w(posting sent failed),
       do: Map.drop(attrs, ~w(state url media_path))

  defp keep_ours(_delivery, attrs), do: attrs

  @doc "Instagram posts Cold Forge should put out now."
  def due do
    now = DateTime.utc_now()

    from(d in Delivery,
      where: d.site == "instagram" and d.state in ["waiting", "posting"],
      where: not is_nil(d.media_path) and d.goes_out_at <= ^now
    )
    |> Repo.all()
  end

  def get_delivery(id), do: Delivery |> Repo.get(id) |> Repo.preload(post: :project)

  def update_delivery!(delivery, changes),
    do: delivery |> Ecto.Changeset.change(changes) |> Repo.update!()

  @doc "Puts a failed post back in line. It goes out within five minutes."
  def try_again(project_id, delivery_id) do
    from(d in Delivery,
      join: p in assoc(d, :post),
      where: p.project_id == ^project_id and d.id == ^delivery_id,
      where: d.state == "failed" and not is_nil(d.media_path)
    )
    |> Repo.update_all(set: [state: "waiting", container_id: nil, error: nil])
    |> case do
      {1, _} -> :ok
      {0, _} -> :error
    end
  end

  @doc "What Cold Forge has put on Instagram, for the Mac's own records."
  def posted(project_slug) do
    from(d in Delivery,
      join: p in assoc(d, :post),
      join: project in assoc(p, :project),
      where: project.slug == ^project_slug and d.state == "sent" and not is_nil(d.remote_id),
      select: %{slug: p.slug, site: d.site, id: d.remote_id, url: d.url}
    )
    |> Repo.all()
  end

  @doc """
  Deletes videos and pictures no post is waiting on. A file stays for its first
  day, since it arrives just before the post that needs it.
  """
  def clear_media do
    needed =
      from(d in Delivery,
        where: d.state != "sent" and not is_nil(d.media_path),
        select: d.media_path
      )
      |> Repo.all()
      |> MapSet.new(&Path.basename/1)

    dir = Path.join(Uploads.dir(), "social/media")
    day_ago = System.os_time(:second) - 86_400

    for name <- list(dir), name not in needed, path = Path.join(dir, name), old?(path, day_ago) do
      File.rm(path)
    end

    :ok
  end

  defp list(dir) do
    case File.ls(dir) do
      {:ok, names} -> names
      {:error, _} -> []
    end
  end

  defp old?(path, before) do
    match?({:ok, %{type: :regular, mtime: at}} when at < before, File.stat(path, time: :posix))
  end

  @doc "Posts whose time hasn't come, soonest first."
  def upcoming(project_id) do
    now = DateTime.utc_now()

    from(p in Post,
      where: p.project_id == ^project_id and p.publish_at > ^now,
      order_by: [asc: p.publish_at, asc: p.slug],
      preload: :deliveries
    )
    |> Repo.all()
  end

  @doc "Posts whose time has come, newest first."
  def past(project_id, limit) do
    now = DateTime.utc_now()

    from(p in Post,
      where: p.project_id == ^project_id and p.publish_at <= ^now,
      order_by: [desc: p.publish_at, desc: p.slug],
      limit: ^limit,
      preload: :deliveries
    )
    |> Repo.all()
  end

  @doc "How many posts each site has had in the last `days` days, and their views."
  def totals(project_id, days) do
    now = DateTime.utc_now()
    since = DateTime.add(now, -days, :day)

    from(d in Delivery,
      join: p in assoc(d, :post),
      where: p.project_id == ^project_id and d.state == "sent",
      where: d.goes_out_at > ^since and d.goes_out_at <= ^now,
      group_by: d.site,
      order_by: [desc: coalesce(sum(d.views), 0), asc: d.site],
      # Nil when the site never gave us a number, which isn't the same as zero.
      select: %{site: d.site, posts: count(d.id), views: sum(d.views)}
    )
    |> Repo.all()
  end

  @doc "When the uploader last reported in, or nil."
  def synced_at(project_id) do
    Repo.one(from p in Post, where: p.project_id == ^project_id, select: max(p.synced_at))
  end
end
