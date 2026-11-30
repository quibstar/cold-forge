defmodule ColdForge.Workers.CrawlOrg do
  @moduledoc """
  Reads one organisation's own website looking for a published address.

  Tries the homepage first, then the pages that exist to be written to, and
  stops at the first address found — there is no reason to fetch four pages of
  a site that put the address in its footer.

  Three outcomes, and the middle one is the most common:

    * an address, recorded with the exact page it was on
    * no address published, so the organisation goes to the call list
    * a notice asking not to be solicited, which takes it off both lists

  Snoozes rather than sleeps when the host was hit too recently, so one slow
  host cannot occupy a worker. `max_attempts` is low because the failures worth
  retrying are transient by definition; a site that is genuinely gone should
  stop costing us attempts — and on the last one, whatever went wrong, the
  place is settled as unreachable rather than left "checking" for ever, which
  is what kept a finished Michigan run saying 64 left.
  """

  # One check per place at a time. Without this every finished search re-queued
  # the same places, and a Michigan run built a queue of 105,875 checks for
  # about 1,600 websites.
  use Oban.Worker,
    queue: :crawl,
    max_attempts: 3,
    unique: [keys: [:org_id], states: :incomplete, period: :infinity]

  # A gap we will sit out in the job rather than requeueing for. Covers the
  # default per-host pace; anything longer than this is a site asking for real
  # patience, and that belongs on the queue.
  @inline_wait_ms 5_000

  # Once a page has been read, a snooze would start the site over from its
  # homepage — and a site that asks for a long gap between pages would then
  # loop for ever, reading its homepage and snoozing. So past the first page
  # the gap is waited out here, up to this long; a site asking for more than
  # a minute between pages gets what was read so far.
  @max_wait_after_first_page_ms 60_000

  # A hard stop on waiting for a host's turn: three, the same as the tries a
  # failure gets. Each snooze costs nothing but a visit to the business's own
  # site, yet a check that never finishes keeps a run from ever saying it's
  # done. After that the place goes to the call list.
  @max_snoozes 3

  require Logger

  alias ColdForge.Sourcing
  alias ColdForge.Sourcing.{Extractor, Fetcher, Org}

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"org_id" => org_id}} = job) do
    check(org_id, snoozes(job))
  rescue
    error ->
      if job.attempt >= job.max_attempts do
        Logger.warning(
          "sourcing: giving up on #{org_id} after #{job.attempt} tries — " <>
            Exception.format_banner(:error, error, __STACKTRACE__)
        )

        give_up(org_id)
      else
        reraise error, __STACKTRACE__
      end
  end

  defp give_up(org_id) do
    case Sourcing.get_org(org_id) do
      %Org{status: "discovered"} = org ->
        {:ok, _} = Sourcing.record_unreachable(org)
        :ok

      _settled_or_gone ->
        :ok
    end
  end

  defp snoozes(%Oban.Job{meta: %{"snoozed" => n}}) when is_integer(n), do: n
  defp snoozes(_job), do: 0

  defp check(org_id, snoozes) do
    case Sourcing.get_org!(org_id) do
      %Org{status: status} when status in ["rejected", "promoted"] ->
        # Already settled; a duplicate job shouldn't re-crawl.
        :ok

      %Org{website: nil} = org ->
        {:ok, _} = Sourcing.reject(org, :no_website)
        :ok

      %Org{} = org ->
        crawl(org, Fetcher.candidate_urls(org.website), false, snoozes, [])
    end
  end

  # Out of pages to try: nothing published. Not a failure — it is the answer
  # for most owner-operated contractors and small rescues, and it is what puts
  # them on the call list instead.
  defp crawl(org, [], _read_one?, _snoozes, pages) do
    {:ok, _} = Sourcing.record_nothing_found(org, pages: pages)
    :ok
  end

  # `pages` are the bodies read so far, newest first, so the kind check can
  # judge the site by everything the crawl saw, homepage included.
  defp crawl(org, [url | rest], read_one?, snoozes, pages) do
    case Fetcher.fetch(url) do
      {:ok, %{body: body}} ->
        result = Extractor.extract(body, url)
        pages = [body | pages]

        cond do
          result.no_solicitation ->
            {:ok, _} =
              Sourcing.reject(org, :no_solicitation, %{
                no_solicitation: true,
                notice_text: result.notice_text,
                has_contact_form: result.has_contact_form
              })

            :ok

          candidate = Extractor.best(result) ->
            {:ok, _} = Sourcing.record_found(org, candidate, result, pages: pages)
            :ok

          true ->
            # Nothing here; remember a contact form if we saw one, then move on.
            crawl(note_form(org, result), rest, true, snoozes, pages)
        end

      # The host was hit too recently. Every candidate page is on the same host,
      # so a short gap is waited out here: snoozing instead would cost one job
      # attempt per page and a four-page site would exhaust max_attempts before
      # reaching its contact page. A long gap — a site asking for a big
      # Crawl-delay — goes back on the queue rather than parking a worker.
      {:error, {:wait, ms}} when ms <= @inline_wait_ms ->
        Process.sleep(ms)
        crawl(org, [url | rest], read_one?, snoozes, pages)

      # Waited for this host's turn as long as we will: never read, so it's
      # unreachable as far as we can tell.
      {:error, {:wait, _ms}} when not read_one? and snoozes >= @max_snoozes ->
        {:ok, _} = Sourcing.record_unreachable(org)
        :ok

      # Nothing read yet, so nothing lost by starting over later.
      {:error, {:wait, ms}} when not read_one? ->
        {:snooze, max(div(ms, 1000), 1)}

      {:error, {:wait, ms}} when ms <= @max_wait_after_first_page_ms ->
        Process.sleep(ms)
        crawl(org, [url | rest], read_one?, snoozes, pages)

      {:error, {:wait, _ms}} ->
        crawl(org, [], read_one?, snoozes, pages)

      {:error, :disallowed_by_robots} ->
        # Only this path is forbidden; another might not be.
        crawl(org, rest, read_one?, snoozes, pages)

      {:error, reason} ->
        Logger.debug("sourcing: #{url} unavailable (#{inspect(reason)})")
        crawl(org, rest, read_one?, snoozes, pages)
    end
  end

  defp note_form(org, %{has_contact_form: true}), do: %{org | has_contact_form: true}
  defp note_form(org, _result), do: org
end
