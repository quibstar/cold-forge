defmodule ColdForge.Social do
  @moduledoc """
  What each project has on social media: what went out, what's coming up, and
  how many people saw it.

  The uploader on Kris's Mac still does the posting. After each run it hands
  over everything it knows with `sync/2`. Nothing here can publish yet.
  """
  import Ecto.Query

  alias ColdForge.Outreach.Project
  alias ColdForge.Repo
  alias ColdForge.Social.{Delivery, Post}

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

        for {_slug, post} <- pulled, Enum.all?(post.deliveries, &(&1.state != "sent")) do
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

      case delivery |> Delivery.changeset(attrs) |> Repo.insert_or_update() do
        {:ok, _} -> {:cont, :ok}
        {:error, changeset} -> {:halt, {:error, changeset}}
      end
    end)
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
