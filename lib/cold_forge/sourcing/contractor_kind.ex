defmodule ColdForge.Sourcing.ContractorKind do
  @moduledoc """
  Whether a contractor search result does roofing, siding, gutters, windows or
  house doors.

  Google answers "window installation" with tint shops, blind stores and auto
  glass, and "doors" with garage door companies and a boutique that has Door in
  its name. A November 2026 check of ExteriorPro's Texas, Florida and call
  lists found 845 of these in about 9,200 listings.

  Two checks, each as sure as what it has to go on:

    * `wrong_kind?/2`, by Google's name and type, drops a result outright. Only
      what is plain from those two is dropped, and a trade in the name wins:
      "Smith Painting & Siding" stays whatever Google files it under.
    * `judge/1`, by the pages the crawl read, only holds a place for a person
      to look at. Two pages don't list everything a business does.

  Both apply to the exact contractor searches and nothing else. The supply
  house search for flyers wants the lumber yards these would drop.
  """

  @segments [
    "roofing",
    "siding",
    "windows",
    "doors",
    "gutters",
    "exterior contractors",
    "roofing siding windows doors gutters exterior contractors"
  ]

  @doc "True for the searches these checks apply to."
  def contractor_search?(segment), do: to_string(segment) in @segments

  ## By name and type

  # Names that say what the business does, when it isn't one of the trades.
  @other_name ~r/garage ?doors?|overhead (garage )?doors?|auto ?glass|windshield|\btint(s|ing|ed)?\b|window (film|treatment|covering|fashion|clean|wash)\w*|\bblinds\b|drapery|draperies|pressure wash|power wash|(house|carpet) (clean|wash)\w*|locksmith/i

  # A trade named anywhere else in the name. "Door" isn't here: it is in as
  # many garage door companies' names as front door ones.
  @trade_name ~r/roof|siding|gutter|eavestrough|exterior|\bwindows?\b|fascia|soffit|\b(entry|entrance|front|patio|storm|impact) doors?\b/i

  # Types Google gives to businesses that are never one of these. Leaves out
  # general contractors, painters, and home improvement and hardware stores:
  # real window and siding companies are filed under all of them.
  @other_types ~w(
    auto_parts_store car_dealer car_rental car_repair car_wash
    locksmith plumber electrician moving_company laundry
    clothing_store furniture_store gift_shop grocery_store supermarket
    restaurant hotel lodging real_estate_agency insurance_agency bank
    church school storage
  )

  @doc """
  True when a result's name or Google type says it isn't one of the trades and
  nothing else in its name says it is.
  """
  def wrong_kind?(name, primary_type) do
    name = to_string(name)
    rest = Regex.replace(@other_name, name, " ")

    (name =~ @other_name or primary_type in @other_types) and not (rest =~ @trade_name)
  end

  ## By website

  # Phrases that use a trade's word for something else, taken out first:
  # window cleaning isn't windows, and "opens in a new window" isn't anything.
  @not_a_trade ~r/garage[ -]?doors?|overhead doors?|(car|cabinet|closet|shower) doors?|next[ -]door|door[ -]to[ -]door|(opens?|open) in (a )?new (window|tab)|new window|close (this )?window|(car|auto|vehicle) windows?|windows? (tint|film|clean|wash|treat|cover|fashion|blind|shade)\w*|((interior and|interior &) )?exterior paint\w*|(roof|gutter|exterior|siding|house) (clean|wash)\w*/

  # Any sign of the trades at all.
  @any_trade ~r/\b(windows?|doors?|(re)?roof(s|ing|ers?)?|siding|gutters?|guttering|eavestroughs?|exteriors?|fascia|soffits?|stucco|cladding|hardie\w*)\b/

  # The trades as work being sold. Stricter, for sites plainly about something
  # in `@specific`: a garage door site says "doors" on every line.
  @sells_trade ~r/\b(re-?)?roof(ing|ers?|s)?\b|\bsiding\b|\b(gutters?|guttering|eavestroughs?)\b|\b(replacement|new|vinyl|impact|hurricane|storm|residential|double.?hung) windows?\b|\bwindows? (replacement|install\w*)|\b(install|replace)\w* windows?\b|\bwindows? (and|&) (\w+ )?doors?|\bdoors? (and|&) (\w+ )?windows?|\b(entry|entrance|front|patio|storm|exterior|impact|hurricane|french|sliding glass|fiberglass|iron) doors?\b|\bdoors? (replacement|installation)\b/

  # What a page is about instead, as {what the note calls it, pattern, kind}.
  # `:specific` words mean one business and no other. `:general` ones turn up
  # on real contractors' sites too, so they count only with no trade at all.
  defp other_work do
    [
      {"garage doors", ~r/garage[ -]?doors?|overhead doors?|door openers?/, :specific},
      {"auto glass", ~r/auto ?glass|windshield/, :specific},
      {"window tint", ~r/\btint(ing|s|ed)?\b|window film/, :specific},
      {"blinds and shades",
       ~r/\bblinds\b|drapery|draperies|window (treatment|covering)s?|\bshades\b/, :specific},
      {"cleaning",
       ~r/(pressure|power|soft) wash|(window|house|gutter|roof|carpet) cleaning|janitorial/,
       :general},
      {"interior work", ~r/kitchen|bathroom|flooring|drywall|cabinet|countertop|carpet/,
       :general},
      {"landscaping, fences or decks",
       ~r/landscap|lawn|tree (service|removal)|\bpools?\b|\bfenc(e|es|ing)\b|\bdecks?\b|pergola/,
       :general},
      {"concrete or excavation",
       ~r/concrete|masonry|paving|foundation repair|waterproofing|excavat/, :general},
      {"heating, plumbing, electrical or locks",
       ~r/hvac|air condition|heating|plumb|electrical|electrician|insulation|locksmith/,
       :general},
      {"handyman work", ~r/handyman|handymen/, :general},
      {"painting", ~r/painting|painters?\b/, :general},
      {"home building or general contracting",
       ~r/custom homes?|home builder|general contract|construction management/, :general},
      {"supplies", ~r/lumber|building materials|wholesale|distributor|hardware store/, :general}
    ]
  end

  # How often a site has to say something before it counts as being about it.
  @min_specific 5
  @min_general 3

  # A site can be about something in `:specific` and still mention a trade: one
  # stray "door replacement" kept a site that said "garage door" 28 times. So a
  # few mentions don't outweigh many, but this many means it's a real second
  # line of work, like garage doors and entry doors.
  @sells_for_real 5
  @min_outweighing 8
  @outweighs 4

  @doc """
  `{:hold, note}` when the pages read like another line of work, `:ok`
  otherwise. Pages with too little to go on are `:ok`.
  """
  @spec judge([String.t()]) :: {:hold, String.t()} | :ok
  def judge(pages) do
    text = Enum.map_join(pages, " ", &visible_text/1)
    cleaned = Regex.replace(@not_a_trade, text, " ")

    counts =
      for {label, pattern, kind} <- other_work(),
          n = length(Regex.scan(pattern, text)),
          n > 0,
          do: {label, kind, n}

    specific = top(counts, :specific)
    general = top(counts, :general)
    sells = length(Regex.scan(@sells_trade, cleaned))

    cond do
      about_something_else?(specific, sells) ->
        hold(specific)

      cleaned =~ @any_trade ->
        :ok

      match?({_, n} when n >= @min_general, specific) ->
        hold(specific)

      match?({_, n} when n >= @min_general, general) ->
        hold(general)

      true ->
        :ok
    end
  end

  defp about_something_else?(nil, _sells), do: false
  defp about_something_else?({_label, n}, 0), do: n >= @min_specific

  defp about_something_else?({_label, n}, sells),
    do: sells < @sells_for_real and n >= @min_outweighing and n > @outweighs * sells

  defp top(counts, kind) do
    counts
    |> Enum.filter(fn {_label, k, _n} -> k == kind end)
    |> Enum.map(fn {label, _k, n} -> {label, n} end)
    |> Enum.max_by(&elem(&1, 1), fn -> nil end)
  end

  defp hold({label, _n}),
    do: {:hold, "Website reads like #{label}, not roofing, siding, gutters, windows or doors"}

  # Words a visitor reads. Raw HTML says "window" in every script, and would
  # make any site look like it sells them.
  defp visible_text(html) do
    case Floki.parse_document(html) do
      {:ok, doc} ->
        doc
        |> Floki.filter_out("style")
        |> Floki.filter_out("script")
        |> Floki.filter_out("noscript")
        |> Floki.filter_out(:comment)
        |> Floki.text(sep: " ")
        |> String.downcase()
        |> String.replace("&amp;", "&")
        |> String.replace(~r/\s+/u, " ")

      _ ->
        ""
    end
  end
end
