defmodule ColdForgeWeb.SocialLiveTest do
  use ColdForgeWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import ColdForge.AccountsFixtures
  import ColdForge.OutreachFixtures

  alias ColdForge.Social

  setup %{conn: conn} do
    %{conn: log_in_user(conn, user_fixture()), project: project_fixture(name: "Furizzma")}
  end

  defp a_post(slug, hours, delivery) do
    at = DateTime.utc_now() |> DateTime.add(hours, :hour) |> DateTime.to_iso8601()

    %{
      "slug" => slug,
      "kind" => "video",
      "title" => slug,
      "publish_at" => at,
      "deliveries" => [Map.merge(%{"site" => "youtube", "goes_out_at" => at}, delivery)]
    }
  end

  test "a project with no posts says so", %{conn: conn, project: p} do
    {:ok, view, _} = live(conn, ~p"/admin/p/#{p.id}/social")

    assert has_element?(view, "#social-empty", "No posts yet")
    assert has_element?(view, "#place-tabs a[aria-current=page]", "Campaigns")
    assert has_element?(view, "#place-pages a[aria-current=page]", "Social")
  end

  test "shows what's coming up, what went out and its views", %{conn: conn, project: p} do
    {:ok, 4} =
      Social.sync(p.slug, [
        a_post("next", 24, %{"state" => "waiting"}),
        a_post("out", -24, %{"state" => "sent", "url" => "https://youtu.be/x", "views" => 142}),
        a_post("late", -3, %{"state" => "waiting", "site" => "instagram"}),
        a_post("broken", -48, %{"state" => "failed", "site" => "facebook"})
      ])

    {:ok, view, _} = live(conn, ~p"/admin/p/#{p.id}/social")

    assert has_element?(view, "#social-upcoming", "next")
    refute has_element?(view, "#social-past", "next")
    assert has_element?(view, ~s|#social-past a[href="https://youtu.be/x"]|, "YouTube")
    assert has_element?(view, "#social-past", "142 views")
    assert has_element?(view, "#social-past", "Instagram is late")
    assert has_element?(view, "#social-past", "Facebook failed")
    assert has_element?(view, "#total-youtube", "142")
  end

  test "older posts are behind Show more", %{conn: conn, project: p} do
    posts = for n <- 1..25, do: a_post("post-#{n}", -n, %{"state" => "sent"})
    {:ok, 25} = Social.sync(p.slug, posts)

    {:ok, view, _} = live(conn, ~p"/admin/p/#{p.id}/social")
    refute has_element?(view, "#social-past", "post-25")

    view |> element("#more-posts") |> render_click()
    assert has_element?(view, "#social-past", "post-25")
    refute has_element?(view, "#more-posts")
  end

  test "a post Cold Forge couldn't put out says why and can be sent again", ctx do
    media = "social/media/#{String.duplicate("a", 64)}.mp4"

    {:ok, 1} =
      Social.sync(ctx.project.slug, [
        a_post("broken", -1, %{
          "state" => "waiting",
          "site" => "instagram",
          "media_path" => media
        })
      ])

    [%{deliveries: [delivery]}] = Social.past(ctx.project.id, 1)
    Social.update_delivery!(delivery, %{state: "failed", error: "Token expired"})

    {:ok, view, _} = live(ctx.conn, ~p"/admin/p/#{ctx.project.id}/social")
    assert has_element?(view, "#failed-#{delivery.id}", "Token expired")

    view |> element("#failed-#{delivery.id} button", "Try again") |> render_click()

    refute has_element?(view, "#failed-#{delivery.id}")
    assert [%{state: "waiting", error: nil}] = Social.due()
  end
end
