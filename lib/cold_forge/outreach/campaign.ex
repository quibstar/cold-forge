defmodule ColdForge.Outreach.Campaign do
  @moduledoc """
  A campaign: an ordered set of emails plus the window they're allowed to go
  out in.

  One email with no delay is a blast; several with delays is a drip. That's the
  only difference between them, so there's no `kind` — the steps already say
  which it is.

  The window and daily cap live here rather than on the project because two
  campaigns on the same project may want very different pacing.
  """
  use ColdForge.Schema
  import Ecto.Changeset

  @statuses ~w(draft active paused archived)

  schema "campaigns" do
    field :name, :string
    field :status, :string, default: "draft"
    field :branded, :boolean, default: false
    field :stop_on_answer, :boolean, default: true
    # Values every merge tag in this campaign falls back to when the prospect
    # has none of their own — "everyone here is a roofer".
    field :merge_defaults, :map, default: %{}
    # Form-only: the one-per-line text behind `merge_defaults`.
    field :merge_defaults_text, :string, virtual: true
    field :send_window_start, :integer, default: 8
    field :send_window_end, :integer, default: 17
    field :send_days, {:array, :integer}, default: [1, 2, 3, 4, 5]
    field :daily_cap, :integer, default: 50
    # Warm-up: the cap grows by this much for every day the campaign has
    # already sent on, up to `max_daily_cap`. Zero keeps it flat.
    field :ramp_per_day, :integer, default: 0
    field :max_daily_cap, :integer
    # Sends as this address instead of the project's, so a project can move to
    # a new address one drip at a time while it warms up. Nil uses the
    # project's. It has to be a verified identity at the provider.
    field :from_email, :string
    # Writes a one-line opener from each new person's own website for half of
    # them, as a test against the plain email. See `ColdForge.Openers`.
    field :personal_openers, :boolean, default: false
    # Looks up the owner's name on each new person's website, so the first
    # email can say "Hi John" instead of "Hi there". See `ColdForge.Owners`.
    field :find_owners, :boolean, default: false

    belongs_to :project, ColdForge.Outreach.Project
    # The campaign (in the screens' sense) this sequence belongs to. Optional:
    # a sequence outside every campaign still sends.
    belongs_to :market, ColdForge.Markets.Market
    # Asks Furizzma before each email whether the rescue is there already, and
    # moves it to this campaign if so. Nil doesn't ask. See `ColdForge.Furizzma`.
    belongs_to :already_listed_campaign, __MODULE__
    has_many :steps, ColdForge.Outreach.CampaignStep, preload_order: [asc: :position]
    has_many :enrollments, ColdForge.Outreach.Enrollment

    timestamps(type: :utc_datetime)
  end

  def statuses, do: @statuses

  @doc """
  The address this campaign's mail goes out from: its own if it has one,
  otherwise the project's.
  """
  def sending_address(%__MODULE__{from_email: email}, _project) when email not in [nil, ""],
    do: email

  def sending_address(_campaign, %{from_email: email}), do: email

  @doc false
  def changeset(campaign, attrs) do
    campaign
    |> cast(ColdForge.MergeFields.parse(attrs, "merge_defaults"), [
      :project_id,
      :market_id,
      :name,
      :status,
      :branded,
      :stop_on_answer,
      :merge_defaults,
      :merge_defaults_text,
      :send_window_start,
      :send_window_end,
      :send_days,
      :daily_cap,
      :ramp_per_day,
      :max_daily_cap,
      :from_email,
      :personal_openers,
      :find_owners,
      :already_listed_campaign_id
    ])
    |> trim_change(:from_email)
    |> validate_required([:project_id, :name])
    |> validate_inclusion(:status, @statuses)
    |> validate_number(:send_window_start, greater_than_or_equal_to: 0, less_than_or_equal_to: 23)
    |> validate_number(:send_window_end, greater_than_or_equal_to: 1, less_than_or_equal_to: 24)
    |> validate_number(:daily_cap, greater_than: 0)
    |> validate_number(:ramp_per_day, greater_than_or_equal_to: 0)
    |> validate_ramp_ceiling()
    |> validate_window()
    |> validate_send_days()
    |> validate_format(:from_email, ~r/^[^@,;\s]+@[^@,;\s]+\.[^@,;\s]+$/,
      message: "must be a valid email"
    )
    |> foreign_key_constraint(:project_id)
    |> foreign_key_constraint(:market_id)
    |> foreign_key_constraint(:already_listed_campaign_id)
  end

  # `cast` already turns a blank field into nil, which clears the override;
  # this keeps a pasted address's stray spaces from failing the format check.
  defp trim_change(changeset, field) do
    case get_change(changeset, field) do
      value when is_binary(value) -> put_change(changeset, field, String.trim(value))
      _ -> changeset
    end
  end

  defp validate_ramp_ceiling(changeset) do
    start = get_field(changeset, :daily_cap)
    ceiling = get_field(changeset, :max_daily_cap)

    ramp = get_field(changeset, :ramp_per_day) || 0

    cond do
      ramp > 0 and is_nil(ceiling) ->
        add_error(changeset, :max_daily_cap, "is needed when the cap grows")

      is_integer(start) and is_integer(ceiling) and ceiling < start ->
        add_error(changeset, :max_daily_cap, "can't be below the starting cap")

      true ->
        changeset
    end
  end

  defp validate_window(changeset) do
    start = get_field(changeset, :send_window_start)
    finish = get_field(changeset, :send_window_end)

    if is_integer(start) and is_integer(finish) and finish <= start do
      add_error(changeset, :send_window_end, "must be after the window start")
    else
      changeset
    end
  end

  defp validate_send_days(changeset) do
    validate_change(changeset, :send_days, fn :send_days, days ->
      cond do
        days == [] -> [send_days: "pick at least one day"]
        Enum.all?(days, &(&1 in 1..7)) -> []
        true -> [send_days: "must be ISO day numbers (1 = Monday)"]
      end
    end)
  end
end
