defmodule Oli.Delivery.Settings.InProgressDeadlines do
  @moduledoc """
  Computes deadline changes and repairs auto-submit jobs inside the settings transaction.

  The deadline is when work is due, including grace. The cutoff is when the student
  must stop working. For example, a due date of 11:00 with five minutes of grace and
  no earlier time limit gives a deadline of 11:05. If late submissions are disallowed,
  the cutoff is 11:05 too. Allowing late submissions keeps the 11:05 deadline but
  makes the cutoff `nil` (unbounded). Without a deadline, both values are `nil`.

  At submission, `Settings.was_late?/3` marks the attempt as late only if late submissions
  are allowed and the submission is strictly after the deadline. In this example, submitting
  at 11:05 sets `was_late` to `false` and submitting at 11:10 sets it to `true` when allowed.
  When late submissions are disallowed, `was_late` stays `false` even if the server
  auto-submits at 11:06.
  """

  import Ecto.Query

  alias Oli.Delivery.Attempts.AutoSubmit.Worker
  alias Oli.Delivery.Attempts.Core.ResourceAttempt
  alias Oli.Delivery.Settings
  alias Oli.Delivery.Settings.{AutoSubmitCustodian, StudentException}
  alias Oli.Repo
  alias Phoenix.PubSub

  @fields [:time_limit, :grace_period, :end_date, :late_submit, :scheduling_type]

  @doc "Returns whether the persisted settings require a deadline impact calculation."
  def timing_changed?(before, updated),
    do: Map.take(before, @fields) != Map.take(updated, @fields)

  @doc """
  Computes the proposed changes under the settings lock, before any writes.
  Returning a confirmation request ends the transaction. Confirming starts a fresh
  calculation because attempts may have started or finished while the dialog was open.
  """
  def plan_changes(before, updated, require_confirmation) do
    impacts = if timing_changed?(before, updated), do: impact(before, updated), else: []

    with :ok <- confirm_extension(impacts, require_confirmation), do: {:ok, impacts}
  end

  @doc "Asks for confirmation when the changes would give open attempts more time."
  def confirm_extension(impacts, require_confirmation) do
    extended = Enum.count(impacts, &(&1.change == :extended))

    if require_confirmation and extended > 0,
      do: {:error, {:confirm_extension, extended}},
      else: :ok
  end

  @doc "Repairs jobs for the changes planned in the same transaction and returns their summary."
  def reconcile(section, impacts) do
    impacts
    |> Enum.reject(&correct_job?/1)
    |> Enum.chunk_every(500)
    |> Enum.each(&repair_jobs(&1, section.slug))

    summarize(impacts)
  end

  @doc "Locks active graded attempts in ID order and computes both deadlines in one query."
  def impact(before, updated),
    do: impacts(before.section_id, %{before.resource_id => {before, updated}})

  @doc """
  Computes the impact of the timing changes among `{before, updated}` pairs. Writers lock the
  attempts; a preview passes `lock: false`, since it writes nothing and students would wait.
  """
  def impact_bulk(section_id, pairs, opts \\ []) do
    changes =
      for {before, updated} <- pairs,
          timing_changed?(before, updated),
          into: %{},
          do: {before.resource_id, {before, updated}}

    impacts(section_id, changes, opts)
  end

  @doc """
  Locks attempts across all timing changes in a single ID order. Keep the jobs in
  one stream for batched writes, but count their impact separately for each audit event.
  `check` receives the impacts before any job is repaired and can refuse them.
  """
  def reconcile_bulk(section, pairs, check \\ fn _impacts -> :ok end) do
    impacts = impact_bulk(section.id, pairs)

    with :ok <- check.(impacts) do
      counts =
        impacts
        |> Enum.group_by(& &1.resource_id)
        |> Map.new(fn {id, rows} -> {id, counts(rows)} end)

      {:ok, reconcile(section, impacts), counts}
    end
  end

  @doc """
  Reconciles only students whose timing overrides changed. The caller holds the
  resource lock and has already written the exceptions, so the join sees the new
  values. The old values (including nil for a creation) come from the locked rows.
  `check` receives the impacts before any job is repaired and can refuse them.
  """
  def reconcile_exceptions(section, resource, previous, check \\ fn _impacts -> :ok end) do
    id = resource.resource_id
    impacts = impacts(section.id, %{id => {resource, resource}}, previous: previous)

    with :ok <- check.(impacts) do
      {:ok, reconcile(section, impacts), Map.new(impacts, &{&1.user_id, effect(&1)})}
    end
  end

  @doc """
  Audit details for one assessment whose timing changed: how many open attempts
  had their cutoff extended, shortened or left unchanged. Missing counts are zero.
  """
  def audit_details(counts) do
    %{extended: extended, shortened: shortened, unchanged: unchanged} =
      Map.merge(empty_counts(), counts || %{})

    %{
      "in_progress_attempts" => %{
        "extended" => extended,
        "shortened" => shortened,
        "unchanged" => unchanged
      }
    }
  end

  @doc """
  Adds `minutes` to every open graded attempt of the locked section resource, as
  "Extend time" does after a power outage. Locks the attempts in ID order, stores the
  accumulated extension, repairs their jobs and returns the summary to broadcast after
  commit. An attempt whose cutoff passed before its auto-submit ran gets the time back.
  """
  def extend(section, section_resource, minutes) do
    now = DateTime.utc_now()

    impacts =
      section.id
      |> impacts(%{section_resource.resource_id => {section_resource, section_resource}},
        extension: minutes
      )
      |> Enum.filter(&countdown?(&1.previous, now))

    ids = Enum.map(impacts, & &1.attempt.id)

    from(a in ResourceAttempt,
      where: a.id in ^ids,
      update: [inc: [extended_minutes: ^minutes]]
    )
    |> Repo.update_all([])

    reconcile(section, impacts)
  end

  # Minutes only help an attempt with a countdown: a deadline still ahead or, when late work
  # is not allowed, one that just passed and was not submitted yet. Keep in step with
  # `AssessmentSettings.in_progress_summaries/2`, which decides who is offered the action.
  defp countdown?(%{deadline: nil}, _now), do: false
  defp countdown?(%{auto_submit: true}, _now), do: true
  defp countdown?(%{deadline: deadline}, now), do: DateTime.compare(deadline, now) == :gt

  defp impacts(section_id, changes, opts \\ [])
  defp impacts(_, changes, _) when map_size(changes) == 0, do: []

  defp impacts(section_id, changes, opts) do
    previous = Keyword.get(opts, :previous)
    extension = Keyword.get(opts, :extension, 0)
    ids = Map.keys(changes)
    worker = Oban.Worker.to_string(Worker)

    students =
      case previous do
        nil -> true
        rows -> dynamic([_attempt, access], access.user_id in ^Map.keys(rows))
      end

    from(a in ResourceAttempt,
      join: access in assoc(a, :resource_access),
      join: rev in assoc(a, :revision),
      left_join: ex in StudentException,
      on:
        ex.section_id == access.section_id and ex.resource_id == access.resource_id and
          ex.user_id == access.user_id,
      left_join: job in Oban.Job,
      on:
        job.id == a.auto_submit_job_id and job.worker == ^worker and
          fragment("?->>'attempt_guid'", job.args) == a.attempt_guid,
      where:
        access.section_id == ^section_id and access.resource_id in ^ids and
          a.lifecycle_state == :active and rev.graded,
      where: ^students,
      order_by: a.id,
      select:
        {access.resource_id, access.user_id,
         struct(a, [:id, :attempt_guid, :inserted_at, :auto_submit_job_id, :extended_minutes]),
         struct(rev, [:resource_id, :max_attempts, :explanation_strategy, :collab_space_config]),
         ex, struct(job, [:id, :state, :scheduled_at, :args])}
    )
    |> lock_attempts(Keyword.get(opts, :lock, true))
    |> Repo.all()
    |> Enum.map(fn {id, user_id, attempt, revision, exception, job} ->
      {before, updated} = Map.fetch!(changes, id)

      old_exception =
        case previous do
          nil -> exception
          rows -> Map.fetch!(rows, user_id)
        end

      extended = %{attempt | extended_minutes: attempt.extended_minutes + extension}

      old = deadline(attempt, Settings.combine(revision, before, old_exception))
      new = deadline(extended, Settings.combine(revision, updated, exception))

      %{
        resource_id: id,
        user_id: user_id,
        attempt: attempt,
        job: job,
        previous: old,
        current: new,
        change: change(old, new)
      }
    end)
  end

  defp lock_attempts(query, false), do: query

  defp lock_attempts(query, true),
    do: lock(query, [a], fragment("FOR NO KEY UPDATE OF ?", a))

  @doc """
  Checks the mandatory cutoff, including grace. Routing may use this as a hint,
  but finalization must repeat the check with fresh settings under the attempt lock.
  """
  def check_expiry(attempt, settings) do
    timing = deadline(attempt, settings)
    now = DateTime.utc_now()

    case timing.cutoff && DateTime.compare(now, timing.cutoff) do
      order when order in [:eq, :gt] -> {:expired, timing.cutoff}
      _ -> {:continue, timing, now}
    end
  end

  @doc """
  Returns the timing a page shows for an open attempt (deadline, auto-submit policy,
  cutoff, time limit and grace), computed from the current settings and the
  student's exception.
  """
  def current_timing(attempt), do: deadline(attempt, Settings.get_combined_settings(attempt))

  defp deadline(attempt, settings) do
    effective = Settings.determine_effective_deadline(attempt, settings)
    auto_submit = settings.late_submit == :disallow

    # The time limit and grace choose how the page timer displays the same deadline,
    # so a change to either notifies the browser even when the cutoff stays put.
    %{
      deadline: effective,
      auto_submit: auto_submit,
      cutoff: if(auto_submit, do: effective),
      time_limit: settings.time_limit || 0,
      grace_period: settings.grace_period || 0
    }
  end

  # Late submissions leave no cutoff to compare, but a later or removed deadline still gives the
  # student more time. One that stays in the past does not: an attempt nobody submitted stays
  # open long after its student left.
  defp change(%{cutoff: nil, deadline: old}, %{cutoff: nil, deadline: new}) do
    now = DateTime.utc_now()

    cond do
      is_nil(old) -> :unchanged
      is_nil(new) and DateTime.compare(old, now) == :gt -> :extended
      is_nil(new) -> :unchanged
      DateTime.compare(new, old) == :gt and DateTime.compare(new, now) == :gt -> :extended
      true -> :unchanged
    end
  end

  defp change(old, new), do: compare(old.cutoff, new.cutoff)

  defp compare(nil, nil), do: :unchanged
  defp compare(nil, _), do: :shortened
  defp compare(_, nil), do: :extended

  defp compare(old, new) do
    case DateTime.compare(old, new) do
      :lt -> :extended
      :gt -> :shortened
      :eq -> :unchanged
    end
  end

  defp correct_job?(%{current: %{cutoff: nil}, attempt: attempt}),
    do: is_nil(attempt.auto_submit_job_id)

  defp correct_job?(%{job: %{state: "scheduled", scheduled_at: scheduled}, current: current}) do
    DateTime.compare(scheduled, Worker.add_slack(current.cutoff)) == :eq
  end

  defp correct_job?(_), do: false

  defp repair_jobs(impacts, slug) do
    ids = for %{job: %{id: id}} <- impacts, do: id
    {:ok, _} = Oban.cancel_all_jobs(from j in Oban.Job, where: j.id in ^ids)

    jobs =
      for %{attempt: attempt, current: %{cutoff: cutoff}, job: job} <- impacts, cutoff != nil do
        args = %{
          "attempt_guid" => attempt.attempt_guid,
          "section_slug" => slug,
          "datashop_session_id" => job && job.args["datashop_session_id"]
        }

        Worker.new(args, scheduled_at: Worker.add_slack(cutoff))
      end

    by_guid = Map.new(Oban.insert_all(jobs), &{&1.args["attempt_guid"], &1.id})

    impacts
    |> Enum.map(fn %{attempt: attempt, current: current} ->
      {attempt.id, current.cutoff && Map.fetch!(by_guid, attempt.attempt_guid)}
    end)
    |> AutoSubmitCustodian.link_jobs()
  end

  defp counts(impacts), do: Map.merge(empty_counts(), Enum.frequencies_by(impacts, & &1.change))

  defp empty_counts, do: %{extended: 0, shortened: 0, unchanged: 0}

  # Already computed by the impact query, so auditing one student needs no extra read.
  defp effect(impact),
    do: %{
      change: impact.change,
      previous_cutoff: impact.previous.cutoff,
      cutoff: impact.current.cutoff
    }

  defp summarize(impacts) do
    attempts =
      Enum.map(impacts, fn impact ->
        Map.merge(impact.current, %{
          attempt_guid: impact.attempt.attempt_guid,
          change: impact.change,
          notify: impact.previous != impact.current
        })
      end)

    # Allocate after locking attempts so versions follow write order across BEAM nodes.
    version =
      if Enum.any?(attempts, & &1.notify) do
        %{rows: [[version]]} = Repo.query!("SELECT nextval('attempt_deadline_version')")
        version
      end

    Map.merge(counts(impacts), %{attempts: attempts, version: version})
  end

  @doc "Subscribes to committed deadline changes for one attempt."
  def subscribe(guid), do: PubSub.subscribe(Oli.PubSub, "attempt_deadline:#{guid}")

  @doc "Publishes display deadline and auto-submit policy after the settings commit."
  def broadcast(summary) do
    for %{notify: true, attempt_guid: guid} = attempt <- summary.attempts do
      payload = %{
        attempt_guid: guid,
        deadline: attempt.deadline,
        auto_submit: attempt.auto_submit,
        time_limit: attempt.time_limit,
        grace_period: attempt.grace_period,
        version: summary.version
      }

      PubSub.broadcast(Oli.PubSub, "attempt_deadline:#{guid}", {:deadline_changed, payload})
    end

    :ok
  end
end
