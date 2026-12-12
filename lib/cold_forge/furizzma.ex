defmodule ColdForge.Furizzma do
  @moduledoc """
  Keeps the sign-up pitch from rescues that are on Furizzma already.

  Furizzma brings rescues' pets in from RescueGroups.org every day, so a
  rescue in a shelter drip may turn up there between one email and the next.
  Signing up as the drip suggests would list its animals twice.

  A campaign with an `already_listed_campaign_id` asks Furizzma right before
  each of its emails (`before_send/1`, from `ColdForge.Workers.SendMessage`).
  Someone who's there leaves the drip and joins that other campaign, whose
  email links their page as `{{furizzma_page}}`.
  """
  require Logger

  alias ColdForge.Outreach
  alias ColdForge.Outreach.{Campaign, Enrollment, Prospect}
  alias ColdForge.Repo

  @url "https://furizzma.com"
  @tracking "utm_source=cold_email&utm_medium=email&utm_campaign=shelters-on-furizzma"

  @doc """
  What to do with an enrollment whose next email is due (its prospect and
  campaign loaded):

    * `:send`, they're not on Furizzma, or the campaign doesn't ask
    * `:moved`, they are: this drip is stopped and the other campaign has them
    * `:hold`, Furizzma didn't answer. Nothing is sent or changed, and the
      scheduler tries again at its next look: a late email costs less than
      the wrong one.
  """
  def before_send(%Enrollment{campaign: %Campaign{already_listed_campaign_id: nil}}), do: :send

  def before_send(%Enrollment{} = enrollment) do
    case lookup(enrollment.prospect, enrollment.campaign) do
      {:ok, nil} ->
        :send

      {:ok, url} ->
        move(enrollment, url)
        :moved

      {:error, reason} ->
        Logger.warning("furizzma lookup failed, holding #{enrollment.id}: #{inspect(reason)}")
        :hold
    end
  end

  @doc "The prospect's page on Furizzma: `{:ok, url}`, `{:ok, nil}` when they have none."
  def lookup(%Prospect{} = prospect, %Campaign{} = campaign) do
    body = %{
      name: prospect.company,
      website: prospect.website,
      phone_number: prospect.phone,
      state: state(prospect, campaign)
    }

    [
      method: :post,
      url: @url <> "/api/rescues/lookup",
      json: body,
      retry: false,
      receive_timeout: 15_000
    ]
    |> Keyword.merge(Application.get_env(:cold_forge, :furizzma_req_options, []))
    |> Req.request()
    |> case do
      {:ok, %{status: 200, body: %{"data" => nil}}} -> {:ok, nil}
      {:ok, %{status: 200, body: %{"data" => %{"url" => "https://" <> _ = url}}}} -> {:ok, url}
      {:ok, %{status: status}} -> {:error, {:http, status}}
      {:error, reason} -> {:error, reason}
    end
  end

  # Their own when it's known, else the state the drip is for.
  defp state(prospect, campaign) do
    Enum.find_value([prospect.custom_fields, campaign.merge_defaults], fn fields ->
      case (fields || %{})["state"] do
        state when is_binary(state) and state != "" -> state
        _ -> nil
      end
    end)
  end

  defp move(%Enrollment{} = enrollment, url) do
    other = Outreach.get_campaign!(enrollment.campaign.already_listed_campaign_id)

    {:ok, _} =
      Repo.transaction(fn ->
        prospect =
          enrollment.prospect
          |> Ecto.Changeset.change(
            custom_fields:
              Map.put(
                enrollment.prospect.custom_fields || %{},
                "furizzma_page",
                "#{url}?#{@tracking}"
              )
          )
          |> Repo.update!()

        # Joined before this drip stops, so they stay "active" throughout. If
        # they can't join (a contact, say), the pitch still stops.
        unless Repo.get_by(Enrollment, campaign_id: other.id, prospect_id: prospect.id) do
          Outreach.enroll_prospect(other, prospect)
        end

        {:ok, _} = Outreach.stop_enrollment(enrollment, "on_furizzma")
      end)
  end
end
