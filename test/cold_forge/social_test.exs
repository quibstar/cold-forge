defmodule ColdForge.SocialTest do
  use ColdForge.DataCase, async: true

  import ColdForge.OutreachFixtures

  alias ColdForge.Social

  setup do
    %{project: project_fixture(name: "Social test brand")}
  end

  defp post(slug, days, deliveries) do
    at = DateTime.utc_now() |> DateTime.add(days, :day) |> DateTime.to_iso8601()

    %{
      "slug" => slug,
      "kind" => "video",
      "title" => "Title of #{slug}",
      "publish_at" => at,
      "deliveries" =>
        for(
          {site, state, views} <- deliveries,
          do: %{"site" => site, "state" => state, "goes_out_at" => at, "views" => views}
        )
    }
  end

  test "syncing twice updates a post instead of adding it again", %{project: p} do
    assert {:ok, 1} = Social.sync(p.slug, [post("fees", -8, [{"youtube", "sent", nil}])])
    assert {:ok, 1} = Social.sync(p.slug, [post("fees", -8, [{"youtube", "sent", 142}])])

    assert [%{slug: "fees", deliveries: [%{site: "youtube", views: 142}]}] = Social.past(p.id, 10)
  end

  test "a post pulled before it went out is removed; one that's out stays", %{project: p} do
    {:ok, 2} =
      Social.sync(p.slug, [
        post("out", -2, [{"facebook", "sent", nil}]),
        post("pulled", 2, [{"facebook", "waiting", nil}])
      ])

    assert [%{slug: "pulled"}] = Social.upcoming(p.id)
    assert {:ok, 0} = Social.sync(p.slug, [])

    assert Social.upcoming(p.id) == []
    assert [%{slug: "out"}] = Social.past(p.id, 10)
  end

  test "one bad post leaves everything as it was", %{project: p} do
    posts = [post("good", -1, []), post("bad", -1, [{"myspace", "sent", nil}])]

    assert {:error, {"bad", _errors}} = Social.sync(p.slug, posts)
    assert Social.past(p.id, 10) == []
  end

  test "projects don't see each other's posts", %{project: p} do
    other = project_fixture(name: "Another brand on social")
    {:ok, 1} = Social.sync(p.slug, [post("same-name", -1, [])])
    {:ok, 0} = Social.sync(other.slug, [])

    assert [_] = Social.past(p.id, 10)
    assert Social.past(other.id, 10) == []
    assert Social.synced_at(other.id) == nil
  end

  test "totals count what went out lately, and know 'no number' from zero", %{project: p} do
    {:ok, 4} =
      Social.sync(p.slug, [
        post("a", -3, [{"youtube", "sent", 100}, {"tiktok", "sent", nil}]),
        post("b", -5, [{"youtube", "sent", 42}, {"facebook", "failed", nil}]),
        post("old", -60, [{"youtube", "sent", 999}]),
        post("next", 2, [{"youtube", "sent", nil}])
      ])

    assert Social.totals(p.id, 30) == [
             %{site: "youtube", posts: 2, views: 142},
             %{site: "tiktok", posts: 1, views: nil}
           ]
  end
end
