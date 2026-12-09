defmodule ColdForge.Owners do
  @moduledoc """
  The owner's name, read off each business's own website, so the first email
  says "Hi John" instead of "Hi there".

  Most contractor addresses on a send list are `info@` or `office@`, read by
  whoever answers the phone, and almost none have a name. A shared inbox that
  gets an email addressed to the owner by name passes it on; one that gets
  "Hi there" deletes it.

  For a campaign with `find_owners` on, everyone not yet emailed who has no
  first name gets one look:

    1. Their homepage and about page (or team / our story page), read the way
       the crawl reads them: robots.txt first, one host at a time.
    2. `ColdForge.Owners.Patterns` — free — looks for a name the site labels as
       the owner.
    3. Only if that finds nothing, `ColdForge.Owners.Claude` reads the same text.

  A name is kept only if `check/2` finds it on the site, inside the words it
  was read from. It goes into the prospect's `first_name` and `last_name`
  (and `title`), never over a name that was already there. What happened is
  kept in `custom_fields`: `owner_status`, `owner_method` (pattern or claude),
  `owner_quote` and `owner_source`.

  Both halves of the opener test get the lookup alike, so it doesn't tilt that
  test.
  """

  import Ecto.Query
  require Logger

  alias ColdForge.Owners.{Claude, Patterns}
  alias ColdForge.Outreach.{Campaign, Enrollment, Prospect}
  alias ColdForge.Repo
  alias ColdForge.Sourcing.Fetcher
  alias ColdForge.Workers.FindOwner

  # Tried when the homepage links to none of its own about pages. Tests
  # shorten the list.
  @about_paths ["/about", "/about-us"]

  # Words in a link that lead to where a small business says who runs it.
  @about_link ~r/about|team|our-?story|owner|meet|who-?we-?are|leadership|staff|family|history/i

  # How many pages past the homepage, at most. Each costs the host's gap.
  @max_extra_pages 2

  # A cap on what one Claude call reads.
  @max_chars 12_000

  ## Queueing

  @doc """
  Queues a lookup for everyone in the campaign who hasn't been emailed yet,
  has no first name and hasn't been looked up. Returns how many were queued.
  """
  def queue(%Campaign{id: campaign_id}) do
    waiting = MapSet.new(already_queued())

    jobs =
      campaign_id
      |> unlooked()
      |> Enum.reject(&MapSet.member?(waiting, &1))
      |> Enum.map(&FindOwner.new(%{prospect_id: &1}))

    jobs |> Enum.chunk_every(500) |> Enum.each(&Oban.insert_all/1)
    length(jobs)
  end

  @doc "Queues every active campaign that has owner names turned on."
  def queue_all do
    Campaign
    |> where([c], c.find_owners and c.status == "active")
    |> Repo.all()
    |> Enum.map(&queue/1)
    |> Enum.sum()
  end

  # `insert_all` skips the worker's uniqueness check, and a big drip takes
  # longer than the half hour between runs to get through, so people still
  # waiting for their lookup are left out here instead.
  defp already_queued do
    worker = inspect(FindOwner)

    Oban.Job
    |> where([j], j.worker == ^worker)
    |> where([j], j.state in ["available", "scheduled", "executing", "retryable"])
    |> select([j], j.args["prospect_id"])
    |> Repo.all()
  end

  defp unlooked(campaign_id) do
    Prospect
    |> join(:inner, [p], e in Enrollment, on: e.prospect_id == p.id)
    |> where([_p, e], e.campaign_id == ^campaign_id)
    |> where([_p, e], e.status == "active" and e.current_position == 0)
    |> where([p], is_nil(p.first_name) or p.first_name == "")
    |> where([p], fragment("coalesce(?->>'owner_status', '') = ''", p.custom_fields))
    |> select([p], p.id)
    |> distinct(true)
    |> Repo.all()
  end

  @doc "How many in each status, for the campaign page."
  def counts(campaign_id) do
    Prospect
    |> join(:inner, [p], e in Enrollment,
      on: e.prospect_id == p.id and e.campaign_id == ^campaign_id
    )
    |> where([p], fragment("coalesce(?->>'owner_status', '') <> ''", p.custom_fields))
    |> group_by([p], fragment("?->>'owner_status'", p.custom_fields))
    |> select([p], {fragment("?->>'owner_status'", p.custom_fields), count(p.id)})
    |> Repo.all()
    |> Map.new()
  end

  ## Looking one up

  @doc "Settles a lookup that kept failing, so it isn't queued again."
  def give_up(%Prospect{} = prospect, reason) do
    Logger.warning("owner: giving up on #{prospect.id}: #{inspect(reason)}")
    record(prospect, %{"owner_status" => "error", "owner_note" => inspect(reason)})
  end

  @doc """
  Looks up one person's owner and records what happened.

  `{:ok, status}` with the status recorded, or `{:wait, ms}` when their site
  asked us to slow down, or `{:error, reason}` worth retrying.
  """
  def find(%Prospect{} = prospect) do
    with :ok <- unnamed(prospect),
         {:ok, website} <- website(prospect),
         {:ok, pages} <- read_site(website) do
      text = Enum.map_join(pages, "\n", & &1.text)

      case look(prospect, text, pages) do
        {:found, owner, method} -> record_found(prospect, owner, method)
        :none -> record(prospect, %{"owner_status" => "none"})
        {:rejected, why} -> rejected(prospect, why)
        {:error, reason} -> {:error, reason}
      end
    else
      {:skip, status} -> record(prospect, %{"owner_status" => status})
      {:wait, ms} -> {:wait, ms}
    end
  end

  # Patterns first; Claude only when they find nothing and there's a key.
  defp look(prospect, text, pages) do
    case Patterns.find(text) do
      %{} = owner ->
        with :ok <- check(owner, text), do: {:found, source(owner, pages), "pattern"}

      nil ->
        if Claude.configured?(), do: ask_claude(prospect, text, pages), else: :none
    end
  end

  defp ask_claude(prospect, text, pages) do
    flat = text |> collapse() |> String.slice(0, @max_chars)

    case Claude.find(about(prospect), flat) do
      {:ok, :none} ->
        :none

      {:ok, owner} ->
        with :ok <- check(owner, text), do: {:found, source(owner, pages), "claude"}

      {:error, :no_api_key} ->
        :none

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp rejected(prospect, why) do
    Logger.info("owner: rejected for #{prospect.id}: #{why}")
    record(prospect, %{"owner_status" => "rejected"})
  end

  defp unnamed(%Prospect{first_name: first}) when is_binary(first) and first != "",
    do: {:skip, "had_name"}

  defp unnamed(_), do: :ok

  defp website(%Prospect{website: website}) when is_binary(website) and website != "" do
    if String.starts_with?(website, ["http://", "https://"]),
      do: {:ok, website},
      else: {:ok, "https://" <> website}
  end

  defp website(_), do: {:skip, "no_website"}

  defp about(prospect) do
    %{
      company: prospect.company || "the business",
      industry: prospect.industry || Prospect.custom_field(prospect, "industry") || "local"
    }
  end

  # The page whose text holds the quote, so a name can be traced back.
  defp source(owner, pages) do
    needle = normalize(owner.quote)

    url =
      Enum.find_value(pages, List.first(pages).url, fn page ->
        if String.contains?(normalize(page.text), needle), do: page.url
      end)

    Map.put(owner, :source, url)
  end

  ## Checking a name

  @doc """
  `:ok` when a name is fit to greet someone with, `{:rejected, why}` otherwise.

  The quote has to be on the site, and the name has to be inside the quote, so
  a name can't come from anywhere but the words that call them the owner.
  """
  def check(%{first_name: first, quote: quote} = owner, site_text) do
    last = Map.get(owner, :last_name) || ""
    site = normalize(site_text)
    quoted = normalize(quote)

    cond do
      not name_shaped?(first) -> {:rejected, "not a first name"}
      last != "" and not name_shaped?(last) -> {:rejected, "not a last name"}
      String.length(quoted) < 4 -> {:rejected, "no quote"}
      not String.contains?(site, quoted) -> {:rejected, "quote not on the site"}
      not word_in?(quoted, first) -> {:rejected, "first name not in the quote"}
      last != "" and not word_in?(quoted, last) -> {:rejected, "last name not in the quote"}
      old_founder?(quoted) -> {:rejected, "founded long ago, not said to run it now"}
      true -> :ok
    end
  end

  # "Founded in 1954 by Armando and Maria" names who started the business, not
  # who runs it now. Past this many years, a founding on its own isn't enough;
  # "founded it in 1990 and still runs it" or "owner" in the same words is.
  @founder_years 25

  defp old_founder?(quoted) do
    founded? = Regex.match?(~r/\b(founded|started|established|began)\b/i, quoted)
    still? = Regex.match?(~r/\b(owner|owns|president|ceo|runs|still|today|currently)\b/i, quoted)

    oldest =
      ~r/\b(1[89]\d\d|20\d\d)\b/
      |> Regex.scan(quoted, capture: :all_but_first)
      |> Enum.map(fn [year] -> String.to_integer(year) end)
      |> Enum.min(fn -> nil end)

    founded? and not still? and is_integer(oldest) and
      Date.utc_today().year - oldest > @founder_years
  end

  defp name_shaped?(name),
    do: Regex.match?(~r/^\p{Lu}[\p{L}'\-. ]{0,30}$/u, name || "")

  defp word_in?(text, word) do
    Regex.match?(~r/(^|[^\p{L}])#{Regex.escape(normalize(word))}($|[^\p{L}])/u, text)
  end

  defp normalize(text) do
    text
    |> String.downcase()
    |> String.replace(~r/[’‘]/u, "'")
    |> String.replace(~r/[–—]/u, "-")
    |> collapse()
  end

  ## Recording

  defp record_found(prospect, owner, method) do
    fields = %{
      "owner_status" => "found",
      "owner_method" => method,
      "owner_quote" => owner.quote,
      "owner_source" => owner.source
    }

    custom = prospect.custom_fields |> Kernel.||(%{}) |> Map.merge(fields) |> stamp()

    changes =
      %{custom_fields: custom, first_name: owner.first_name}
      |> put_unless_blank(:last_name, prospect.last_name, owner.last_name)
      |> put_unless_blank(:title, prospect.title, owner[:title])

    case prospect |> Ecto.Changeset.change(changes) |> Repo.update() do
      {:ok, _} -> {:ok, "found"}
      {:error, reason} -> {:error, reason}
    end
  end

  # Fills a field only when the prospect had nothing in it and we have something.
  defp put_unless_blank(changes, key, existing, value) do
    cond do
      is_binary(existing) and existing != "" -> changes
      is_binary(value) and value != "" -> Map.put(changes, key, value)
      true -> changes
    end
  end

  defp record(prospect, fields) do
    custom = prospect.custom_fields |> Kernel.||(%{}) |> Map.merge(fields) |> stamp()

    case prospect |> Ecto.Changeset.change(custom_fields: custom) |> Repo.update() do
      {:ok, _} -> {:ok, fields["owner_status"]}
      {:error, reason} -> {:error, reason}
    end
  end

  defp stamp(custom),
    do: Map.put(custom, "owner_at", DateTime.utc_now() |> DateTime.to_iso8601())

  ## Reading the site

  @doc """
  The homepage and up to two pages about the business, as `%{url:, text:}`,
  text one line per element. `{:skip, "site_unreadable"}` when the homepage
  can't be read.
  """
  def read_site(website) do
    with {:ok, home_html} <- page(website) do
      home = %{url: website, text: text(home_html)}

      extra =
        website
        |> about_urls(home_html)
        |> Enum.reduce_while([], fn url, acc ->
          if length(acc) >= @max_extra_pages do
            {:halt, acc}
          else
            case page(url) do
              {:ok, html} -> {:cont, [%{url: url, text: text(html)} | acc]}
              _ -> {:cont, acc}
            end
          end
        end)
        |> Enum.reverse()

      pages = [home | extra]

      if pages |> Enum.map_join(" ", & &1.text) |> String.length() < 80,
        do: {:skip, "site_unreadable"},
        else: {:ok, pages}
    else
      {:wait, ms} -> {:wait, ms}
      _ -> {:skip, "site_unreadable"}
    end
  end

  # The homepage's own links to its about pages, then the usual guesses.
  defp about_urls(website, home_html) do
    base = URI.parse(website)
    host = base.host && String.replace_prefix(base.host, "www.", "")

    linked =
      case Floki.parse_document(home_html) do
        {:ok, doc} ->
          doc
          |> Floki.find("a[href]")
          |> Enum.filter(fn a ->
            href = a |> Floki.attribute("href") |> List.first() || ""
            Regex.match?(@about_link, href) or Regex.match?(@about_link, Floki.text(a))
          end)
          |> Enum.map(fn a -> a |> Floki.attribute("href") |> List.first() end)
          |> Enum.map(&absolute(base, &1))
          |> Enum.filter(&same_host?(&1, host))

        _ ->
          []
      end

    guesses =
      :cold_forge
      |> Application.get_env(:owner_about_paths, @about_paths)
      |> Enum.map(&URI.to_string(%{base | path: &1, query: nil, fragment: nil}))

    (linked ++ guesses)
    |> Enum.map(&String.replace(&1, ~r/#.*$/, ""))
    |> Enum.reject(&(&1 in ["", website, website <> "/"]))
    |> Enum.uniq()
  end

  defp absolute(base, href) do
    base |> URI.merge(href) |> URI.to_string()
  rescue
    _ -> ""
  end

  defp same_host?(url, host) do
    case URI.parse(url) do
      %URI{scheme: scheme, host: h} when scheme in ["http", "https"] and is_binary(h) ->
        String.replace_prefix(h, "www.", "") == host

      _ ->
        false
    end
  end

  # The host's gap between pages is a few seconds; sat out here once rather
  # than requeueing, which would start the site over.
  defp page(url, waited? \\ false) do
    case Fetcher.fetch(url) do
      {:ok, %{body: body}} ->
        {:ok, body}

      {:error, {:wait, ms}} when not waited? and ms <= 10_000 ->
        Process.sleep(ms)
        page(url, true)

      {:error, {:wait, ms}} ->
        {:wait, ms}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # One line per element, so a name in a heading and the title under it stay
  # apart from the rest of the page but next to each other.
  defp text(html) do
    case Floki.parse_document(html) do
      {:ok, doc} ->
        doc
        |> Floki.filter_out("style")
        |> Floki.filter_out("script")
        |> Floki.filter_out("noscript")
        |> Floki.filter_out(:comment)
        |> Floki.text(sep: "\n")
        |> String.split("\n")
        |> Enum.map(&(&1 |> String.replace(~r/[ \t\x{00A0}]+/u, " ") |> String.trim()))
        |> Enum.reject(&(&1 == ""))
        |> Enum.join("\n")

      _ ->
        ""
    end
  end

  defp collapse(text), do: text |> String.replace(~r/\s+/u, " ") |> String.trim()
end
