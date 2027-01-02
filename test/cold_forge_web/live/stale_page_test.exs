defmodule ColdForgeWeb.StalePageTest do
  @moduledoc """
  A page left open across a deploy still has the old stylesheet.

  Not async: the list of current files is endpoint config, shared by every test.
  """
  use ColdForgeWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias ColdForgeWeb.{AdminLive.Nav, Endpoint, Layouts}
  alias Phoenix.LiveView.{Lifecycle, Socket}

  @old ["http://localhost/assets/css/app-old.css?vsn=d"]
  @new ["http://localhost/assets/css/app-new.css?vsn=d"]

  setup :register_and_log_in_user

  setup do
    before = Endpoint.config(:cache_static_manifest_latest)
    latest = %{"assets/css/app.css" => "assets/css/app-new.css"}
    Phoenix.Config.put(Endpoint, :cache_static_manifest_latest, latest)
    on_exit(fn -> Phoenix.Config.put(Endpoint, :cache_static_manifest_latest, before) end)
  end

  test "following a link on a stale page loads the next one in full", %{conn: conn} do
    conn = put_connect_params(conn, %{"_track_static" => @old})

    assert {:error, {:redirect, %{to: "/admin/report?day=1"}}} =
             live(conn, ~p"/admin/report?day=1")
  end

  test "a page with the current files is left alone", %{conn: conn} do
    conn = put_connect_params(conn, %{"_track_static" => @new})

    assert {:ok, view, _html} = live(conn, ~p"/admin")
    refute has_element?(view, "#update-notice")
  end

  test "a reconnect asks for a refresh and doesn't reload" do
    assert mount(@old, 1).assigns.stale_page == :notice
    assert mount(@new, 1).assigns.stale_page == nil
  end

  test "the notice refreshes the page you're on" do
    html =
      render_component(&Layouts.admin/1,
        flash: %{},
        inner_content: "",
        stale_page: :notice,
        current_path: "/admin/report",
        current_url: "/admin/report?day=1"
      )

    assert html
           |> LazyHTML.from_fragment()
           |> LazyHTML.query("#update-notice a")
           |> LazyHTML.attribute("href") ==
             ["/admin/report?day=1"]
  end

  # The test client always says it's a first arrival, so a reconnect has to be
  # put together by hand.
  defp mount(statics, mounts) do
    socket = %Socket{
      endpoint: Endpoint,
      router: ColdForgeWeb.Router,
      transport_pid: self(),
      private: %{
        connect_params: %{"_track_static" => statics, "_mounts" => mounts},
        lifecycle: %Lifecycle{},
        live_temp: %{}
      }
    }

    {:cont, socket} = Nav.on_mount(:default, %{}, %{}, socket)
    socket
  end
end
