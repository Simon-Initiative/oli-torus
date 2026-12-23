defmodule Oli.Delivery.Settings.Audited.AssessmentSettings do
  @moduledoc false
  # Section-level settings of assessments: one setting from the settings table, and the bulk
  # apply that copies one assessment's settings to the others.
  #
  # Moved here:
  #   * the write of `Oli.Delivery.Settings.AssessmentSettings.update/5` (its Multi, with the
  #     auto-submit adjustment), whose validation stays there as `prepare_update/5`; the
  #     `settings_changes` history rows it wrote are replaced by the event;
  #   * the bulk apply of `OliWeb.Sections.AssessmentSettings.SettingsTable`
  #     (`"confirm_bulk_apply"`), which ran three updates and a history insert without a
  #     transaction.
  #
  # Each assessment that changed records one `assessment_settings_changed` with the persisted
  # fields that changed; the before-state is the locked section resource row.

  import Ecto.Query, only: [from: 2]

  alias Ecto.Multi
  alias Oli.Auditing.{Changes, Command, Context}
  alias Oli.Delivery.Sections.{Section, SectionResource, SectionResourceDepot}
  alias Oli.Delivery.Settings
  alias Oli.Delivery.Settings.AssessmentSettings
  alias Oli.Delivery.Settings.InProgressDeadlines
  alias Oli.Delivery.Settings.TimeReductionGuard
  alias Oli.Delivery.Settings.Audited.Support
  alias Oli.Delivery.DepotCoordinator
  alias Oli.Publishing.DeliveryResolver

  # One setting

  @doc "Updates one assessment, reconciling open attempts before publishing committed changes."
  def update(%Context{} = context, %Section{} = section, resource_id, attrs, opts) do
    with {:ok, actor} <- Support.actor(context),
         {:ok, assessment, changes} <-
           AssessmentSettings.prepare_update(section, actor, resource_id, attrs, opts),
         {:ok, {section_resource, summary}} <-
           write(context, section, assessment, changes, Map.get(opts, :confirm_extensions, false)) do
      SectionResourceDepot.update_section_resource(section_resource)
      InProgressDeadlines.broadcast(summary)

      {:ok,
       %{
         assessment:
           AssessmentSettings.refresh_assessment(section, resource_id, assessment, changes),
         deadline_impact: summary,
         applied_changes: changes
       }}
    end
  end

  defp write(context, section, assessment, changes, require_confirmation) do
    resource_id = assessment.resource_id

    Command.run(:result, fn multi ->
      multi
      |> Multi.run(:before, fn _repo, _changes -> lock(section.id, [resource_id]) end)
      |> Multi.run(:plan, fn _repo, %{before: [before]} ->
        changeset = SectionResource.changeset(before, changes)

        with {:ok, proposed} <- Ecto.Changeset.apply_action(changeset, :update),
             {:ok, impacts} <- InProgressDeadlines.plan_changes(before, proposed, false),
             # Time reduction guard: refused before asking to confirm any extension
             :ok <- TimeReductionGuard.check(impacts),
             :ok <- InProgressDeadlines.confirm_extension(impacts, require_confirmation) do
          {:ok, {changeset, impacts}}
        end
      end)
      |> Multi.update(:section_resource, fn %{plan: {changeset, _}} -> changeset end)
      |> Multi.run(:result, fn _repo, %{plan: {_, impacts}, section_resource: updated} ->
        summary = InProgressDeadlines.reconcile(section, impacts)
        {:ok, {updated, summary}}
      end)
      |> Multi.run(:event, fn _repo, %{before: [before], result: {updated, summary}} ->
        record(context, section, [{before, updated}], %{updated.resource_id => summary})
      end)
    end)
  end

  # Extend time

  @doc """
  Adds `minutes` to the open attempts of one assessment, records the extension and
  broadcasts the new deadlines after commit. Returns how many attempts were extended.
  """
  def extend_time(%Context{} = context, %Section{} = section, resource_id, minutes) do
    with {:ok, {count, summary}} <- extend_write(context, section, resource_id, minutes) do
      InProgressDeadlines.broadcast(summary)
      {:ok, count}
    end
  end

  defp extend_write(context, section, resource_id, minutes) do
    Command.run(:result, fn multi ->
      multi
      # The settings row first, as the other settings writers lock it before the attempts
      |> Multi.run(:before, fn _repo, _changes -> lock(section.id, [resource_id]) end)
      |> Multi.run(:result, fn _repo, %{before: [section_resource]} ->
        summary = InProgressDeadlines.extend(section, section_resource, minutes)
        {:ok, {length(summary.attempts), summary}}
      end)
      |> Multi.run(:event, fn _repo, %{result: {count, summary}} ->
        record_extension(context, section, resource_id, minutes, count, summary)
      end)
    end)
  end

  # Nothing was extended when no student had the assessment open at confirm time.
  defp record_extension(_context, _section, _resource_id, _minutes, 0, _summary),
    do: {:ok, nil}

  defp record_extension(context, section, resource_id, minutes, _count, summary) do
    proposal = %{
      event_type: :in_progress_time_extended,
      entity: {:resource, resource_id, nil},
      scope: %{section_id: section.id, resource_id: resource_id},
      event_key: "assessment:#{resource_id}:time_extended",
      details:
        summary
        |> Map.take([:extended, :shortened, :unchanged])
        |> InProgressDeadlines.audit_details()
        |> Map.put("minutes", minutes)
    }

    case Support.record_many(context, [proposal]) do
      :ok -> {:ok, nil}
      error -> error
    end
  end

  # Bulk apply

  @doc """
  Copies settings and reconciles target jobs atomically, then broadcasts committed deadlines.
  Returns the skipped assessments too when their time settings would take time away.
  """
  def bulk_apply(%Context{} = context, %Section{} = section, base_resource_id) do
    assessments = graded_pages(section)

    with {:ok, base} <- find_base(assessments, base_resource_id),
         {:ok, {changed, summary, skipped}} <- bulk_write(context, section, base, assessments) do
      section.id
      |> section_resources(Enum.map(assessments, & &1.resource_id))
      |> then(&DepotCoordinator.update_all(SectionResourceDepot.depot_desc(), &1))

      InProgressDeadlines.broadcast(summary)

      case skipped do
        [] -> {:ok, changed}
        skipped -> {:ok, changed, skipped}
      end
    end
  end

  @doc "What a bulk apply would do to open attempts, without writing anything."
  def preview_bulk_apply(%Section{} = section, base_resource_id) do
    assessments = graded_pages(section)

    with {:ok, base} <- find_base(assessments, base_resource_id) do
      target_ids = for a <- assessments, a.resource_id != base.resource_id, do: a.resource_id
      rows = section_resources(section.id, target_ids)
      impacts = time_impacts(section.id, base, rows, lock: false)
      skipped = TimeReductionGuard.conflicts(impacts)
      skipped_ids = MapSet.new(skipped, & &1.resource_id)

      extended =
        impacts
        |> Enum.filter(&(&1.change == :extended and &1.resource_id not in skipped_ids))
        |> Enum.group_by(& &1.resource_id, & &1.user_id)
        |> Enum.map(fn {id, user_ids} -> %{resource_id: id, user_ids: Enum.uniq(user_ids)} end)

      {:ok,
       %{
         extended: extended,
         skipped: skipped,
         scoring_locked: scoring_locked(section.id, base, assessments)
       }}
    end
  end

  # The basic assessments whose scoring mode would change but no longer can
  defp scoring_locked(section_id, base, assessments) do
    ids =
      for a <- assessments,
          a.resource_id != base.resource_id,
          not a.is_adaptive,
          a.batch_scoring != base.batch_scoring,
          do: a.resource_id

    started = AssessmentSettings.student_started_resource_ids(section_id, ids)
    Enum.filter(ids, &MapSet.member?(started, &1))
  end

  # The impact of giving `rows` the time settings of `base`, the same for preview and write
  defp time_impacts(section_id, base, rows, opts \\ []) do
    pairs = Enum.map(rows, &{&1, struct(&1, time_settings(base))})
    InProgressDeadlines.impact_bulk(section_id, pairs, opts)
  end

  # The settings of every graded page of the section, and whether it is adaptive: what the bulk
  # apply needs, without the names, containers, exceptions, and started pages that the settings
  # table loads (pages started by students are read inside the transaction).
  defp graded_pages(section) do
    section.slug
    |> DeliveryResolver.graded_pages_revisions_and_section_resources()
    |> Enum.map(fn {revision, section_resource} ->
      revision
      |> Settings.combine(section_resource, nil)
      |> Map.from_struct()
      |> Map.merge(%{
        is_adaptive: Map.get(revision.content || %{}, "advancedDelivery") == true,
        password: section_resource.password
      })
    end)
  end

  defp find_base(assessments, base_resource_id) do
    case Enum.find(assessments, &(&1.resource_id == base_resource_id)) do
      nil -> {:error, :not_found}
      base -> {:ok, base}
    end
  end

  # Writes what the settings table wrote: the common settings on every other graded page, the
  # replacement strategy on the basic (non-adaptive) ones, and the scoring mode on the basic
  # ones no student has started.
  defp bulk_write(context, section, base, assessments) do
    targets = Enum.reject(assessments, &(&1.resource_id == base.resource_id))
    target_ids = Enum.map(targets, & &1.resource_id)
    basic_ids = targets |> Enum.reject(& &1.is_adaptive) |> Enum.map(& &1.resource_id)

    Command.run(:changed, fn multi ->
      multi
      # The section first, as the schedule, remix, and publication update lock it before its
      # resources, so these writers of the same rows cannot deadlock
      |> Multi.run(:section, fn repo, _changes -> lock_section(repo, section.id) end)
      |> Multi.run(:before, fn _repo, _changes -> lock(section.id, target_ids) end)
      |> Multi.run(:started, fn _repo, _changes ->
        {:ok, AssessmentSettings.student_started_resource_ids(section.id, basic_ids)}
      end)
      # Time reduction guard: assessments keeping their time settings
      |> Multi.run(:skipped, fn _repo, %{before: before} ->
        {:ok, TimeReductionGuard.conflicts(time_impacts(section.id, base, before))}
      end)
      |> Multi.run(:written, fn repo, %{started: started, skipped: skipped} ->
        unstarted_ids = Enum.reject(basic_ids, &MapSet.member?(started, &1))
        timed_ids = target_ids -- Enum.map(skipped, & &1.resource_id)
        :ok = bulk_update(repo, section, base, target_ids, basic_ids, unstarted_ids)
        {:ok, update_targets(repo, section, timed_ids, Map.to_list(time_settings(base)))}
      end)
      |> Multi.run(:after, fn _repo, _changes ->
        {:ok, section_resources(section.id, target_ids)}
      end)
      |> Multi.run(:changed, fn _repo, %{before: before, after: after_rows, skipped: skipped} ->
        after_by_id = Map.new(after_rows, &{&1.id, &1})
        pairs = Enum.map(before, &{&1, Map.fetch!(after_by_id, &1.id)})

        with {:ok, summary, counts} <- InProgressDeadlines.reconcile_bulk(section, pairs),
             {:ok, _} <- record(context, section, pairs, counts) do
          changed = Enum.count(pairs, fn {old, new} -> diff(old, new) != %{} end)
          {:ok, {changed, summary, skipped}}
        end
      end)
    end)
  end

  defp bulk_update(repo, section, base, target_ids, basic_ids, unstarted_ids) do
    feedback_date =
      case base.feedback_mode do
        :scheduled -> [feedback_scheduled_date: base.feedback_scheduled_date]
        _mode -> []
      end

    common =
      feedback_date ++
        [
          max_attempts: base.max_attempts,
          retake_mode: base.retake_mode,
          assessment_mode: base.assessment_mode,
          scoring_strategy_id: base.scoring_strategy_id,
          review_submission: base.review_submission,
          feedback_mode: base.feedback_mode,
          password: base.password,
          allow_hints: base.allow_hints
        ]

    update_targets(repo, section, target_ids, common)

    from(sr in SectionResource,
      where: sr.section_id == ^section.id and sr.resource_id in ^basic_ids
    )
    |> repo.update_all(set: [replacement_strategy: base.replacement_strategy])

    from(sr in SectionResource,
      where: sr.section_id == ^section.id and sr.resource_id in ^unstarted_ids
    )
    |> repo.update_all(set: [batch_scoring: base.batch_scoring])

    :ok
  end

  # The settings that decide when an assessment ends, copied or skipped together. `late_start`
  # does not move a deadline, but it is one late policy with `late_submit`: copying only one
  # half can leave a combination that no screen offers.
  defp time_settings(base),
    do: Map.take(base, [:time_limit, :grace_period, :late_start, :late_submit])

  defp update_targets(repo, section, resource_ids, fields) do
    from([sr, _s, _spp, _pr, rev] in DeliveryResolver.section_resource_revisions(section.slug),
      where:
        rev.resource_type_id == 1 and rev.graded == true and
          sr.resource_id in ^resource_ids,
      select: sr
    )
    |> repo.update_all(set: fields)

    :ok
  end

  # Reads and events

  defp lock_section(repo, section_id) do
    case repo.one(from(s in Section, where: s.id == ^section_id, lock: "FOR NO KEY UPDATE")) do
      nil -> {:error, :not_found}
      section -> {:ok, section}
    end
  end

  # Locks the section resources of `resource_ids` in ID order, so concurrent writers of the
  # same rows lock them in the same order, and returns them as the before-state.
  defp lock(section_id, resource_ids) do
    from(sr in SectionResource,
      where: sr.section_id == ^section_id and sr.resource_id in ^resource_ids,
      order_by: sr.id,
      lock: "FOR NO KEY UPDATE"
    )
    |> Oli.Repo.all()
    |> case do
      [] when resource_ids != [] -> {:error, :not_found}
      rows -> {:ok, rows}
    end
  end

  defp section_resources(section_id, resource_ids) do
    from(sr in SectionResource,
      where: sr.section_id == ^section_id and sr.resource_id in ^resource_ids,
      order_by: sr.id
    )
    |> Oli.Repo.all()
  end

  defp impact_details(before, updated, counts) do
    case InProgressDeadlines.timing_changed?(before, updated) do
      true ->
        InProgressDeadlines.audit_details(Map.get(counts, updated.resource_id))

      false ->
        %{}
    end
  end

  defp record(context, section, pairs, counts) do
    proposals =
      Enum.map(pairs, fn {before, updated} ->
        %{
          event_type: :assessment_settings_changed,
          entity: {:resource, updated.resource_id, updated},
          scope: %{section_id: section.id, resource_id: updated.resource_id},
          event_key: "assessment:#{updated.resource_id}:settings_changed",
          details: impact_details(before, updated, counts),
          changes: diff(before, updated)
        }
      end)

    case Support.record_many(context, proposals) do
      :ok -> {:ok, nil}
      error -> error
    end
  end

  defp diff(before, updated), do: Changes.diff(before, updated, Support.assessment_policy())
end
