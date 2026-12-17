defmodule Oli.Delivery.RosterSync.Worker do
  @moduledoc "Durable retrieval and application of reviewed roster changes."
  use Oban.Worker, queue: :roster_sync, max_attempts: 4
  require Logger
  import Ecto.Query
  alias Oli.Delivery.RosterSync, as: Sync
  alias Oli.Delivery.RosterSync.Store
  alias Oli.Lti.NRPS.{Client, Transport}
  alias Oli.Repo

  @impl true
  def perform(%Oban.Job{args: %{"id" => id, "section_id" => section_id} = args} = job) do
    case claim(section_id, id, args) do
      {:ok, {run, section}} ->
        Sync.notify(run)

        queued =
          if job.scheduled_at,
            do: DateTime.diff(DateTime.utc_now(), job.scheduled_at, :millisecond),
            else: 0

        :telemetry.execute([:oli, :roster_sync, :claim], %{queue_ms: max(queued, 0)}, %{
          step: run.step
        })

        Appsignal.add_distribution_value("oli.roster_sync.queue_ms", max(queued, 0), %{
          step: to_string(run.step)
        })

        started = System.monotonic_time(:millisecond)
        result = execute(section, run)
        duration = System.monotonic_time(:millisecond) - started

        :telemetry.execute([:oli, :roster_sync, :worker], %{duration_ms: duration}, %{
          step: run.step,
          outcome: elem(result, 0)
        })

        Appsignal.add_distribution_value("oli.roster_sync.worker_ms", duration, %{
          step: to_string(run.step)
        })

        finish(result, run, job)

      {:ok, :obsolete} ->
        :ok

      {:error, reason} ->
        {:error, reason}
    end
  end

  # Postgrex exceptions can contain bound member data. Persist a bounded class
  # after rollback so neither job diagnostics nor instructor results expose it.
  defp execute(section, run) do
    case run.step do
      :retrieve -> retrieve(section, run)
      :apply -> apply_preview(run)
    end
  rescue
    error in Postgrex.Error ->
      case error.postgres do
        %{code: code}
        when code in [:deadlock_detected, :serialization_failure, :lock_not_available] ->
          {:error, :database_busy}

        _ ->
          {:error, :database_failure}
      end

    DBConnection.ConnectionError ->
      {:error, :database_busy}

    error ->
      # Keep a support breadcrumb without logging request bodies or exception messages.
      Logger.error("Roster sync worker failed", run_id: run.id, error_class: error.__struct__)
      {:error, :internal_failure}
  end

  defp claim(section_id, id, args) do
    Repo.transact(fn ->
      # All sections are locked before their runs, including confirm and apply.
      section =
        Repo.one(
          from s in Oli.Delivery.Sections.Section, where: s.id == ^section_id, lock: "FOR UPDATE"
        )

      with {:ok, run} <- Sync.find_run(section_id, id, true),
           true <-
             run.status == :queued and run.job_generation == Map.get(args, "generation", 0) and
               to_string(run.step) == args["step"] and
               run.preview_ref == args["ref"] do
        section = Repo.preload(section, lti_1p3_deployment: :registration)

        run =
          Sync.update!(run,
            status: :running,
            fence: run.fence + 1,
            attempt: run.attempt + if(run.step == :retrieve, do: 1, else: 0),
            started_at: run.started_at || DateTime.utc_now(),
            retry_at: nil
          )

        if run.step == :retrieve do
          clear_members(id)

          {:ok,
           {Sync.update!(run,
              pages: 0,
              retrieved: 0,
              counts: %{},
              version: section.roster_version
            ), section}}
        else
          {:ok, {run, section}}
        end
      else
        _ -> {:ok, :obsolete}
      end
    end)
  end

  defp retrieve(section, run) do
    with {:ok, _} <-
           Sync.authorized(Sync.actor(run.requester), section.id, false, :request_roster_sync),
         :ok <- same_binding(section, run),
         :ok <-
           Client.retrieve(
             section,
             &stage(run, &1),
             Application.get_env(:oli, :nrps_transport, Transport)
           ) do
      in_section(run, fn section, locked ->
        with :ok <- same_binding(section, locked),
             true <- section.roster_version == locked.version,
             {:ok, plan} <- Store.plan(section, locked) do
          expiry = DateTime.add(DateTime.utc_now(), 900)
          ref = Sync.preview_ref(section, locked, plan, expiry)

          counts =
            Map.merge(plan.counts, %{
              "raw_memberships" => locked.counts["raw_memberships"],
              "duplicates" => locked.counts["raw_memberships"] - locked.retrieved
            })

          case plan.changes do
            [] ->
              complete(locked, counts)

            _ ->
              Store.stage_preview(locked, ref, plan.changes)

              {:ok,
               Sync.update!(locked,
                 step: :preview,
                 status: :awaiting_confirmation,
                 counts: counts,
                 expires_at: expiry,
                 preview_ref: ref,
                 reason: plan.reason
               )}
          end
        else
          false -> {:error, :stale_preview}
          error -> error
        end
      end)
    end
  end

  defp stage(run, rows) do
    result =
      Repo.transact(fn ->
        with {:ok, locked} <- Sync.find_run(run.section_id, run.id, true),
             :ok <- fence(run, locked),
             {:ok, count} <- Store.stage(run.id, rows) do
          raw = Map.get(locked.counts, "raw_memberships", 0) + length(rows)

          {:ok,
           Sync.update!(locked,
             pages: locked.pages + 1,
             retrieved: locked.retrieved + count,
             counts: %{"raw_memberships" => raw}
           )}
        end
      end)

    case result do
      {:ok, updated} ->
        Sync.notify(updated)
        :ok

      error ->
        error
    end
  end

  defp apply_preview(run) do
    in_section(run, fn section, locked ->
      reviewer = Sync.actor(locked.approver)

      with {:ok, _} <- Sync.authorized(reviewer, section.id, false, :approve_roster_sync),
           :ok <- Sync.current_preview(section, locked),
           :ok <- Sync.reviewer(reviewer, section, locked),
           {:ok, plan} <- Store.plan(section, locked),
           true <-
             Sync.preview_ref(section, locked, plan, locked.expires_at) == locked.preview_ref do
        :ok = Oli.Lti.LmsIdentity.pin_authority(section)
        Store.apply!(section, locked, plan.changes)
        context = Oli.Auditing.Context.for_actor(reviewer, source: :job)

        :ok =
          Oli.Delivery.Sections.Audited.record_roster_sync(
            context,
            :roster_sync_applied,
            section,
            locked.id
          )

        {:ok, result} = complete(locked, locked.counts)

        changed_users =
          for row <- plan.changes,
              row.before,
              row.before["status"] != row.after["status"] or
                row.before["roles"] != row.after["roles"],
              into: MapSet.new(),
              do: row.user_id

        {:ok, {result, changed_users}}
      else
        false -> {:error, :stale_preview}
        error -> error
      end
    end)
  end

  defp in_section(run, fun) do
    Repo.transact(
      fn ->
        with {:ok, section} <-
               Sync.authorized(
                 Sync.actor(run.requester),
                 run.section_id,
                 true,
                 :request_roster_sync
               ),
             {:ok, locked} <- Sync.find_run(run.section_id, run.id, true),
             :ok <- fence(run, locked) do
          fun.(section, locked)
        end
      end,
      timeout: 60_000
    )
  end

  defp same_binding(section, run) do
    with :ok <- Sync.scope(section) do
      if Sync.scope_fingerprint(section) == run.binding, do: :ok, else: {:error, :scope_changed}
    end
  end

  defp fence(run, locked) do
    if locked.status == :running and locked.step == run.step and locked.fence == run.fence and
         run.preview_ref == locked.preview_ref, do: :ok, else: {:error, :obsolete}
  end

  defp complete(run, counts) do
    clear_members(run.id)
    {:ok, Sync.update!(run, status: :completed, counts: counts, finished_at: DateTime.utc_now())}
  end

  defp finish({:ok, {run, changed_users}}, claimed, job) do
    if MapSet.size(changed_users) > 0 do
      Phoenix.PubSub.broadcast(
        Oli.PubSub,
        "roster_access:#{run.section_id}",
        {:roster_access_changed, changed_users}
      )
    end

    finish({:ok, run}, claimed, job)
  end

  defp finish({:ok, run}, _, _) do
    Sync.notify(run)
    record_outcome(run)
    :ok
  end

  defp finish({:error, :obsolete}, _, _), do: :ok

  defp finish({:error, reason}, run, job) do
    delay =
      case reason do
        {:retry, seconds} ->
          max(seconds, :rand.uniform(2 ** min(job.attempt, 4)))

        error when error in [:communication, :database_busy] ->
          :rand.uniform(2 ** min(job.attempt, 4))

        _ ->
          nil
      end

    result =
      Repo.transact(fn ->
        with {:ok, locked} <- Sync.find_run(run.section_id, run.id, true),
             :ok <- fence(run, locked) do
          cond do
            reason == :stale_preview and locked.attempt < 4 ->
              {:ok, {Sync.refresh!(locked), :ok}}

            delay && delay <= 300 && locked.attempt < 4 && job.attempt < 4 &&
                DateTime.diff(DateTime.utc_now(), run.started_at) + delay < 600 ->
              updated =
                Sync.update!(locked,
                  status: :queued,
                  retry_at: DateTime.add(DateTime.utc_now(), delay)
                )

              {:ok, {updated, {:snooze, delay}}}

            true ->
              reason = if is_atom(reason), do: Atom.to_string(reason), else: "communication"
              {:ok, {fail!(locked, reason), :ok}}
          end
        end
      end)

    case result do
      {:ok, {updated, action}} ->
        Sync.notify(updated)
        record_outcome(updated)

        if updated.status == :failed,
          do: Logger.warning("Roster sync failed", run_id: updated.id, reason: updated.reason)

        action

      {:error, :obsolete} ->
        :ok

      error ->
        error
    end
  end

  defp record_outcome(run) do
    tags = %{
      step: to_string(run.step),
      status: to_string(run.status),
      reason: run.reason || "none"
    }

    :telemetry.execute(
      [:oli, :roster_sync, :outcome],
      %{count: 1, attempts: run.attempt, retrieved: run.retrieved},
      tags
    )

    Appsignal.increment_counter("oli.roster_sync.outcome", 1, tags)
  end

  @doc false
  def fail!(run, reason) do
    clear_members(run.id)

    Sync.update!(run,
      status: :failed,
      counts: %{},
      reason: reason,
      finished_at: DateTime.utc_now()
    )
  end

  defp clear_members(id) do
    Repo.delete_all(from p in "roster_sync_preview_rows", where: p.run_id == ^id)
    Repo.delete_all(from m in "roster_sync_members", where: m.run_id == ^id)
  end
end
