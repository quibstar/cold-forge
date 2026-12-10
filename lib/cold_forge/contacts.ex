defmodule ColdForge.Contacts do
  @moduledoc """
  A project's warm people: the ones who said they're interested, and the ones
  who said "not now, try me in the spring".

  They were scattered before — a reply in the inbox, a row in a call-list CSV,
  a scheduled reminder — and nothing stopped the next cold drip from writing
  to them as if they'd never spoken. Here they're one list per project:

    * **Interested** — wants to hear more; follow up by hand.
    * **Contact later** — asked to be contacted again, usually on a date.
    * **Done** — dealt with; kept so the history stays.

  Each can have a follow-up date and a note. Anyone whose date has come is
  "due", and due people head the list.

  A contact is someone you're talking to yourself, so they come out of cold
  email: saving one stops their active drips, and they can't be added to a
  drip while they're a contact (`ColdForge.Outreach.enroll_prospect/2`).
  Their address isn't suppressed — writing to them by hand still works — and
  taking them off the list doesn't restart anything.
  """
  import Ecto.Query, warn: false

  alias ColdForge.Contacts.Contact
  alias ColdForge.Outreach.{Enrollment, Prospect}
  alias ColdForge.Repo

  @doc """
  The project's contacts, due first, then by follow-up date, then newest.
  `market_id:` narrows to one campaign's people; `done: true` lists the done
  ones instead of the open ones.
  """
  def list(project_id, opts \\ []) do
    statuses = if opts[:done], do: ["done"], else: ["interested", "later"]

    Contact
    |> where([c], c.project_id == ^project_id and c.status in ^statuses)
    |> ColdForge.Markets.within(opts[:market_id], :prospect_id)
    |> order_by([c], asc_nulls_last: c.follow_up_on, desc: c.inserted_at)
    |> preload([:prospect, :reply, :emails])
    |> Repo.all()
  end

  @doc "How many open contacts, and how many of them are due today or earlier."
  def counts(project_id, opts \\ []) do
    today = Date.utc_today()

    Contact
    |> where([c], c.project_id == ^project_id and c.status in ["interested", "later"])
    |> ColdForge.Markets.within(opts[:market_id], :prospect_id)
    |> select([c], %{
      open: count(c.id),
      due: filter(count(c.id), not is_nil(c.follow_up_on) and c.follow_up_on <= ^today)
    })
    |> Repo.one()
  end

  @doc "Whether a follow-up date has come."
  def due?(%Contact{follow_up_on: nil}), do: false
  def due?(%Contact{status: "done"}), do: false

  def due?(%Contact{follow_up_on: date}),
    do: Date.compare(date, Date.utc_today()) != :gt

  @doc "Up to 8 of the project's people matching `query`, for adding one by hand."
  def search_prospects(project_id, query, opts \\ []) do
    like = "%" <> String.replace(String.trim(query), ~r/[%_\\]/, "") <> "%"

    Prospect
    |> where([p], p.project_id == ^project_id)
    |> where(
      [p],
      ilike(p.company, ^like) or ilike(p.email, ^like) or ilike(p.first_name, ^like) or
        ilike(p.last_name, ^like)
    )
    |> ColdForge.Markets.within(opts[:market_id])
    |> order_by([p], asc: p.company)
    |> limit(8)
    |> Repo.all()
  end

  def get!(id), do: Contact |> Repo.get!(id) |> Repo.preload([:prospect, :reply, :emails])

  @doc "The prospect's contact, or nil."
  def for_prospect(prospect_id), do: Repo.get_by(Contact, prospect_id: prospect_id)

  @doc "The prospect ids among `ids` that are contacts — for marking a list."
  def prospect_ids(ids) when is_list(ids) do
    Contact |> where([c], c.prospect_id in ^ids) |> select([c], c.prospect_id) |> Repo.all()
  end

  @doc "Whether this prospect is an open contact, so cold email leaves them be."
  def open?(%Prospect{id: id}) when is_binary(id) do
    Repo.exists?(
      from c in Contact, where: c.prospect_id == ^id and c.status in ["interested", "later"]
    )
  end

  def open?(_prospect), do: false

  @doc """
  Saves a prospect as a contact, or updates the one already there, and stops
  their active drips. `reply_id:` links the reply they came from.
  """
  def save(%Prospect{} = prospect, attrs \\ %{}, opts \\ []) do
    contact =
      for_prospect(prospect.id) ||
        %Contact{
          project_id: prospect.project_id,
          prospect_id: prospect.id,
          reply_id: opts[:reply_id]
        }

    Repo.transaction(fn ->
      with {:ok, contact} <- contact |> Contact.changeset(attrs) |> Repo.insert_or_update() do
        if contact.status != "done", do: stop_drips(prospect)
        Repo.preload(contact, [:prospect, :reply], force: true)
      else
        {:error, changeset} -> Repo.rollback(changeset)
      end
    end)
  end

  def update(%Contact{} = contact, attrs) do
    with {:ok, contact} <- contact |> Contact.changeset(attrs) |> Repo.update() do
      {:ok, Repo.preload(contact, [:prospect, :reply], force: true)}
    end
  end

  def change(%Contact{} = contact, attrs \\ %{}), do: Contact.changeset(contact, attrs)

  @doc "Takes them off the list. Drips that were stopped stay stopped."
  def remove(%Contact{} = contact), do: Repo.delete(contact)

  defp stop_drips(%Prospect{id: prospect_id}) do
    Enrollment
    |> where([e], e.prospect_id == ^prospect_id and e.status == "active")
    |> Repo.update_all(set: [status: "stopped", stopped_reason: "contact", next_send_at: nil])
  end
end
