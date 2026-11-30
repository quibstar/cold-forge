defmodule ColdForge.Sourcing do
  @moduledoc """
  Finding organisations worth writing to, and recording why the rest weren't.

  The flow: a discovery source lists organisations → ones with a website get
  crawled → the ones whose own site publishes an address become prospects, and
  the ones that don't are kept with a reason. Nothing is promoted automatically;
  `promote/2` is called deliberately, because a send list is not a place for
  anything a person hasn't looked at.
  """

  import Ecto.Query
  require Logger

  alias ColdForge.Outreach
  alias ColdForge.Outreach.Prospect
  alias ColdForge.Repo
  alias ColdForge.Verification
  alias ColdForge.Sourcing.{KindCheck, Org, Source}
  alias ColdForge.Workers.{CrawlOrg, FindWebsite, RunSource}

  ## Sources — saved searches

  @doc "A project's saved searches. Without `:project_id`, every one of them."
  def list_sources(opts \\ []) do
    Source
    |> maybe_project(Keyword.get(opts, :project_id))
    |> maybe_market(Keyword.get(opts, :market_id))
    |> order_by([s], asc: s.name)
    |> preload(:project)
    |> Repo.all()
  end

  defp maybe_market(query, nil), do: query
  defp maybe_market(query, market_id), do: where(query, [s], s.market_id == ^market_id)

  defp maybe_project(query, nil), do: query
  defp maybe_project(query, project_id), do: where(query, [s], s.project_id == ^project_id)

  def get_source!(id), do: Source |> Repo.get!(id) |> Repo.preload([:project, :campaign])

  def change_source(%Source{} = source, attrs \\ %{}), do: Source.changeset(source, attrs)

  def create_source(attrs) do
    %Source{} |> Source.changeset(attrs) |> Repo.insert()
  end

  def update_source(%Source{} = source, attrs) do
    source |> Source.changeset(attrs) |> Repo.update()
  end

  def delete_source(%Source{} = source), do: Repo.delete(source)

  @doc """
  Starts a source's search. The work happens in Oban, so the page doesn't wait
  on a provider that may be paginating through several towns.
  """
  def run_source(%Source{} = source) do
    case %{source_id: source.id} |> RunSource.new() |> Oban.insert() do
      {:ok, _job} -> {:ok, source}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc "Marks a run as started, so the page can say when it last went looking."
  def touch_run(%Source{} = source, summary) do
    source
    |> Ecto.Changeset.change(%{
      last_run_at: DateTime.utc_now() |> DateTime.truncate(:second),
      last_run_summary: summary
    })
    |> Repo.update()
  end

  @doc "How a source's organisations are getting on, by status."
  def counts_for_source(%Source{} = source) do
    Org
    |> where([o], o.source_id == ^source.id)
    |> group_by([o], o.status)
    |> select([o], {o.status, count(o.id)})
    |> Repo.all()
    |> Map.new()
  end

  @doc """
  Stores rows from a discovery source, skipping ones already seen. Returns the
  counts and the organisations actually inserted, so the caller queues checks
  for those and nothing else.
  """
  @spec record_discovered([map()]) ::
          {:ok, %{inserted: non_neg_integer(), skipped: non_neg_integer(), orgs: [Org.t()]}}
  def record_discovered(rows) when is_list(rows) do
    {orgs, skipped} =
      Enum.reduce(rows, {[], 0}, fn attrs, {orgs, skip} ->
        case %Org{} |> Org.discovery_changeset(attrs) |> Repo.insert() do
          {:ok, org} ->
            {[org | orgs], skip}

          {:error, changeset} ->
            # Already found is the expected miss. Anything else is a row thrown
            # away, and counting it as "already known" is how a whole run once
            # saved nothing without a word.
            unless already_known?(changeset) do
              Logger.warning(
                "sourcing: dropped #{inspect(attrs[:name])} — #{inspect(changeset.errors)}"
              )
            end

            {orgs, skip + 1}
        end
      end)

    {:ok, %{inserted: length(orgs), skipped: skipped, orgs: Enum.reverse(orgs)}}
  end

  defp already_known?(changeset) do
    Enum.all?(changeset.errors, fn {_field, {_msg, opts}} -> opts[:constraint] == :unique end)
  end

  @crawl_worker "ColdForge.Workers.CrawlOrg"
  @search_worker "ColdForge.Workers.RunSourceQuery"
  @incomplete ~w(available scheduled executing retryable)

  @doc """
  Where a source's run has got to: searches still to run, websites still to
  check, and whether it's finished.

  Searches come from the job queue (pending only — finished jobs are pruned
  after a week), measured against the total the last run queued. `stalled`
  counts websites waiting with no check queued for them: nonzero means the run
  can't finish on its own, and `queue_missing_crawls/1` is the cure.
  """
  def progress(%Source{} = source) do
    searches_left =
      Oban.Job
      |> where([j], j.worker == @search_worker and j.state in @incomplete)
      |> where([j], fragment("?->>'source_id'", j.args) == ^source.id)
      |> Repo.aggregate(:count)

    checking =
      Org
      |> where([o], o.source_id == ^source.id and o.status == "discovered")
      |> Repo.aggregate(:count)

    queued_ids =
      from(j in Oban.Job,
        where: j.worker == @crawl_worker and j.state in @incomplete,
        select: fragment("?->>'org_id'", j.args)
      )

    stalled =
      Org
      |> where([o], o.source_id == ^source.id and o.status == "discovered")
      |> where([o], type(o.id, :string) not in subquery(queued_ids))
      |> Repo.aggregate(:count)

    searches_total = get_in(source.last_run_summary || %{}, ["queries"]) || 0

    # A run that has been asked for but hasn't started yet — so the page can
    # say "waiting to start" rather than look as if nothing happened.
    waiting_to_start =
      Oban.Job
      |> where([j], j.worker == "ColdForge.Workers.RunSource" and j.state in @incomplete)
      |> where([j], fragment("?->>'source_id'", j.args) == ^source.id)
      |> Repo.exists?()

    # A flyers search never checks websites, so it's done once it has searched.
    {checking, stalled} = if Source.flyers?(source), do: {0, 0}, else: {checking, stalled}

    %{
      searches_total: searches_total,
      searches_done: max(searches_total - searches_left, 0),
      searches_left: searches_left,
      checking: checking,
      stalled: stalled,
      waiting_to_start: waiting_to_start,
      done:
        not waiting_to_start and source.last_run_at != nil and searches_left == 0 and
          checking == 0
    }
  end

  @doc """
  Queues a check for every website of a source still waiting without one.
  Safe to run any time: a place already queued isn't queued twice.
  """
  def queue_missing_crawls(%Source{purpose: "flyers"}), do: 0

  def queue_missing_crawls(%Source{} = source) do
    queued_ids =
      from(j in Oban.Job,
        where: j.worker == @crawl_worker and j.state in @incomplete,
        select: fragment("?->>'org_id'", j.args)
      )

    Org
    |> where([o], o.source_id == ^source.id and o.status == "discovered")
    |> where([o], not is_nil(o.website))
    |> where([o], type(o.id, :string) not in subquery(queued_ids))
    |> Repo.all()
    |> enqueue_crawls()
  end

  @doc """
  Deletes queued website checks that would do nothing: second and later copies
  for the same place, and checks for places already settled. Returns how many.
  Running checks are left alone.
  """
  def clear_redundant_crawls do
    waiting = ~w(available scheduled retryable)

    keep =
      from(j in Oban.Job,
        where: j.worker == @crawl_worker and j.state in ^@incomplete,
        group_by: fragment("?->>'org_id'", j.args),
        select: min(j.id)
      )

    settled =
      from(o in Org,
        where: o.status != "discovered",
        select: type(o.id, :string)
      )

    {deleted, _} =
      Oban.Job
      |> where([j], j.worker == @crawl_worker and j.state in ^waiting)
      |> where(
        [j],
        j.id not in subquery(keep) or fragment("?->>'org_id'", j.args) in subquery(settled)
      )
      |> Repo.delete_all()

    deleted
  end

  def get_org!(id), do: Repo.get!(Org, id)
  def get_org(id), do: Repo.get(Org, id)

  @doc """
  Organisations for the review queue, newest first.

  Options: `:status`, `:segment`, `:limit`.
  """
  def list_orgs(opts \\ []) do
    Org
    |> maybe_status(Keyword.get(opts, :status))
    |> maybe_view(Keyword.get(opts, :view))
    |> maybe_segment(Keyword.get(opts, :segment))
    |> maybe_source(Keyword.get(opts, :source_id))
    |> order_by([o], desc: o.updated_at)
    |> limit(^Keyword.get(opts, :limit, 200))
    |> Repo.all()
  end

  @doc "How many organisations sit at each status, for the queue's tabs."
  def counts_by_status do
    Org
    |> group_by([o], o.status)
    |> select([o], {o.status, count(o.id)})
    |> Repo.all()
    |> Map.new()
  end

  @doc "The segments actually present, so the filter offers only real options."
  def segments_present do
    Org
    |> distinct(true)
    |> select([o], o.segment)
    |> Repo.all()
    |> Enum.sort()
  end

  defp maybe_source(query, nil), do: query
  defp maybe_source(query, source_id), do: where(query, [o], o.source_id == ^source_id)

  defp maybe_status(query, nil), do: query
  defp maybe_status(query, "all"), do: query
  defp maybe_status(query, status), do: where(query, [o], o.status == ^status)

  # Reasons a place was rejected that still leave it worth a phone call: its
  # website had no address on it, couldn't be read at all, or it has no
  # website. Every other reason — a no-solicitation notice, "not a fit" — is a
  # real decision to leave it alone.
  @phone_reasons ~w(no_address_published unreachable no_website undeliverable_email)

  # What the review page shows, by what can be done with each place rather
  # than by the crawler's internal status. "Rejected" used to be one tab, and
  # it was almost entirely shops whose website simply didn't list an email —
  # call-list material, filed under a name that said they'd been thrown out.
  @views ~w(email review phone no_number checking left_off added)

  @doc "The review tabs, in order."
  def views, do: @views

  defp maybe_view(query, nil), do: query

  defp maybe_view(query, "email"),
    do: where(query, [o], o.status == "fetched" and is_nil(o.review_note))

  # The site reads like something other than what the search was for. Held out
  # of "Add all" until somebody looks, whether it has an address to write to
  # or only a number to call.
  defp maybe_view(query, "review"),
    do:
      where(
        query,
        [o],
        not is_nil(o.review_note) and
          (o.status == "fetched" or
             (o.status == "rejected" and o.reject_reason in ^@phone_reasons and
                not is_nil(o.phone) and o.phone != ""))
      )

  # A phone tab has to mean "you can phone these". It used to mean "no email
  # address was found", which is a different set: the IRS file and the licence
  # registries hand over organisations with no website AND no number, and those
  # sat here looking callable. The Add all button already required a number, so
  # the tab offered forty rows and the button added none of them.
  defp maybe_view(query, "phone"),
    do:
      query
      |> phone_shaped()
      |> where([o], not is_nil(o.phone) and o.phone != "")
      |> where([o], is_nil(o.review_note) or o.status == "needs_website")

  # The ones with nothing to call and nothing to write to. Not a failure and not
  # a bin: somebody has to find the number, and that is real work that should be
  # countable rather than hidden.
  defp maybe_view(query, "no_number"),
    do:
      query
      |> phone_shaped()
      |> where([o], is_nil(o.phone) or o.phone == "")

  defp maybe_view(query, "checking"), do: where(query, [o], o.status == "discovered")

  defp maybe_view(query, "left_off"),
    do:
      where(
        query,
        [o],
        o.status == "rejected" and
          (is_nil(o.reject_reason) or o.reject_reason not in ^@phone_reasons)
      )

  defp maybe_view(query, "added"), do: where(query, [o], o.status == "promoted")

  @doc "How many of a source's organisations are in each review tab."
  def counts_by_view(%Source{} = source) do
    Map.new(@views, fn view ->
      count =
        Org
        |> where([o], o.source_id == ^source.id)
        |> maybe_view(view)
        |> Repo.aggregate(:count)

      {view, count}
    end)
  end

  @doc """
  What a source's "Added" number is actually made of.

  Added counts organisations, and organisations are not prospects: Places lists
  a company once per location, so a shop with three branches is three rows that
  promote onto one prospect. `prospects` is how many rows the project gained,
  counted distinctly, and is exact however old the rows are.

  `created` and `linked` say which happened, and are only recorded for rows
  promoted since the column existed — `unrecorded` is the rest. Which org of a
  group created the shared prospect isn't recoverable after the fact, so those
  are left uncounted rather than guessed at.
  """
  def promotion_breakdown(%Source{} = source) do
    promoted = where(Org, [o], o.source_id == ^source.id and o.status == "promoted")

    %{
      total: Repo.aggregate(promoted, :count),
      prospects: Repo.one(from o in promoted, select: count(o.prospect_id, :distinct)),
      created: promoted |> where([o], o.promotion == "created") |> Repo.aggregate(:count),
      linked: promoted |> where([o], o.promotion == "linked") |> Repo.aggregate(:count),
      unrecorded: promoted |> where([o], is_nil(o.promotion)) |> Repo.aggregate(:count)
    }
  end

  defp phone_shaped(query),
    do:
      where(
        query,
        [o],
        o.status == "needs_website" or
          (o.status == "rejected" and o.reject_reason in ^@phone_reasons)
      )

  @doc "Which review tab an organisation is in."
  def view_of(%Org{status: "fetched", review_note: note}) when is_binary(note), do: "review"
  def view_of(%Org{status: "fetched"}), do: "email"
  def view_of(%Org{status: "needs_website", phone: p}) when p in [nil, ""], do: "no_number"
  def view_of(%Org{status: "needs_website"}), do: "phone"

  def view_of(%Org{status: "rejected", reject_reason: r, phone: p})
      when r in @phone_reasons and p in [nil, ""],
      do: "no_number"

  def view_of(%Org{status: "rejected", reject_reason: r, review_note: note})
      when r in @phone_reasons and is_binary(note),
      do: "review"

  def view_of(%Org{status: "rejected", reject_reason: r}) when r in @phone_reasons, do: "phone"
  def view_of(%Org{status: "rejected"}), do: "left_off"
  def view_of(%Org{status: "discovered"}), do: "checking"
  def view_of(%Org{status: "promoted"}), do: "added"

  @doc "Organisations with a website we haven't crawled yet."
  def crawlable(opts \\ []) do
    limit = Keyword.get(opts, :limit, 100)

    Org
    |> where([o], o.status == "discovered" and not is_nil(o.website))
    |> maybe_segment(Keyword.get(opts, :segment))
    |> maybe_source(Keyword.get(opts, :source_id))
    |> order_by([o], asc: o.inserted_at)
    |> limit(^limit)
    |> Repo.all()
  end

  defp maybe_segment(query, nil), do: query
  defp maybe_segment(query, "all"), do: query
  defp maybe_segment(query, segment), do: where(query, [o], o.segment == ^segment)

  @doc "Queues a crawl for each organisation. Returns how many were queued."
  @spec enqueue_crawls([Org.t()]) :: non_neg_integer()
  def enqueue_crawls(orgs) when is_list(orgs) do
    orgs
    |> Enum.map(&CrawlOrg.new(%{org_id: &1.id}))
    |> Enum.count(fn changeset -> match?({:ok, _}, Oban.insert(changeset)) end)
  end

  @doc """
  Queues a website lookup for each organisation a registry listed without one
  (`ColdForge.Workers.FindWebsite`). Returns how many were queued.
  """
  @spec enqueue_website_lookups([Org.t()]) :: non_neg_integer()
  def enqueue_website_lookups(orgs) when is_list(orgs) do
    orgs
    |> Enum.filter(&(&1.status == "needs_website"))
    |> Enum.map(&FindWebsite.new(%{org_id: &1.id}))
    |> Enum.count(fn changeset -> match?({:ok, _}, Oban.insert(changeset)) end)
  end

  @doc """
  Records the website a lookup found, ready for the crawl. Keeps the phone the
  registry gave, and takes the lookup's only when there wasn't one.
  """
  def record_website(%Org{} = org, %{website: website} = match) do
    org
    |> Ecto.Changeset.change(%{
      website: Org.normalize_website(website),
      phone: org.phone || match[:phone],
      name: match[:rename] || org.name,
      status: "discovered"
    })
    |> Repo.update()
  end

  @doc """
  Records what the crawl found on an organisation's own site.

  The address is checked with Reoon first (`ColdForge.Verification`). One the
  mail server says doesn't exist is kept for the record but files the place as
  `undeliverable_email`, which puts it on the call list like a site with no
  address. When the check can't run — no key, Reoon down — the address is
  recorded unchecked rather than holding up the search.
  """
  def record_found(%Org{} = org, candidate, result, opts \\ []) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    attrs = %{
      review_note: review_note(org, opts),
      email: candidate.email,
      email_source_url: candidate.source_url,
      email_presentation: to_string(candidate.presentation),
      has_contact_form: result.has_contact_form,
      no_solicitation: false,
      fetched_at: now
    }

    case Verification.check(candidate.email) do
      {:ok, verdict} ->
        attrs = Map.merge(attrs, %{email_verdict: verdict, email_checked_at: now})

        if Verification.undeliverable?(verdict) do
          reject(org, :undeliverable_email, attrs)
        else
          org |> Org.crawl_changeset(Map.put(attrs, :status, "fetched")) |> Repo.update()
        end

      :unchecked ->
        org |> Org.crawl_changeset(Map.put(attrs, :status, "fetched")) |> Repo.update()
    end
  end

  defp review_note(org, opts) do
    case KindCheck.check(org.segment, Keyword.get(opts, :pages, [])) do
      {:hold, note} -> note
      :ok -> nil
    end
  end

  @doc """
  Clears a place held for review: somebody looked and it's what the search was
  for, so it goes back with the others and "Add all" can take it.
  """
  def clear_review(%Org{} = org) do
    org |> Org.crawl_changeset(%{review_note: nil}) |> Repo.update()
  end

  @doc """
  Records a look at a website that found no address on it.

  Usually that files the place as phone-only. But if an earlier look already
  found an address, it stays: a site that has since dropped its contact page
  doesn't make a known address wrong, and this used to file places that had an
  email under "no address published".

  `:pages` are the bodies read. A phone-only place is checked by them just as
  one with an address is: most of the call list is made of these.
  """
  def record_nothing_found(org, opts \\ [])

  def record_nothing_found(%Org{email: email} = org, _opts)
      when is_binary(email) and email != "" do
    org
    |> Org.crawl_changeset(%{
      status: "fetched",
      reject_reason: nil,
      fetched_at: DateTime.utc_now() |> DateTime.truncate(:second)
    })
    |> Repo.update()
  end

  def record_nothing_found(%Org{} = org, opts),
    do: reject(org, :no_address_published, %{review_note: review_note(org, opts)})

  @doc """
  Settles a place whose website couldn't be read after every try, so the run
  it belongs to can finish. An email found on an earlier try is kept;
  otherwise it goes to the call list as `unreachable`.
  """
  def record_unreachable(%Org{email: email} = org) when is_binary(email) and email != "",
    do: record_nothing_found(org)

  def record_unreachable(%Org{} = org), do: reject(org, :unreachable)

  @doc """
  Records that this organisation is not an email target, and why.

  Not a failure: `no_address_published` is the commonest outcome and it means
  the organisation goes on the call list instead. Most small rescues and
  owner-operated contractors land here.
  """
  def reject(%Org{} = org, reason, extra \\ %{}) do
    attrs =
      Map.merge(
        %{
          status: "rejected",
          reject_reason: to_string(reason),
          fetched_at: DateTime.utc_now() |> DateTime.truncate(:second)
        },
        extra
      )

    org |> Org.crawl_changeset(attrs) |> Repo.update()
  end

  @doc """
  Makes a prospect of an organisation the crawl found an address for.

  Carries the source URL into `prospect.source`, so the question "where did
  this address come from" is answerable from the send list itself and not only
  from here. An organisation with no address becomes a phone-only prospect when
  it has a number — `Outreach.Prospect` allows that, and the call queue is
  where it belongs.
  """
  def promote(%Org{} = org, project_id) do
    if flyer_org?(org), do: {:error, :flyer_source}, else: promote_or_link(org, project_id)
  end

  # The one place that decides between making a prospect and pointing at one
  # that is already there. Both the single Add and "Add all" come through here,
  # because when they each had their own answer they disagreed: Add inserted a
  # second prospect for a shop the bulk path would have linked.
  defp promote_or_link(%Org{} = org, project_id) do
    case existing_prospect(project_id, org) do
      nil -> do_promote(org, project_id)
      prospect -> link_to_prospect(org, prospect)
    end
  end

  defp link_to_prospect(%Org{} = org, %Prospect{} = prospect) do
    org
    |> Ecto.Changeset.change(%{
      status: "promoted",
      prospect_id: prospect.id,
      promotion: "linked"
    })
    |> Repo.update()
    |> case do
      {:ok, org} -> {:ok, {prospect, org}}
      {:error, reason} -> {:error, reason}
    end
  end

  defp carry_verdict(prospect, %Org{email_verdict: nil}, _), do: {:ok, prospect}
  defp carry_verdict(prospect, _org, true), do: {:ok, prospect}

  defp carry_verdict(prospect, %Org{} = org, false) do
    prospect
    |> Ecto.Changeset.change(
      email_verdict: org.email_verdict,
      email_checked_at: org.email_checked_at
    )
    |> Repo.update()
  end

  # Supply houses and lumber yards found for flyers are not customers. Checked
  # here, not only by hiding buttons, so no path can turn one into a prospect.
  defp flyer_org?(%Org{source_id: nil}), do: false

  defp flyer_org?(%Org{source_id: source_id}),
    do: Repo.exists?(from s in Source, where: s.id == ^source_id and s.purpose == "flyers")

  defp do_promote(%Org{} = org, project_id) do
    # An address Reoon said doesn't exist never reaches a send list: the place
    # becomes a phone-only prospect, which is why it was on the call list.
    undeliverable? = Verification.undeliverable?(org.email_verdict)

    attrs = %{
      project_id: project_id,
      email: if(undeliverable?, do: nil, else: org.email),
      company: org.name,
      phone: org.phone,
      website: org.website,
      industry: org.segment,
      source: org.email_source_url || org.source_url,
      notes: promote_notes(org),
      custom_fields: custom_fields(org)
    }

    Repo.transaction(fn ->
      with {:ok, prospect} <- Outreach.create_prospect(attrs),
           {:ok, prospect} <- carry_verdict(prospect, org, undeliverable?),
           {:ok, org} <-
             org
             |> Ecto.Changeset.change(%{
               status: "promoted",
               prospect_id: prospect.id,
               promotion: "created"
             })
             |> Repo.update() do
        {prospect, org}
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  @doc """
  How many of a source's organisations each "Add all" would take, and how many
  websites are still being checked (and may yet turn up an email address).
  """
  def addable_counts(%Source{} = source) do
    %{
      email: source |> addable(:email) |> Repo.aggregate(:count),
      calls: source |> addable(:calls) |> Repo.aggregate(:count),
      checking:
        Org
        |> where([o], o.source_id == ^source.id and o.status == "discovered")
        |> Repo.aggregate(:count)
    }
  end

  @doc """
  Adds every organisation of a source that suits one channel, as prospects of
  its project.

    * `:email` — a published address, website checked, for the drip.
    * `:calls` — a phone and no address: no website, or a website that didn't
      list one. A search for owner-operated trades turns these up by the
      hundred, and they used to be left behind entirely.

  Either way, a page asking not to be solicited keeps a place out. Somebody
  already a prospect — matched by email or by phone digits, since Places lists
  the same company once per location — is linked rather than added again.

  Returns `{:ok, %{added: n, existing: n, failed: n}}`. A row that fails is left
  alone, so one bad record can't undo the rest.
  """
  def promote_all(%Source{purpose: "flyers"}, _kind), do: {:error, :flyer_source}

  def promote_all(%Source{} = source, kind) when kind in [:email, :calls] do
    totals =
      source
      |> addable(kind)
      |> Repo.all()
      # The flyer guard is on this function's head, so it isn't asked again per
      # row: `promote_or_link` rather than `promote`.
      |> Enum.reduce(%{added: 0, existing: 0, failed: 0}, fn org, acc ->
        case promote_or_link(org, source.project_id) do
          {:ok, {_prospect, %Org{promotion: "linked"}}} ->
            Map.update!(acc, :existing, &(&1 + 1))

          {:ok, _} ->
            Map.update!(acc, :added, &(&1 + 1))

          {:error, _} ->
            Map.update!(acc, :failed, &(&1 + 1))
        end
      end)

    {:ok, totals}
  end

  @doc """
  "Add all and start": adds every organisation with an email address, then
  enrolls the new prospects in the source's drip (`source.campaign_id`).

  Only prospects this made are enrolled. One that was already on the list is
  linked as usual and left where it is: it may be partway through another
  drip, and two drips at once is twice the email.

  A draft drip takes the enrollments and sends nothing until it's started.
  """
  def promote_all_and_enroll(%Source{campaign_id: nil}), do: {:error, :no_campaign}
  def promote_all_and_enroll(%Source{purpose: "flyers"}), do: {:error, :flyer_source}

  def promote_all_and_enroll(%Source{} = source) do
    campaign = Outreach.get_campaign!(source.campaign_id)

    {totals, created} =
      source
      |> addable(:email)
      |> Repo.all()
      |> Enum.reduce({%{added: 0, existing: 0, failed: 0}, []}, fn org, {acc, ids} ->
        case promote_or_link(org, source.project_id) do
          {:ok, {_prospect, %Org{promotion: "linked"}}} ->
            {Map.update!(acc, :existing, &(&1 + 1)), ids}

          {:ok, {prospect, _org}} ->
            {Map.update!(acc, :added, &(&1 + 1)), [prospect.id | ids]}

          {:error, _} ->
            {Map.update!(acc, :failed, &(&1 + 1)), ids}
        end
      end)

    {:ok, %{enrolled: enrolled}} = Outreach.enroll_prospects(campaign, created)
    {:ok, Map.merge(totals, %{enrolled: enrolled, campaign: campaign})}
  end

  defp addable(%Source{id: source_id}, :email) do
    Org
    |> where([o], o.source_id == ^source_id and o.status == "fetched")
    |> where([o], is_nil(o.review_note))
    |> where([o], not o.no_solicitation and not is_nil(o.email) and o.email != "")
  end

  # Exactly the Phone only tab, which now requires a number, so the count on
  # the button and the count on the tab cannot drift apart again.
  defp addable(%Source{id: source_id}, :calls) do
    Org
    |> where([o], o.source_id == ^source_id)
    |> maybe_view("phone")
    |> where([o], not o.no_solicitation)
  end

  # Matched on whichever the place has: its email, or its phone's digits, so
  # "(616) 555-0100" and "616-555-0100" are the same shop.
  defp existing_prospect(project_id, %Org{} = org) do
    email = org.email |> to_string() |> String.trim() |> String.downcase()
    digits = phone_digits(org.phone)

    conditions =
      Enum.filter(
        [
          email != "" && dynamic([p], fragment("lower(?)", p.email) == ^email),
          digits != "" &&
            dynamic(
              [p],
              fragment("regexp_replace(coalesce(?, ''), '\\D', '', 'g')", p.phone) == ^digits
            )
        ],
        & &1
      )

    case conditions do
      [] ->
        nil

      [first | rest] ->
        match =
          Enum.reduce(rest, first, fn condition, acc -> dynamic([p], ^acc or ^condition) end)

        Prospect
        |> where([p], p.project_id == ^project_id)
        |> where(^match)
        |> limit(1)
        |> Repo.one()
    end
  end

  defp phone_digits(nil), do: ""
  defp phone_digits(phone), do: String.replace(phone, ~r/\D/, "")

  # A permit row's facts, as merge fields: "{{permit_city}}" in a drip's copy.
  defp custom_fields(%Org{provider: "permits", raw: raw}) do
    %{
      "permit_city" => raw["permit_city"],
      "permit_count" => raw["permits"] && to_string(raw["permits"])
    }
    |> Enum.reject(fn {_k, v} -> v in [nil, ""] end)
    |> Map.new()
  end

  defp custom_fields(_org), do: %{}

  defp promote_notes(%Org{} = org) do
    [
      "Discovered via #{org.provider}",
      org.provider == "permits" &&
        "#{org.raw["permits"]} #{org.segment} permits in #{org.raw["permit_city"]} in 90 days, " <>
          "latest #{org.raw["last_issued"]}, listed contact #{org.raw["contact_name"] || "none"}",
      org.email_presentation && "address published as #{org.email_presentation}",
      org.has_contact_form && "site also has a contact form"
    ]
    |> Enum.reject(&(&1 in [nil, false]))
    |> Enum.join("; ")
  end
end
