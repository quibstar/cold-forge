defmodule ColdForge.Workers.PostToInstagramTest do
  # Not async: the logins are one setting for the whole app.
  use ColdForge.DataCase, async: false
  use Oban.Testing, repo: ColdForge.Repo

  import ColdForge.OutreachFixtures

  alias ColdForge.{Social, Uploads}
  alias ColdForge.Social.{Delivery, Instagram}
  alias ColdForge.Workers.{PostToInstagram, QueueSocialPosts}

  @media "social/media/#{String.duplicate("a", 64)}.mp4"

  setup do
    project = project_fixture(name: "Instagram worker test")

    Application.put_env(:cold_forge, :instagram_logins, %{
      project.slug => %{ig_user_id: "ig1", token: "secret"}
    })

    on_exit(fn -> Application.delete_env(:cold_forge, :instagram_logins) end)
    %{project: project}
  end

  defp sync(project, hours, changes \\ %{}) do
    at = DateTime.utc_now() |> DateTime.add(hours, :hour) |> DateTime.to_iso8601()

    delivery =
      Map.merge(
        %{
          "site" => "instagram",
          "state" => "waiting",
          "goes_out_at" => at,
          "text" => "Know the fee",
          "media_path" => @media
        },
        changes
      )

    {:ok, 1} =
      Social.sync(project.slug, [
        %{
          "slug" => "fee",
          "kind" => "video",
          "title" => "Fee",
          "publish_at" => at,
          "deliveries" => [delivery]
        }
      ])

    Repo.one!(Delivery)
  end

  # Answers each of Meta's calls from `answers` and reports it to the test.
  defp meta(answers) do
    test = self()

    Req.Test.stub(Instagram, fn conn ->
      conn = conn |> Plug.Conn.fetch_query_params() |> Plug.Parsers.call(parser())
      call = {conn.method, List.last(conn.path_info)}
      send(test, {:meta, call, conn.params})

      case Map.fetch!(answers, call) do
        {status, body} -> conn |> Plug.Conn.put_status(status) |> Req.Test.json(body)
        :dropped -> Req.Test.transport_error(conn, :closed)
      end
    end)
  end

  defp parser, do: Plug.Parsers.init(parsers: [:urlencoded], pass: ["*/*"])

  defp run(delivery, options \\ []), do: perform_job(PostToInstagram, %{id: delivery.id}, options)

  test "uploads, waits for Instagram, publishes once and tells the Mac", %{project: p} do
    d = sync(p, -1)

    meta(%{{"POST", "media"} => {200, %{id: "c1"}}})
    assert {:snooze, _} = run(d)
    assert_received {:meta, {"POST", "media"}, sent}
    assert sent["media_type"] == "REELS"
    assert sent["caption"] == "Know the fee"
    assert sent["video_url"] =~ "/uploads/#{@media}"

    meta(%{{"GET", "c1"} => {200, %{status_code: "IN_PROGRESS"}}})
    assert {:snooze, _} = run(d)

    meta(%{
      {"GET", "c1"} => {200, %{status_code: "FINISHED"}},
      {"POST", "media_publish"} => {200, %{id: "m1"}},
      {"GET", "m1"} => {200, %{permalink: "https://www.instagram.com/reel/x/"}}
    })

    assert :ok = run(d)
    assert %{state: "sent", url: "https://www.instagram.com/reel/x/"} = Repo.reload(d)

    assert [%{slug: "fee", site: "instagram", id: "m1", url: "https://www.instagram.com/reel/x/"}] =
             Social.posted(p.slug)

    # Meta isn't called again, even if the job comes round twice or the Mac
    # hasn't heard yet and still says it's waiting.
    meta(%{})
    assert :ok = run(d)
    assert %{state: "sent", remote_id: "m1"} = sync(p, -1)
    assert Social.due() == []
  end

  test "no clear answer to publishing is never tried again by itself", %{project: p} do
    d = p |> sync(-1) |> Social.update_delivery!(%{container_id: "c1"})

    meta(%{
      {"GET", "c1"} => {200, %{status_code: "FINISHED"}},
      {"POST", "media_publish"} => :dropped
    })

    assert {:cancel, _} = run(d)
    assert %{state: "failed", error: "It may have gone out." <> _} = Repo.reload(d)
    assert %{state: "failed"} = sync(p, -1)
    assert Social.due() == []
  end

  test "stopped halfway through publishing, it's left for Kris", %{project: p} do
    d = p |> sync(-1) |> Social.update_delivery!(%{container_id: "c1", state: "posting"})

    meta(%{})
    assert [_] = Social.due()
    assert {:cancel, _} = run(d)
    assert %{state: "failed"} = Repo.reload(d)
  end

  test "a failed upload starts over, and after the last try shows Meta's reason", %{project: p} do
    d = p |> sync(-1) |> Social.update_delivery!(%{container_id: "c1"})
    meta(%{{"GET", "c1"} => {200, %{status_code: "ERROR", status: "Bad video"}}})

    assert {:error, "Bad video"} = run(d)
    assert %{state: "waiting", container_id: nil} = Repo.reload(d)

    meta(%{{"POST", "media"} => {400, %{error: %{message: "Token expired"}}}})
    assert {:cancel, _} = run(d, attempt: 5, max_attempts: 5)
    assert %{state: "failed", error: "Token expired"} = Repo.reload(d)

    other = project_fixture(name: "Instagram worker test, other")
    assert :error = Social.try_again(other.id, d.id)
    assert :ok = Social.try_again(p.id, d.id)
    assert [%{state: "waiting"}] = Social.due()
  end

  test "queues only what's due and handed over, once", %{project: p} do
    d = sync(p, 1)
    perform_job(QueueSocialPosts, %{})
    refute_enqueued(worker: PostToInstagram)

    sync(p, -1, %{"media_path" => nil})
    perform_job(QueueSocialPosts, %{})
    refute_enqueued(worker: PostToInstagram)

    sync(p, -1)
    perform_job(QueueSocialPosts, %{})
    perform_job(QueueSocialPosts, %{})
    assert [%{args: %{"id" => id}}] = all_enqueued(worker: PostToInstagram)
    assert id == d.id
  end

  test "without a login nothing is posted", %{project: p} do
    d = sync(p, -1)
    Application.put_env(:cold_forge, :instagram_logins, %{})

    meta(%{})
    assert :ok = run(d)
    assert %{state: "waiting"} = Repo.reload(d)
  end

  test "clears out old files no post needs", %{project: p} do
    dir = Uploads.dir!("social/media")
    needed = Path.join(Uploads.dir(), @media)
    old = Path.join(dir, String.duplicate("b", 64) <> ".mp4")
    new = Path.join(dir, String.duplicate("c", 64) <> ".mp4")
    on_exit(fn -> Enum.each([needed, old, new], &File.rm/1) end)

    for path <- [needed, old, new], do: File.write!(path, "x")
    for path <- [needed, old], do: File.touch!(path, System.os_time(:second) - 100_000)
    sync(p, 1)

    Social.clear_media()
    assert File.exists?(needed)
    refute File.exists?(old)
    assert File.exists?(new)
  end

  test "reads the logins" do
    value =
      %{"furizzma" => %{"ig_user_id" => "1", "token" => "t"}}
      |> Jason.encode!()
      |> Base.encode64()

    assert Instagram.parse_logins(value) == %{"furizzma" => %{ig_user_id: "1", token: "t"}}
    assert Instagram.parse_logins(nil) == %{}
  end
end
