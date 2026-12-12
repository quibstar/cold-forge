defmodule ColdForge.CallingTest do
  @moduledoc """
  The call queue and what an outcome does.

  Most of these are about *not* dialling someone: the queue is the only thing
  that decides who gets rung, so every exclusion has to hold here rather than
  in the caller's memory.
  """
  use ColdForge.DataCase, async: true
  use Oban.Testing, repo: ColdForge.Repo

  import ColdForge.OutreachFixtures

  alias ColdForge.{Calling, Outreach}
  alias ColdForge.Workers.SendMessage

  setup do
    project = project_fixture(phone: "(616) 555-0142")
    %{project: project}
  end

  defp callable(project, attrs \\ []) do
    prospect_fixture(project, Keyword.merge([phone: "(616) 555-0100"], attrs))
  end

  describe "the queue" do
    test "offers people with a phone number, never called first", ctx do
      never = callable(ctx.project, first_name: "Never")
      called = callable(ctx.project, first_name: "Called")
      {:ok, _} = Calling.log_call(called, %{"outcome" => "no_answer"})

      queue = Calling.queue(ctx.project.id)

      # A first attempt is worth more than a fifth.
      assert hd(queue).id == never.id
      refute called.id in Enum.map(queue, & &1.id)
    end

    test "pages, and says how many are waiting rather than how many fit on a page",
         ctx do
      for n <- 1..55, do: callable(ctx.project, first_name: "Shop #{n}")

      # The badge used to count the rows on screen, so a list of any length
      # read as 50.
      assert Calling.queue_size(ctx.project.id) == 55
      assert Calling.queue_page_count(ctx.project.id) == 2

      first = Calling.queue(ctx.project.id, page: 1)
      second = Calling.queue(ctx.project.id, page: 2)

      assert length(first) == 50
      assert length(second) == 5

      # Nobody on two pages, and nobody skipped: the whole list is reachable.
      ids = Enum.map(first ++ second, & &1.id)
      assert length(Enum.uniq(ids)) == 55
    end

    test "a page past the end is clamped, not an error", ctx do
      callable(ctx.project, first_name: "Only One")

      assert Calling.queue_page_count(ctx.project.id) == 1
      assert Calling.queue(ctx.project.id, page: 9) == []
      assert Calling.queue(ctx.project.id, page: 0) |> length() == 1
    end

    test "the count honours the same filters as the rows", ctx do
      callable(ctx.project, first_name: "Callable")
      callable(ctx.project, first_name: "Replied", status: "replied")

      assert Calling.queue_size(ctx.project.id) == 1
      assert length(Calling.queue(ctx.project.id)) == 1
    end

    test "offers phone-only prospects, who can never be emailed", ctx do
      {:ok, prospect} =
        Outreach.create_prospect(%{project_id: ctx.project.id, phone: "616-396-5512"})

      assert [%{id: id}] = Calling.queue(ctx.project.id)
      assert id == prospect.id
    end

    test "skips anyone without a phone number", ctx do
      prospect_fixture(ctx.project, phone: nil)
      assert Calling.queue(ctx.project.id) == []
    end

    test "skips people who asked not to be called", ctx do
      prospect = callable(ctx.project)
      {:ok, _} = Calling.log_call(prospect, %{"outcome" => "do_not_call"})

      assert Calling.queue(ctx.project.id) == []
    end

    test "skips people who already replied or unsubscribed", ctx do
      replied = callable(ctx.project)
      unsubscribed = callable(ctx.project)
      {:ok, _} = Outreach.mark_replied(replied)
      {:ok, _} = Outreach.unsubscribe_prospect(unsubscribed)

      assert Calling.queue(ctx.project.id) == []
    end

    test "still calls someone whose email sequence ran out", ctx do
      # Finishing the emails without an answer is exactly who a call is for.
      prospect = callable(ctx.project)
      {:ok, _} = prospect |> Ecto.Changeset.change(status: "completed") |> Repo.update()

      assert [%{id: id}] = Calling.queue(ctx.project.id)
      assert id == prospect.id
    end

    test "drops someone once a call closes it, from the rows and the count", ctx do
      for outcome <- ~w(not_interested wrong_number) do
        {:ok, _} = Calling.log_call(callable(ctx.project), %{"outcome" => outcome})
      end

      waiting = callable(ctx.project)

      assert Enum.map(Calling.queue(ctx.project.id), & &1.id) == [waiting.id]
      assert Calling.queue_size(ctx.project.id) == 1
    end

    test "goes by the last call, not any call", ctx do
      prospect = callable(ctx.project)
      {:ok, first} = Calling.log_call(prospect, %{"outcome" => "wrong_number"})
      {:ok, _} = Calling.log_call(Repo.reload(prospect), %{"outcome" => "no_answer"})

      first
      |> Ecto.Changeset.change(called_at: DateTime.add(first.called_at, -1, :day))
      |> Repo.update!()

      # A number found later and tried again: due when its slot comes round.
      prospect
      |> Repo.reload()
      |> Ecto.Changeset.change(next_call_at: nil)
      |> Repo.update!()

      assert [%{id: id}] = Calling.queue(ctx.project.id)
      assert id == prospect.id
    end

    test "drops someone after the last try the cadence allows", ctx do
      prospect = callable(ctx.project)

      for _ <- 1..5 do
        {:ok, _} = Calling.log_call(Repo.reload(prospect), %{"outcome" => "no_answer"})
      end

      assert Repo.reload(prospect).next_call_at == nil
      assert Calling.queue(ctx.project.id) == []
    end

    test "correcting or deleting a call logged by mistake puts them back", ctx do
      corrected = callable(ctx.project)
      deleted = callable(ctx.project)
      {:ok, call} = Calling.log_call(corrected, %{"outcome" => "not_interested"})
      {:ok, mistake} = Calling.log_call(deleted, %{"outcome" => "wrong_number"})
      assert Calling.queue(ctx.project.id) == []

      {:ok, _} = Calling.update_call(call, %{"outcome" => "no_answer"})
      {:ok, _} = Calling.delete_call(mistake)

      ids = Enum.map(Calling.queue(ctx.project.id), & &1.id)
      assert Enum.sort(ids) == Enum.sort([corrected.id, deleted.id])
    end

    test "keeps a date that was promised, whatever the outcome", ctx do
      prospect = callable(ctx.project)
      yesterday = Date.add(Date.utc_today(), -1)

      {:ok, _} =
        Calling.log_call(prospect, %{"outcome" => "not_interested", "next_call_on" => yesterday})

      assert [%{id: id}] = Calling.queue(ctx.project.id)
      assert id == prospect.id
    end

    test "still offers someone imported as contacted, with no call on file", ctx do
      prospect = callable(ctx.project)
      prospect |> Ecto.Changeset.change(call_attempts: 1) |> Repo.update!()

      assert [%{id: id}] = Calling.queue(ctx.project.id)
      assert id == prospect.id
    end

    test "holds someone back until their next slot comes round", ctx do
      prospect = callable(ctx.project)
      {:ok, _} = Calling.log_call(prospect, %{"outcome" => "no_answer"})

      assert Calling.queue(ctx.project.id) == []
      assert [held] = Calling.scheduled(ctx.project.id)
      assert held.id == prospect.id
      assert DateTime.compare(held.next_call_at, DateTime.utc_now()) == :gt
    end
  end

  describe "a callback somebody asked for" do
    # Puts the prospect's next call in the past, as if the days had gone by.
    defp come_due(prospect) do
      past = DateTime.utc_now() |> DateTime.add(-1, :hour) |> DateTime.truncate(:second)

      prospect
      |> Repo.reload()
      |> Ecto.Changeset.change(next_call_at: past)
      |> Repo.update!()
    end

    defp book(prospect, outcome) do
      on = Date.utc_today() |> Date.add(3) |> Date.to_iso8601()
      {:ok, _} = Calling.log_call(prospect, %{"outcome" => outcome, "next_call_on" => on})
      prospect
    end

    test "is back on the list the day it's due, whichever way the talk went", ctx do
      for outcome <- ~w(connected interested demo_sent) do
        prospect = ctx.project |> callable() |> book(outcome)

        # Held until then, and still off the email side.
        refute prospect.id in Enum.map(Calling.queue(ctx.project.id), & &1.id)
        assert prospect.id in Enum.map(Calling.scheduled(ctx.project.id), & &1.id)
        assert Repo.reload(prospect).status == "replied"

        come_due(prospect)
        assert prospect.id in Enum.map(Calling.queue(ctx.project.id), & &1.id)
      end

      assert Calling.queue_size(ctx.project.id) == 3
    end

    test "keeps coming round when they don't pick up", ctx do
      prospect = ctx.project |> callable() |> book("connected") |> come_due()
      {:ok, _} = Calling.log_call(prospect, %{"outcome" => "no_answer"})
      assert Calling.queue(ctx.project.id) == []

      come_due(prospect)
      assert [%{id: id}] = Calling.queue(ctx.project.id)
      assert id == prospect.id
    end

    test "is finished with once they're reached and no new date is set", ctx do
      prospect = ctx.project |> callable() |> book("connected") |> come_due()
      {:ok, _} = Calling.log_call(prospect, %{"outcome" => "connected"})

      assert Calling.queue(ctx.project.id) == []
    end

    test "doesn't outlive being told no", ctx do
      for outcome <- ~w(not_interested do_not_call wrong_number) do
        prospect = ctx.project |> callable() |> book("interested") |> come_due()
        {:ok, _} = Calling.log_call(prospect, %{"outcome" => outcome})
      end

      assert Calling.queue(ctx.project.id) == []
    end

    test "isn't invented for someone who answered by email", ctx do
      # The retry after a no-answer was the cadence's guess, not their request.
      prospect = callable(ctx.project)
      {:ok, _} = Calling.log_call(prospect, %{"outcome" => "no_answer"})
      {:ok, _} = prospect |> Repo.reload() |> Outreach.mark_replied()
      come_due(prospect)

      assert Calling.queue(ctx.project.id) == []
    end
  end

  describe "the cadence" do
    test "gaps widen with each attempt, then stop", ctx do
      prospect = callable(ctx.project)

      # A fixed reference, because `DateTime.diff/3` in days truncates — two
      # days minus a few microseconds reads as one.
      from = ~U[2026-09-02 12:00:00Z]

      gaps =
        for attempt <- 1..5 do
          case Calling.next_call_at("no_answer", attempt, from) do
            nil -> nil
            at -> DateTime.diff(at, from, :second) |> div(86_400)
          end
        end

      # Day 1, 3, 6, 9, 14 — and nothing after the fifth touch, because a sixth
      # call is not persistence.
      assert [2, 3, 3, 5, nil] = gaps
      _ = prospect
    end

    test "not now is a month, not a few days", ctx do
      from = ~U[2026-09-02 12:00:00Z]
      at = Calling.next_call_at("not_now", 1, from)
      assert DateTime.diff(at, from, :second) |> div(86_400) == 30
      _ = ctx
    end

    test "a closing outcome schedules nothing", ctx do
      for outcome <- ~w(not_interested do_not_call wrong_number connected interested) do
        assert Calling.next_call_at(outcome, 1) == nil
      end

      _ = ctx
    end
  end

  describe "what an outcome does beyond the phone" do
    setup ctx do
      campaign = campaign_fixture(ctx.project)
      step_fixture(campaign, %{"subject" => "One", "body" => "Hi"})
      step_fixture(campaign, %{"subject" => "Two", "body" => "Bump", "delay_days" => 3})
      campaign = Outreach.get_campaign!(campaign.id)

      prospect = callable(ctx.project)
      {:ok, _} = Outreach.send_campaign(campaign, [prospect.id])
      [enrollment] = Outreach.list_enrollments(campaign.id)
      :ok = perform_job(SendMessage, %{enrollment_id: enrollment.id})

      %{prospect: Repo.reload(prospect), enrollment: enrollment}
    end

    test "speaking to someone stops their campaign", ctx do
      {:ok, _} = Calling.log_call(ctx.prospect, %{"outcome" => "connected"})

      # Following a conversation with a cold sequence reads as a machine that
      # was not listening.
      assert Repo.reload(ctx.prospect).status == "replied"
      assert Repo.reload(ctx.enrollment).status == "stopped"
    end

    test "asking not to be called stops the email too", ctx do
      {:ok, _} = Calling.log_call(ctx.prospect, %{"outcome" => "do_not_call"})

      prospect = Repo.reload(ctx.prospect)
      assert prospect.do_not_call
      assert prospect.status == "unsubscribed"
      # The point: answering "stop contacting me" by switching channel is the
      # behaviour that earns spam reports.
      assert Outreach.suppressed?(prospect.email)
      assert Repo.reload(ctx.enrollment).status == "stopped"
    end

    test "a wrong number says nothing about the email address", ctx do
      {:ok, _} = Calling.log_call(ctx.prospect, %{"outcome" => "wrong_number"})

      refute Outreach.suppressed?(ctx.prospect.email)
      assert Repo.reload(ctx.enrollment).status == "active"
    end

    test "a no-answer changes nothing on the email side", ctx do
      {:ok, _} = Calling.log_call(ctx.prospect, %{"outcome" => "no_answer"})

      assert Repo.reload(ctx.prospect).status == "active"
      assert Repo.reload(ctx.enrollment).status == "active"
    end
  end

  describe "history and counts" do
    test "records every attempt, not just the ones that connected", ctx do
      prospect = callable(ctx.project)

      for outcome <- ~w(no_answer no_answer voicemail) do
        {:ok, _} = Calling.log_call(Repo.reload(prospect), %{"outcome" => outcome})
      end

      # Four no-answers before a pickup is the normal shape of this work; a
      # history that hides them makes it look like nothing happened.
      assert length(Calling.list_calls(prospect.id)) == 3
      assert Repo.reload(prospect).call_attempts == 3

      stats = Calling.stats(ctx.project.id)
      assert stats.calls == 3
      assert stats.voicemails == 1
      assert stats.conversations == 0
    end
  end
end
