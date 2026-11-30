defmodule ColdForge.OpenersTest do
  # Not async: the API key, the stand-in site and the about pages are
  # application config.
  use ColdForge.DataCase, async: false
  use Oban.Testing, repo: ColdForge.Repo

  import ColdForge.OutreachFixtures

  alias ColdForge.{Openers, Outreach, Repo}
  alias ColdForge.Openers.Claude
  alias ColdForge.Outreach.Prospect
  alias ColdForge.Sending.Renderer
  alias ColdForge.Sourcing.{Extractor, Fetcher, Politeness}
  alias ColdForge.Workers.WriteOpener

  @site """
  <html><head><style>.x{}</style><script>var a = 1;</script></head><body>
  <h1>Summit Roofing</h1>
  <p>Family owned and doing metal roofs around Grand Rapids since 2009.</p>
  <p>Free estimates. Call today.</p>
  </body></html>
  """

  setup do
    Application.put_env(:cold_forge, :anthropic_api_key, "test-key")
    Application.put_env(:cold_forge, :fetcher_req_options, plug: {Req.Test, Fetcher})
    Application.put_env(:cold_forge, :opener_about_paths, [])
    Politeness.reset()

    on_exit(fn ->
      Application.delete_env(:cold_forge, :anthropic_api_key)
      Application.delete_env(:cold_forge, :fetcher_req_options)
      Application.delete_env(:cold_forge, :opener_about_paths)
    end)

    project = project_fixture(%{name: "ExteriorPro"})
    %{project: project}
  end

  # A prospect whose id lands in the half asked for.
  defp prospect_in(project, arm, attrs \\ %{}) do
    Stream.repeatedly(fn ->
      prospect_fixture(
        project,
        Map.merge(
          %{
            company: "Summit Roofing",
            industry: "roofing",
            website: "https://summit#{System.unique_integer([:positive])}.test"
          },
          attrs
        )
      )
    end)
    |> Enum.find(&(Openers.arm(&1) == arm))
  end

  defp stub_site(html \\ @site) do
    Req.Test.stub(Fetcher, fn conn ->
      case conn.request_path do
        "/robots.txt" ->
          Plug.Conn.send_resp(conn, 404, "")

        # A bare host reaches the test plug with no path at all.
        path when path in [nil, "", "/"] ->
          conn |> Plug.Conn.put_resp_content_type("text/html") |> Plug.Conn.send_resp(200, html)

        _ ->
          Plug.Conn.send_resp(conn, 404, "")
      end
    end)
  end

  defp stub_claude(answer) do
    test = self()

    Req.Test.stub(Claude, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(test, {:claude, conn, Jason.decode!(body)})

      Req.Test.json(conn, %{
        "model" => "claude-opus-5-5",
        "stop_reason" => "end_turn",
        "content" => [%{"type" => "text", "text" => Jason.encode!(answer)}],
        "usage" => %{"input_tokens" => 900, "output_tokens" => 60}
      })
    end)
  end

  describe "halves" do
    test "the same person is always in the same half, and it splits about evenly" do
      ids = for _ <- 1..400, do: Ecto.UUID.generate()
      assert Enum.map(ids, &Openers.arm/1) == Enum.map(ids, &Openers.arm/1)

      personal = Enum.count(ids, &(Openers.arm(&1) == "personal"))
      assert personal in 160..240
    end
  end

  describe "checking a line" do
    @text "Family owned and doing metal roofs around Grand Rapids since 2009. Free estimates."

    test "a plain line resting on words from the site passes" do
      assert :ok =
               Openers.check(
                 %{
                   line: "Saw you've been doing metal roofs around Grand Rapids since 2009.",
                   quote: "doing metal roofs around Grand Rapids since 2009"
                 },
                 @text
               )
    end

    test "a quote that isn't on the site fails" do
      assert {:rejected, "quote not on the site"} =
               Openers.check(
                 %{line: "Saw you do slate roofs in Holland.", quote: "slate roofs in Holland"},
                 @text
               )
    end

    test "a number the quote doesn't have fails" do
      assert {:rejected, "number not in the quote"} =
               Openers.check(
                 %{
                   line: "Saw you've been doing metal roofs since 2012.",
                   quote: "doing metal roofs around Grand Rapids"
                 },
                 @text
               )
    end

    test "praise, questions and long lines fail" do
      quote = "doing metal roofs around Grand Rapids"

      assert {:rejected, "praise"} =
               Openers.check(
                 %{line: "Love your metal roofs around Grand Rapids.", quote: quote},
                 @text
               )

      assert {:rejected, _} =
               Openers.check(
                 %{line: "Still doing metal roofs in Grand Rapids?", quote: quote},
                 @text
               )

      long = String.duplicate("metal roofs ", 20)
      assert {:rejected, "too long"} = Openers.check(%{line: long, quote: quote}, @text)
    end

    test "case, curly quotes and spacing don't decide it" do
      assert :ok =
               Openers.check(
                 %{line: "Saw you're family owned.", quote: "FAMILY   owned and doing"},
                 "Family owned and doing roofs"
               )
    end
  end

  describe "writing one" do
    test "the personal half gets a line from their site", %{project: project} do
      prospect = prospect_in(project, "personal")
      stub_site()

      stub_claude(%{
        "found" => true,
        "line" => "Saw you've been doing metal roofs around Grand Rapids since 2009.",
        "quote" => "doing metal roofs around Grand Rapids since 2009"
      })

      assert {:ok, "written"} = Openers.write(prospect, project)

      assert_received {:claude, conn, body}
      assert Plug.Conn.get_req_header(conn, "x-api-key") == ["test-key"]
      assert Plug.Conn.get_req_header(conn, "anthropic-version") == ["2026-10-21"]
      assert body["model"] == "claude-opus-5-5"
      assert body["fallbacks"] == "default"
      assert body["output_config"]["format"]["type"] == "json_schema"
      [message] = body["messages"]
      assert message["content"] =~ "<website>"
      assert message["content"] =~ "since 2009"
      # Scripts and styles aren't text.
      refute message["content"] =~ "var a"

      fields = Repo.get!(Prospect, prospect.id).custom_fields
      assert fields["opener_arm"] == "personal"
      assert fields["opener"] =~ "metal roofs around Grand Rapids"
      assert fields["opener_quote"] == "doing metal roofs around Grand Rapids since 2009"
    end

    test "the plain half is recorded without a visit or a call", %{project: project} do
      prospect = prospect_in(project, "control")

      assert {:ok, "control"} = Openers.write(prospect, project)
      refute_received {:claude, _, _}

      fields = Repo.get!(Prospect, prospect.id).custom_fields
      assert fields["opener_arm"] == "control"
      refute fields["opener"]
    end

    test "a line that fails the checks is thrown away", %{project: project} do
      prospect = prospect_in(project, "personal")
      stub_site()

      stub_claude(%{
        "found" => true,
        "line" => "Saw you've been roofing Grand Rapids since 1987.",
        "quote" => "roofing Grand Rapids since 1987"
      })

      assert {:ok, "rejected"} = Openers.write(prospect, project)
      refute Repo.get!(Prospect, prospect.id).custom_fields["opener"]
    end

    test "nothing specific on the site means no line", %{project: project} do
      prospect = prospect_in(project, "personal")
      stub_site()
      stub_claude(%{"found" => false, "line" => "", "quote" => ""})

      assert {:ok, "nothing_specific"} = Openers.write(prospect, project)
    end

    test "a site that won't load doesn't cost a call", %{project: project} do
      prospect = prospect_in(project, "personal")
      Req.Test.stub(Fetcher, &Plug.Conn.send_resp(&1, 404, ""))
      stub_claude(%{"found" => false, "line" => "", "quote" => ""})

      assert {:ok, "site_unreadable"} = Openers.write(prospect, project)
      refute_received {:claude, _, _}
    end

    test "no key cancels the job rather than recording anything", %{project: project} do
      Application.delete_env(:cold_forge, :anthropic_api_key)
      prospect = prospect_in(project, "personal")
      stub_site()
      campaign = campaign_fixture(project)

      assert {:cancel, :no_api_key} =
               perform_job(WriteOpener, %{prospect_id: prospect.id, campaign_id: campaign.id})

      refute Repo.get!(Prospect, prospect.id).custom_fields["opener_arm"]
    end
  end

  describe "a page that isn't valid UTF-8" do
    test "is read, and so is the address on it" do
      stub_site(@site <> "<p>Caf" <> <<0xE9>> <> " info@summit.test</p>")
      host = fn -> "https://latin#{System.unique_integer([:positive])}.test" end

      assert {:ok, text} = Openers.site_text(host.())
      assert text =~ "metal roofs around Grand Rapids"

      assert {:ok, %{body: body}} = Fetcher.fetch(host.())
      assert String.valid?(body)
      assert %{email: "info@summit.test"} = body |> Extractor.extract("x") |> Extractor.best()
    end
  end

  describe "the about page" do
    test "is read after the homepage when it's there", %{project: project} do
      Application.put_env(:cold_forge, :opener_about_paths, ["/about"])
      prospect = prospect_in(project, "personal")

      Req.Test.stub(Fetcher, fn conn ->
        case conn.request_path do
          "/robots.txt" ->
            Plug.Conn.send_resp(conn, 404, "")

          path when path in [nil, "", "/"] ->
            conn
            |> Plug.Conn.put_resp_content_type("text/html")
            |> Plug.Conn.send_resp(200, @site)

          "/about" ->
            conn
            |> Plug.Conn.put_resp_content_type("text/html")
            |> Plug.Conn.send_resp(
              200,
              "<p>Owned by Dana and Lee Visser, both GAF certified.</p>"
            )
        end
      end)

      stub_claude(%{"found" => false, "line" => "", "quote" => ""})
      assert {:ok, "nothing_specific"} = Openers.write(prospect, project)

      assert_received {:claude, _conn, body}
      assert hd(body["messages"])["content"] =~ "Dana and Lee Visser"
    end
  end

  describe "queueing" do
    test "queues people not yet emailed, once", %{project: project} do
      campaign = campaign_fixture(project)
      step_fixture(campaign)
      fresh = prospect_fixture(project)
      emailed = prospect_fixture(project)
      {:ok, _} = Outreach.enroll_prospect(campaign, fresh)
      {:ok, e} = Outreach.enroll_prospect(campaign, emailed)
      e |> Ecto.Changeset.change(current_position: 1) |> Repo.update!()

      assert Openers.queue(campaign) == 1
      assert_enqueued(worker: WriteOpener, args: %{prospect_id: fresh.id})
      refute_enqueued(worker: WriteOpener, args: %{prospect_id: emailed.id})

      # Already in a half: not queued again.
      Openers.write(prospect_in(project, "control"), project)

      fresh
      |> Ecto.Changeset.change(custom_fields: %{"opener_arm" => "control"})
      |> Repo.update!()

      assert Openers.queue(campaign) == 0
    end
  end

  describe "the first email" do
    @body "Hi {{first_name|there}},\n\n{{opener}}\n\nHow does {{company}} track jobs?"

    test "shows the line above the first paragraph", %{project: project} do
      prospect =
        prospect_fixture(project, %{custom_fields: %{"opener" => "Saw you do metal roofs."}})

      text = Renderer.preview(@body, prospect, project)
      assert text == "Hi Sam,\n\nSaw you do metal roofs.\n\nHow does Rivera Roofing track jobs?"
    end

    test "without a line, reads as if the tag was never there", %{project: project} do
      prospect = prospect_fixture(project)

      text = Renderer.preview(@body, prospect, project)
      assert text == "Hi Sam,\n\nHow does Rivera Roofing track jobs?"
    end

    test "a tag inside a sentence is left to the normal rules", %{project: project} do
      prospect = prospect_fixture(project)
      assert Renderer.preview("Hello {{opener}} there", prospect, project) == "Hello  there"
    end
  end

  describe "results" do
    test "counts first emails and real replies in each half", %{project: project} do
      campaign = campaign_fixture(project)
      step = step_fixture(campaign)

      send_first = fn custom, reply? ->
        prospect = prospect_fixture(project, %{custom_fields: custom})
        {:ok, enrollment} = Outreach.enroll_prospect(campaign, prospect)

        Repo.insert!(%ColdForge.Outreach.Message{
          project_id: project.id,
          prospect_id: prospect.id,
          enrollment_id: enrollment.id,
          campaign_step_id: step.id,
          subject: "x",
          open_token: Ecto.UUID.generate(),
          body: "Hi,\n\n#{custom["opener"]}\n\nHow do you track jobs?",
          status: "sent",
          sent_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

        if reply? do
          Repo.insert!(%ColdForge.Inbox.Reply{
            prospect_id: prospect.id,
            from_email: prospect.email,
            subject: "Re: x",
            body: "show me",
            matched_by: "token",
            received_at: DateTime.utc_now() |> DateTime.truncate(:second)
          })
        end
      end

      send_first.(%{"opener_arm" => "personal", "opener" => "Saw you do metal roofs."}, true)
      send_first.(%{"opener_arm" => "personal", "opener_status" => "nothing_specific"}, false)
      send_first.(%{"opener_arm" => "control"}, false)
      send_first.(%{"opener_arm" => "control"}, false)
      # Emailed before the test: not counted.
      send_first.(%{}, true)

      results = Openers.results(campaign.id)
      assert results["personal"] == %{sent: 2, replied: 1, rate: 50.0, with_line: 1}
      assert results["control"] == %{sent: 2, replied: 0, rate: 0.0, with_line: 0}
    end
  end
end
