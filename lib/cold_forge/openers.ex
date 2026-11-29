defmodule ColdForge.Openers do
  @moduledoc """
  A one-line opener written from each business's own website, tested against
  the plain email.

  For a campaign with `personal_openers` on, every person not yet emailed is
  put in one of two halves, fixed by their id so it never changes:

    * **personal** — Claude reads their homepage and about page and writes one
      line from a fact on it (`ColdForge.Openers.Claude`). It lands in their
      `opener` field, which the first email shows through `{{opener}}`.
    * **control** — nothing is written; their email goes out as it is.

  A line is kept only if it passes `check/2`: short, plain, and resting on
  words that really are on their site, numbers included. Anything else, and
  any site that can't be read, leaves `opener` empty, so `{{opener}}` renders
  as nothing and that person gets the plain email. A made-up fact in the first
  line of a cold email is worse than no line.

  Everything is kept in the prospect's `custom_fields`, so it shows on their
  page and needs no table: `opener`, `opener_arm`, `opener_status` and
  `opener_quote` (the words on the site the line came from).
  """

  import Ecto.Query
  require Logger

  alias ColdForge.Openers.Claude
  alias ColdForge.Outreach.{Campaign, Enrollment, Message, Prospect}
  alias ColdForge.Repo
  alias ColdForge.Sourcing.Fetcher
  alias ColdForge.Workers.WriteOpener

  # Tried after the homepage, first one that reads wins. Each costs the
  # host's few-second gap; tests shorten the list.
  @about_paths ["/about", "/about-us"]

  # Enough of a homepage and an about page to find a fact in, and a cap on
  # what one call costs.
  @max_chars 12_000

  @max_words 25
  @max_line_chars 180

  ## Halves

  @doc "Which half a person is in: the same answer every time for the same id."
  def arm(%Prospect{id: id}), do: arm(id)

  def arm(id) when is_binary(id),
    do: if(:erlang.phash2(id, 2) == 0, do: "personal", else: "control")

  ## Queueing

  @doc """
  Queues a line for everyone in the campaign who hasn't been emailed yet and
  hasn't been put in a half. Returns how many were queued.
  """
  def queue(%Campaign{id: campaign_id}) do
    jobs =
      campaign_id
      |> unwritten()
      |> Enum.map(&WriteOpener.new(%{prospect_id: &1, campaign_id: campaign_id}))

    jobs |> Enum.chunk_every(500) |> Enum.each(&Oban.insert_all/1)
    length(jobs)
  end

  @doc "Queues every active campaign that has openers turned on."
  def queue_all do
    Campaign
    |> where([c], c.personal_openers and c.status == "active")
    |> Repo.all()
    |> Enum.map(&queue/1)
    |> Enum.sum()
  end

  defp unwritten(campaign_id) do
    Prospect
    |> join(:inner, [p], e in Enrollment, on: e.prospect_id == p.id)
    |> where([_p, e], e.campaign_id == ^campaign_id)
    |> where([_p, e], e.status == "active" and e.current_position == 0)
    |> where([p], fragment("coalesce(?->>'opener_arm', '') = ''", p.custom_fields))
    |> select([p], p.id)
    |> distinct(true)
    |> Repo.all()
  end

  ## Writing one

  @doc """
  Puts one person in their half and, for the personal half, writes their line.

  `{:ok, status}` with the status recorded, or `{:wait, ms}` when their site
  asked us to slow down.
  """
  def write(%Prospect{} = prospect, project) do
    case arm(prospect) do
      "control" -> record(prospect, %{"opener_arm" => "control", "opener_status" => "control"})
      "personal" -> write_personal(prospect, project)
    end
  end

  defp write_personal(prospect, project) do
    with {:ok, website} <- website(prospect),
         {:ok, text} <- site_text(website),
         {:ok, %{line: line, quote: quote}} <- Claude.write(about(prospect, project), text),
         :ok <- check(%{line: line, quote: quote}, text) do
      record(prospect, %{
        "opener_arm" => "personal",
        "opener_status" => "written",
        "opener" => line,
        "opener_quote" => quote
      })
    else
      {:wait, ms} ->
        {:wait, ms}

      {:ok, :none} ->
        record(prospect, %{"opener_arm" => "personal", "opener_status" => "nothing_specific"})

      {:skip, status} ->
        record(prospect, %{"opener_arm" => "personal", "opener_status" => status})

      {:rejected, why} ->
        Logger.info("opener: rejected for #{prospect.id}: #{why}")
        record(prospect, %{"opener_arm" => "personal", "opener_status" => "rejected"})

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp about(prospect, project) do
    %{
      sender: project.from_name || "Kris",
      project: project.name,
      company: prospect.company || "their company",
      industry: prospect.industry || Prospect.custom_field(prospect, "industry") || "local"
    }
  end

  defp website(%Prospect{website: website}) when is_binary(website) and website != "" do
    if String.starts_with?(website, ["http://", "https://"]),
      do: {:ok, website},
      else: {:ok, "https://" <> website}
  end

  defp website(_), do: {:skip, "no_website"}

  @doc """
  Readable text from a site's homepage and, if it has one, its about page.
  `{:skip, "site_unreadable"}` when the homepage can't be read.
  """
  def site_text(website) do
    base = website |> URI.parse() |> Map.merge(%{path: nil, query: nil, fragment: nil})

    with {:ok, home} <- page(website) do
      about =
        :cold_forge
        |> Application.get_env(:opener_about_paths, @about_paths)
        |> Enum.find_value("", fn path ->
          case page(URI.to_string(%{base | path: path})) do
            {:ok, text} -> text
            _ -> nil
          end
        end)

      text = [home, about] |> Enum.reject(&(&1 == "")) |> Enum.join("\n\n")

      if String.length(text) < 80,
        do: {:skip, "site_unreadable"},
        else: {:ok, String.slice(text, 0, @max_chars)}
    else
      {:wait, ms} -> {:wait, ms}
      _ -> {:skip, "site_unreadable"}
    end
  end

  # The host's gap between pages is a few seconds; sat out here once rather
  # than requeueing, which would start the site over.
  defp page(url, waited? \\ false) do
    case Fetcher.fetch(url) do
      {:ok, %{body: body}} ->
        {:ok, text(body)}

      {:error, {:wait, ms}} when not waited? and ms <= 10_000 ->
        Process.sleep(ms)
        page(url, true)

      {:error, {:wait, ms}} ->
        {:wait, ms}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp text(html) do
    case Floki.parse_document(html) do
      {:ok, doc} ->
        doc
        |> Floki.filter_out("style")
        |> Floki.filter_out("script")
        |> Floki.filter_out("noscript")
        |> Floki.filter_out(:comment)
        |> Floki.text(sep: " ")
        |> String.replace(~r/\s+/u, " ")
        |> String.trim()

      _ ->
        ""
    end
  end

  ## Checking a line

  @doc """
  `:ok` when a line is fit to send, `{:rejected, why}` otherwise.

  Its quote has to be on the site, and every number in the line has to be in
  the quote — so a line can't claim "since 2009" off a site that says 2012.
  """
  def check(%{line: line, quote: quote}, site_text) do
    words = line |> String.split(~r/\s+/u, trim: true) |> length()
    site = normalize(site_text)
    quoted = normalize(quote)

    cond do
      line == "" ->
        {:rejected, "empty"}

      words > @max_words or String.length(line) > @max_line_chars ->
        {:rejected, "too long"}

      String.contains?(line, ["!", "?", "{", "}", "http", "www."]) ->
        {:rejected, "punctuation or link"}

      line =~ ~r/\b(amazing|impressive|awesome|incredible|love)\b/iu ->
        {:rejected, "praise"}

      length(String.split(quoted, " ", trim: true)) < 3 ->
        {:rejected, "quote too short"}

      not String.contains?(site, quoted) ->
        {:rejected, "quote not on the site"}

      not numbers_in?(line, quote) ->
        {:rejected, "number not in the quote"}

      true ->
        :ok
    end
  end

  defp numbers_in?(line, quote) do
    quote_numbers = numbers(quote)
    Enum.all?(numbers(line), &(&1 in quote_numbers))
  end

  defp numbers(text), do: ~r/\d+/ |> Regex.scan(text) |> List.flatten()

  # Case, curly quotes, dashes and runs of space shouldn't decide whether a
  # quote is "on the site".
  defp normalize(text) do
    text
    |> String.downcase()
    |> String.replace(~r/[\x{2018}\x{2019}\x{201C}\x{201D}"']/u, "")
    |> String.replace(~r/[\x{2013}\x{2014}-]/u, " ")
    |> String.replace(~r/\s+/u, " ")
    |> String.trim()
  end

  defp record(prospect, fields) do
    fields = Map.put(fields, "opener_at", DateTime.utc_now() |> DateTime.to_iso8601())
    custom = Map.merge(prospect.custom_fields || %{}, fields)

    {:ok, _} = prospect |> Ecto.Changeset.change(custom_fields: custom) |> Repo.update()
    {:ok, fields["opener_status"]}
  end

  ## Review and results

  @doc "Everyone in the campaign who has a line, newest first, for reading before they go."
  def written(campaign_id) do
    Prospect
    |> join(:inner, [p], e in Enrollment,
      on: e.prospect_id == p.id and e.campaign_id == ^campaign_id
    )
    |> where([p], fragment("?->>'opener_status' = 'written'", p.custom_fields))
    |> order_by([p], desc: fragment("?->>'opener_at'", p.custom_fields))
    |> select([p, e], %{prospect: p, sent?: e.current_position > 0})
    |> Repo.all()
  end

  @doc "How many in each status, for the progress line."
  def counts(campaign_id) do
    Prospect
    |> join(:inner, [p], e in Enrollment,
      on: e.prospect_id == p.id and e.campaign_id == ^campaign_id
    )
    |> where([p], fragment("coalesce(?->>'opener_status', '') <> ''", p.custom_fields))
    |> group_by([p], fragment("?->>'opener_status'", p.custom_fields))
    |> select([p], {fragment("?->>'opener_status'", p.custom_fields), count(p.id)})
    |> Repo.all()
    |> Map.new()
  end

  @doc "Takes a line back out. That person gets the plain email; their half doesn't change."
  def remove(prospect_id) do
    prospect = Repo.get!(Prospect, prospect_id)

    custom =
      (prospect.custom_fields || %{})
      |> Map.delete("opener")
      |> Map.put("opener_status", "removed")

    prospect |> Ecto.Changeset.change(custom_fields: custom) |> Repo.update()
  end

  @doc """
  The test's scoreboard: of the people whose first email has gone out since
  they were put in a half, how many in each half replied (a person, not an
  auto-reply).

  The personal half counts everyone in it, line or not, so the comparison is
  fair; `with_line` is how many of them actually got one.
  """
  def results(campaign_id) do
    rows =
      from(m in Message,
        join: s in assoc(m, :campaign_step),
        join: e in assoc(m, :enrollment),
        join: p in assoc(m, :prospect),
        where: e.campaign_id == ^campaign_id and s.position == 1 and m.status == "sent",
        where: fragment("coalesce(?->>'opener_arm', '') <> ''", p.custom_fields),
        select: %{
          arm: fragment("?->>'opener_arm'", p.custom_fields),
          opener: fragment("?->>'opener'", p.custom_fields),
          body: m.body,
          replied:
            fragment(
              "exists (select 1 from replies r where r.prospect_id = ? and not r.automated)",
              p.id
            )
        }
      )
      |> Repo.all()

    for arm <- ["personal", "control"], into: %{} do
      in_arm = Enum.filter(rows, &(&1.arm == arm))
      replied = Enum.count(in_arm, & &1.replied)
      sent = length(in_arm)

      with_line =
        Enum.count(in_arm, &(is_binary(&1.opener) and String.contains?(&1.body || "", &1.opener)))

      {arm,
       %{
         sent: sent,
         replied: replied,
         rate: if(sent > 0, do: Float.round(replied * 100 / sent, 2), else: 0.0),
         with_line: with_line
       }}
    end
  end
end
