defmodule ColdForge.OwnersTest do
  # Not async: the API key and the stand-in site are application config.
  use ColdForge.DataCase, async: false
  use Oban.Testing, repo: ColdForge.Repo

  import ColdForge.OutreachFixtures

  alias ColdForge.{Outreach, Owners, Repo}
  alias ColdForge.Outreach.Prospect
  alias ColdForge.Sourcing.{Fetcher, Politeness}
  alias ColdForge.Workers.{FindOwner, QueueOwners}

  setup do
    Application.put_env(:cold_forge, :anthropic_api_key, "test-key")
    Application.put_env(:cold_forge, :fetcher_req_options, plug: {Req.Test, Fetcher})
    Application.put_env(:cold_forge, :owner_about_paths, [])
    Politeness.reset()

    on_exit(fn ->
      Application.delete_env(:cold_forge, :anthropic_api_key)
      Application.delete_env(:cold_forge, :fetcher_req_options)
      Application.delete_env(:cold_forge, :owner_about_paths)
    end)

    %{project: project_fixture(%{name: "ExteriorPro"})}
  end

  defp unnamed(project, attrs \\ %{}) do
    prospect_fixture(
      project,
      Map.merge(
        %{
          first_name: nil,
          last_name: nil,
          company: "Summit Roofing",
          industry: "roofing",
          website: "https://summit#{System.unique_integer([:positive])}.test"
        },
        attrs
      )
    )
  end

  defp page(body) do
    """
    <html><head><script>var owner = "Nobody Here";</script></head><body>
    <nav><a href="/services">Services</a></nav>
    #{body}
    <p>Free estimates on roofs, siding and gutters around Grand Rapids. Call today.</p>
    </body></html>
    """
  end

  defp stub_site(pages) do
    Req.Test.stub(Fetcher, fn conn ->
      path = if conn.request_path in [nil, ""], do: "/", else: conn.request_path

      case Map.fetch(pages, path) do
        {:ok, html} ->
          conn |> Plug.Conn.put_resp_content_type("text/html") |> Plug.Conn.send_resp(200, html)

        :error ->
          Plug.Conn.send_resp(conn, 404, "")
      end
    end)
  end

  defp stub_claude(answer) do
    test = self()

    Req.Test.stub(ColdForge.Openers.Claude, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(test, {:claude, Jason.decode!(body)})

      Req.Test.json(conn, %{
        "model" => "claude-haiku-5-5",
        "stop_reason" => "end_turn",
        "content" => [%{"type" => "text", "text" => Jason.encode!(answer)}],
        "usage" => %{"input_tokens" => 900, "output_tokens" => 40}
      })
    end)
  end

  defp no_claude do
    Req.Test.stub(ColdForge.Openers.Claude, fn _conn -> raise "Claude should not be asked" end)
  end

  defp field(prospect, key), do: Prospect.custom_field(Repo.reload!(prospect), key)

  describe "finding one" do
    test "a name the site labels as the owner is found without asking Claude", %{project: p} do
      stub_site(%{"/" => page("<h2>Dave Kowalski</h2><p>Owner</p>")})
      no_claude()
      prospect = unnamed(p)

      assert {:ok, "found"} = Owners.find(prospect)

      prospect = Repo.reload!(prospect)
      assert {prospect.first_name, prospect.last_name} == {"Dave", "Kowalski"}
      assert field(prospect, "owner_method") == "pattern"
      assert field(prospect, "owner_quote") == "Dave Kowalski Owner"
      assert field(prospect, "owner_source") == prospect.website
    end

    test "the about page the homepage links to is read too", %{project: p} do
      stub_site(%{
        "/" => page(~s(<a href="/about-us">About Us</a>)),
        # Recent enough that the founder still counts as the owner.
        "/about-us" => page("<p>Founded in #{Date.utc_today().year - 10} by Ray Delgado.</p>")
      })

      no_claude()
      prospect = unnamed(p)

      assert {:ok, "found"} = Owners.find(prospect)
      assert Repo.reload!(prospect).first_name == "Ray"
      assert field(prospect, "owner_source") =~ "/about-us"
    end

    test "when the patterns find nothing, Claude's answer is kept if it's on the site",
         %{project: p} do
      stub_site(%{
        "/" => page("<p>Hi, I'm Jen. My husband Carl and I started Summit in 2010.</p>")
      })

      stub_claude(%{
        found: true,
        first_name: "Jen",
        last_name: "",
        title: "Owner",
        quote: "Hi, I'm Jen. My husband Carl and I started Summit in 2010."
      })

      prospect = unnamed(p)
      assert {:ok, "found"} = Owners.find(prospect)
      assert_received {:claude, %{"model" => "claude-haiku-5-5", "system" => system}}
      assert system =~ "Summit Roofing"

      prospect = Repo.reload!(prospect)
      assert prospect.first_name == "Jen"
      assert prospect.last_name in [nil, ""]
      assert field(prospect, "owner_method") == "claude"
    end

    test "a name Claude gives that isn't on the site is thrown away", %{project: p} do
      stub_site(%{"/" => page("<p>We're a family business.</p>")})

      stub_claude(%{
        found: true,
        first_name: "Robert",
        last_name: "Summit",
        title: "Owner",
        quote: "Robert Summit, owner"
      })

      prospect = unnamed(p)
      assert {:ok, "rejected"} = Owners.find(prospect)
      assert Repo.reload!(prospect).first_name == nil
    end

    test "a founder from long ago isn't taken for today's owner", %{project: p} do
      stub_site(%{"/" => page("<p>Summit was founded in 1954 by Armando and Maria Rossi.</p>")})

      stub_claude(%{
        found: true,
        first_name: "Armando",
        last_name: "Rossi",
        title: "Founder",
        quote: "Summit was founded in 1954 by Armando and Maria Rossi."
      })

      prospect = unnamed(p)
      assert {:ok, "rejected"} = Owners.find(prospect)
      assert Repo.reload!(prospect).first_name == nil
    end

    test "a founding that says they still run it counts" do
      assert :ok =
               Owners.check(
                 %{
                   first_name: "Rick",
                   last_name: "Hansen",
                   quote: "Founded in 1988 by Rick Hansen, who still runs every job."
                 },
                 "Founded in 1988 by Rick Hansen, who still runs every job."
               )
    end

    test "nothing named: none, and nothing changes", %{project: p} do
      stub_site(%{"/" => page("<p>We're a family business.</p>")})
      stub_claude(%{found: false, first_name: "", last_name: "", title: "", quote: ""})

      prospect = unnamed(p)
      assert {:ok, "none"} = Owners.find(prospect)
      assert Repo.reload!(prospect).first_name == nil
    end

    test "a name already there is never looked up or overwritten", %{project: p} do
      no_claude()
      prospect = unnamed(p, %{first_name: "Sam"})

      assert {:ok, "had_name"} = Owners.find(prospect)
      assert Repo.reload!(prospect).first_name == "Sam"
    end

    test "a last name already there is kept", %{project: p} do
      stub_site(%{"/" => page("<p>Owner: Dave Kowalski</p>")})
      no_claude()
      prospect = unnamed(p, %{last_name: "Kowalski-Brown"})

      assert {:ok, "found"} = Owners.find(prospect)
      prospect = Repo.reload!(prospect)
      assert {prospect.first_name, prospect.last_name} == {"Dave", "Kowalski-Brown"}
    end

    test "no website", %{project: p} do
      assert {:ok, "no_website"} = Owners.find(unnamed(p, %{website: nil}))
    end
  end

  describe "queueing" do
    test "only the not-yet-emailed and unnamed in a drip with it on", %{project: p} do
      campaign = campaign_fixture(p, %{status: "active"})
      off = campaign_fixture(p, %{name: "Other", status: "active"})
      step_fixture(campaign)
      step_fixture(off)

      fresh = unnamed(p)
      named = prospect_fixture(p)
      looked = unnamed(p)
      {:ok, _} = Outreach.update_prospect(looked, %{custom_fields: %{"owner_status" => "none"}})
      emailed = unnamed(p)
      elsewhere = unnamed(p)

      for prospect <- [fresh, named, looked],
          do: {:ok, _} = Outreach.enroll_prospect(campaign, prospect)

      {:ok, sent} = Outreach.enroll_prospect(campaign, emailed)
      sent |> Ecto.Changeset.change(current_position: 1) |> Repo.update!()
      {:ok, _} = Outreach.enroll_prospect(off, elsewhere)

      assert Owners.queue_all() == 0

      {:ok, _} = Outreach.update_campaign(campaign, %{find_owners: true})
      assert :ok = perform_job(QueueOwners, %{})

      assert [%{args: %{"prospect_id" => id}}] = all_enqueued(worker: FindOwner)
      assert id == fresh.id

      # Already queued: not queued twice.
      Owners.queue_all()
      assert length(all_enqueued(worker: FindOwner)) == 1
    end

    test "a lookup that keeps failing is settled, not queued again", %{project: p} do
      stub_site(%{"/" => page("<p>We're a family business.</p>")})

      Req.Test.stub(ColdForge.Openers.Claude, fn conn ->
        Req.Test.json(conn, %{
          "model" => "claude-haiku-5-5",
          "stop_reason" => "max_tokens",
          "content" => [%{"type" => "text", "text" => "{\"found\": tr"}],
          "usage" => %{"input_tokens" => 900, "output_tokens" => 1000}
        })
      end)

      prospect = unnamed(p)

      assert {:error, :unreadable_answer} =
               perform_job(FindOwner, %{prospect_id: prospect.id}, attempt: 1)

      Politeness.reset()
      assert :ok = perform_job(FindOwner, %{prospect_id: prospect.id}, attempt: 4)
      assert field(prospect, "owner_status") == "error"
    end

    test "the worker records the result", %{project: p} do
      stub_site(%{"/" => page("<p>Owner: Dave Kowalski</p>")})
      no_claude()
      prospect = unnamed(p)

      assert :ok = perform_job(FindOwner, %{prospect_id: prospect.id})
      assert Repo.reload!(prospect).first_name == "Dave"

      # Looked up already: the worker leaves it be.
      assert :ok = perform_job(FindOwner, %{prospect_id: prospect.id})
    end
  end
end
