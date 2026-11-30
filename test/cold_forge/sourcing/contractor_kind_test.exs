defmodule ColdForge.Sourcing.ContractorKindTest do
  use ColdForge.DataCase, async: true

  import ColdForge.OutreachFixtures

  alias ColdForge.{Repo, Sourcing}
  alias ColdForge.Sourcing.{ContractorKind, KindCheck, Org}
  alias ColdForge.Sourcing.Discovery.Places

  @garage "<h1>Garage door repair</h1>" <>
            String.duplicate("<p>Garage door springs and openers.</p>", 15)

  @remodeler "<h1>Kitchens and baths</h1><p>Kitchen remodels, bathroom tile, flooring.</p>"

  describe "by name and type" do
    test "drops what the name plainly says is something else" do
      for name <- [
            "Garage Door Frisco",
            "Overhead Door Company of Lubbock",
            "White's Auto Glass & Trim",
            "West Texas Windshields",
            "Tint Works",
            "Austin Window Fashions",
            "Tri County Blinds",
            "KTX Window Cleaning, LLC",
            "Mr Lock Locksmith"
          ] do
        assert ContractorKind.wrong_kind?(name, nil), name
      end
    end

    test "keeps the trades, and gutter cleaners" do
      for name <- [
            "Summit Roofing LLC",
            "Rodenhouse Door & Window Co",
            "Grinnell Door Company",
            "Midwest Gutter Cleaning",
            "Bravo Construction",
            "Blinds & Siding of Waco",
            "Garage Door & Entry Doors of Tyler"
          ] do
        refute ContractorKind.wrong_kind?(name, nil), name
      end
    end

    test "a type that is never a contractor is dropped, unless the name has a trade" do
      assert ContractorKind.wrong_kind?("Turquoise Door Boutique", "clothing_store")
      assert ContractorKind.wrong_kind?("Hodge Glass", "car_repair")
      refute ContractorKind.wrong_kind?("Smith Plumbing & Roofing", "plumber")
      refute ContractorKind.wrong_kind?("Window World of Waco", "home_improvement_store")
      refute ContractorKind.wrong_kind?("Smith & Sons", "general_contractor")
    end
  end

  describe "by website" do
    test "holds a garage door site, with the reason" do
      assert {:hold, note} = ContractorKind.judge([@garage])
      assert note =~ "Website reads like garage doors"
    end

    test "a stray mention doesn't outweigh the rest of the site" do
      assert {:hold, _} = ContractorKind.judge([@garage <> "<p>Door replacement.</p>"])
    end

    test "a real second line of work does" do
      both = @garage <> String.duplicate("<p>Entry doors and patio doors.</p>", 3)
      assert ContractorKind.judge([both]) == :ok
    end

    test "general work is held only with no sign of a trade" do
      assert {:hold, note} = ContractorKind.judge([@remodeler])
      assert note =~ "interior work"
      assert ContractorKind.judge([@remodeler <> "<p>Exterior remodels too.</p>"]) == :ok
      assert ContractorKind.judge([@remodeler <> "<p>We install siding.</p>"]) == :ok
    end

    test "reads what a visitor sees, not scripts or link hints" do
      hidden =
        "<script>window.roof = 'siding';</script><style>.door{}</style><a>Opens in a new window</a>"

      assert {:hold, _} = ContractorKind.judge([hidden <> @remodeler])
    end

    test "window cleaning isn't windows" do
      page = String.duplicate("<p>Window cleaning and pressure washing.</p>", 3)
      assert {:hold, note} = ContractorKind.judge([page])
      assert note =~ "cleaning"
    end

    test "waterproofing isn't roofing" do
      page = String.duplicate("<p>Basement waterproofing and foundation repair.</p>", 3)
      assert {:hold, _} = ContractorKind.judge([page])
    end

    test "too little to go on is not held" do
      assert ContractorKind.judge([]) == :ok
      assert ContractorKind.judge(["<p>Welcome! Call for a quote.</p>"]) == :ok
      assert ContractorKind.judge(["<p>Kitchen specials.</p>"]) == :ok
    end
  end

  describe "which searches" do
    test "the contractor ones, and not the supply house search for flyers" do
      for segment <- ["roofing", "doors", "exterior contractors"] do
        assert {:hold, _} = KindCheck.check(segment, [@garage]), segment
      end

      for segment <- [
            "roofing supply",
            "building supply | lumber yard",
            "window and door distributor",
            "shelter",
            nil
          ] do
        assert KindCheck.check(segment, [@garage]) == :ok
        refute ContractorKind.contractor_search?(segment)
        refute Places.wrong_kind?(segment, "Garage Door Frisco", nil)
      end
    end
  end

  describe "a search" do
    defp found(places, segment, opts) do
      {:ok, rows, _} = Places.parse(%{"places" => places}, segment, opts)
      Enum.map(rows, & &1.name)
    end

    defp place(name, address),
      do: %{"id" => name, "displayName" => %{"text" => name}, "formattedAddress" => address}

    test "leaves out other kinds of business" do
      places = [
        place("Garage Door Frisco", "1 Main St, Frisco, TX 75034, USA"),
        place("Frisco Entry Doors", "2 Main St, Frisco, TX 75034, USA")
      ]

      assert found(places, "doors", locality: "Frisco, TX") == ["Frisco Entry Doors"]
    end

    test "leaves out other countries, whatever is searched" do
      places = [
        place("Sarnia Roofing", "1 Front St N, Sarnia, ON N7T 5S1, Canada"),
        place("Port Huron Roofing", "1 Huron Ave, Port Huron, MI 48060, USA"),
        %{"id" => "x", "displayName" => %{"text" => "No Address Roofing"}}
      ]

      kept = ["Port Huron Roofing", "No Address Roofing"]
      assert found(places, "roofing", locality: "Port Huron, MI") == kept
      assert found(places, "roofing supply", []) == kept
    end

    test "asks for entry doors, with no more searches than before" do
      assert Places.queries_for("doors") == ["entry door installation contractor"]
      assert Places.canonical("Doors") == "doors"
      assert Places.canonical("windows & doors") == "windows"
      assert length(Places.queries_for("windows")) == 2
    end
  end

  describe "a held place with only a phone number" do
    setup do
      project = project_fixture()

      {:ok, source} =
        Sourcing.create_source(%{
          name: "Texas #{System.unique_integer([:positive])}",
          project_id: project.id,
          provider: "places",
          segments: ["doors"],
          localities: ["Frisco, TX"]
        })

      org = fn name, attrs ->
        %Org{}
        |> Org.discovery_changeset(
          Map.merge(
            %{
              name: name,
              segment: "doors",
              provider: "places",
              source_ref: "ref-#{System.unique_integer([:positive])}",
              website: "https://example.test",
              phone: "(972) 555-0101"
            },
            attrs
          )
        )
        |> Ecto.Changeset.put_change(:source_id, source.id)
        |> Repo.insert!()
      end

      {:ok, held} = Sourcing.record_nothing_found(org.("Pro Door Tech", %{}), pages: [@garage])

      {:ok, good} =
        Sourcing.record_nothing_found(org.("Frisco Doors", %{phone: "(972) 555-0102"}),
          pages: ["<p>Entry doors</p>"]
        )

      %{source: source, held: held, good: good, org: org}
    end

    test "waits in Check first and stays off the call list", ctx do
      assert Sourcing.view_of(ctx.held) == "review"
      assert Sourcing.view_of(ctx.good) == "phone"

      counts = Sourcing.counts_by_view(ctx.source)
      assert counts["review"] == 1
      assert counts["phone"] == 1

      assert {:ok, _totals} = Sourcing.promote_all(ctx.source, :calls)
      assert Repo.get!(Org, ctx.good.id).status == "promoted"
      assert Repo.get!(Org, ctx.held.id).status == "rejected"
    end

    test "Looks right moves it to Phone only", ctx do
      assert {:ok, org} = Sourcing.clear_review(ctx.held)
      assert Sourcing.view_of(org) == "phone"
      assert Sourcing.counts_by_view(ctx.source)["phone"] == 2
    end

    test "with no number either, it needs a number like any other", ctx do
      {:ok, org} =
        Sourcing.record_nothing_found(ctx.org.("No Phone Doors", %{phone: nil}), pages: [@garage])

      assert Sourcing.view_of(org) == "no_number"
      counts = Sourcing.counts_by_view(ctx.source)
      assert counts["no_number"] == 1
      assert counts["review"] == 1
    end
  end
end
