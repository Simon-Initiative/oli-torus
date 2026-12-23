defmodule Oli.Delivery.Settings.Audited.StudentExceptions do
  @moduledoc false
  # Per-student overrides of an assessment's settings (`delivery_settings` rows).
  #
  # Moved here:
  #   * `Oli.Delivery.Settings.StudentExceptions` (`set_exception/4`, `remove_exception/3`,
  #     `remove_exceptions/3`), whose create and bulk removal ran without a transaction;
  #   * `Oli.Delivery.Settings.update_student_exception/3`, now an update through `set/6`.
  #
  # Creation records `student_exception_created` with the overrides set, an update
  # `student_exception_updated` with the fields that changed, and removal one
  # `student_exception_deleted` per removed row. The student is the affected user.

  import Ecto.Query, only: [from: 2]

  alias Ecto.Multi
  alias Oli.Auditing.{Changes, Command, Context, EntityId}
  alias Oli.Delivery.Sections.{Section, SectionResource}
  alias Oli.Delivery.Settings.{InProgressDeadlines, StudentException, TimeReductionGuard}
  alias Oli.Delivery.Settings.Audited.Support

  @supported_attrs [
    :start_date,
    :end_date,
    :due_date,
    :max_attempts,
    :late_policy,
    :late_submit,
    :late_start,
    :time_limit,
    :grace_period,
    :scoring_strategy_id,
    :review_submission,
    :feedback_mode,
    :feedback_scheduled_date,
    :retake_mode,
    :assessment_mode,
    :batch_scoring,
    :replacement_strategy,
    :password
  ]

  @supported_attr_by_string Map.new(@supported_attrs, fn attr -> {Atom.to_string(attr), attr} end)

  # Create or update

  @doc "Writes an override and reconciles the student's open attempts in the same transaction."
  def set(%Context{} = context, %Section{} = section, resource_id, user_id, attrs, opts) do
    with {:ok, attrs} <- normalize(attrs) do
      required = Keyword.get(opts, :required, [])

      Command.run(:result, fn multi ->
        multi
        |> lock_resource(section.id, resource_id)
        |> Multi.run(:before, fn _repo, _changes ->
          {:ok, lock(section.id, resource_id, [user_id]) |> List.first()}
        end)
        |> Multi.run(:exception, fn repo, %{before: before} ->
          write(repo, section, before, resource_id, user_id, attrs, required)
        end)
        |> Multi.run(:result, fn repo,
                                 %{resource: resource, before: before, exception: exception} ->
          reconcile(repo, section, resource, [{user_id, before, exception}], exception)
        end)
        |> Multi.run(:event, fn _repo,
                                %{before: before, exception: exception, result: {_, _, effects}} ->
          record(context, [set_proposal(before, exception, effects)])
        end)
      end)
      |> publish()
    end
  end

  defp write(repo, section, nil, resource_id, user_id, attrs, required) do
    %StudentException{}
    |> StudentException.changeset(
      Map.merge(attrs, %{section_id: section.id, resource_id: resource_id, user_id: user_id}),
      required
    )
    |> repo.insert()
  end

  defp write(
         repo,
         _section,
         %StudentException{} = before,
         _resource_id,
         _user_id,
         attrs,
         required
       ) do
    before |> StudentException.changeset(attrs, required) |> repo.update()
  end

  defp set_proposal(nil, exception, effects),
    do: proposal(exception, :created, Changes.diff(nil, overrides(exception), policy()), effects)

  defp set_proposal(before, exception, effects),
    do: proposal(exception, :updated, Changes.diff(before, exception, policy()), effects)

  # Removal

  @doc "Restores inherited deadlines for the students whose overrides were removed."
  def remove(%Context{} = context, %Section{} = section, resource_id, user_ids) do
    Command.run(:result, fn multi ->
      multi
      |> lock_resource(section.id, resource_id)
      |> Multi.run(:before, fn _repo, _changes ->
        {:ok, lock(section.id, resource_id, user_ids)}
      end)
      |> Multi.run(:removed, fn repo, %{before: rows} ->
        ids = Enum.map(rows, & &1.id)
        {count, _} = repo.delete_all(from(se in StudentException, where: se.id in ^ids))
        {:ok, count}
      end)
      |> Multi.run(:result, fn repo, %{resource: resource, before: rows, removed: count} ->
        reconcile(repo, section, resource, Enum.map(rows, &{&1.user_id, &1, nil}), count)
      end)
      |> Multi.run(:event, fn _repo, %{before: rows, result: {_, _, effects}} ->
        record(
          context,
          Enum.map(
            rows,
            &proposal(&1, :deleted, Changes.diff(overrides(&1), nil, policy()), effects)
          )
        )
      end)
    end)
    |> publish()
  end

  # Lock the resource before exceptions and attempts, including when the exception
  # does not exist yet. This serializes the write with starts and section edits.
  defp lock_resource(multi, section_id, resource_id) do
    Multi.run(multi, :resource, fn repo, _ ->
      query =
        from sr in SectionResource,
          where: sr.section_id == ^section_id and sr.resource_id == ^resource_id,
          lock: "FOR NO KEY UPDATE"

      {:ok, repo.one(query)}
    end)
  end

  # Runs before the audit so each event can carry its student's open-attempt effect.
  defp reconcile(repo, section, resource, changes, result) do
    previous =
      for {id, old, new} <- changes,
          InProgressDeadlines.timing_changed?(
            old || %StudentException{},
            new || %StudentException{}
          ),
          into: %{},
          do: {id, old}

    case resource && map_size(previous) > 0 do
      true ->
        # A SERIALIZABLE start may already have a snapshot that predates the
        # exception. A lock alone would let it read stale overrides after waiting.
        # A new row version makes its FOR SHARE retry without changing settings.
        from(sr in SectionResource,
          where: sr.id == ^resource.id,
          update: [set: [updated_at: sr.updated_at]]
        )
        |> repo.update_all([])

        # Time reduction guard
        check = &TimeReductionGuard.check/1

        with {:ok, summary, effects} <-
               InProgressDeadlines.reconcile_exceptions(section, resource, previous, check) do
          {:ok, {result, summary, effects}}
        end

      _ ->
        {:ok, {result, nil, %{}}}
    end
  end

  defp publish({:ok, {result, summary, _effects}}) do
    maybe_broadcast(summary)
    {:ok, result}
  end

  defp publish(error), do: error

  defp maybe_broadcast(nil), do: :ok
  defp maybe_broadcast(summary), do: InProgressDeadlines.broadcast(summary)

  # Reads and events

  # Locks the exceptions of `user_ids` for the assessment, in ID order.
  defp lock(section_id, resource_id, user_ids) do
    from(se in StudentException,
      where:
        se.section_id == ^section_id and se.resource_id == ^resource_id and
          se.user_id in ^user_ids,
      order_by: se.id,
      lock: "FOR UPDATE"
    )
    |> Oli.Repo.all()
  end

  defp record(context, proposals) do
    case Support.record_many(context, proposals) do
      :ok -> {:ok, nil}
      error -> error
    end
  end

  defp proposal(%StudentException{} = exception, verb, changes, effects) do
    %{section_id: section_id, resource_id: resource_id, user_id: user_id} = exception

    %{
      event_type: :"student_exception_#{verb}",
      entity:
        {:student_exception,
         EntityId.compose(section: section_id, resource: resource_id, user: user_id), exception},
      scope: %{section_id: section_id, resource_id: resource_id},
      affected: {:user, user_id},
      event_key: "student_exception:#{section_id}:#{resource_id}:#{user_id}:#{verb}",
      details: effect_details(effects, user_id),
      changes: changes
    }
  end

  # Present only when the student's timing changed while they had an open attempt.
  # Both cutoffs give the net extension; nil means no mandatory cutoff.
  defp effect_details(effects, user_id) do
    case Map.fetch(effects, user_id) do
      {:ok, effect} ->
        %{
          "in_progress_attempt" => %{
            "change" => Atom.to_string(effect.change),
            "previous_cutoff" => iso8601(effect.previous_cutoff),
            "cutoff" => iso8601(effect.cutoff)
          }
        }

      :error ->
        %{}
    end
  end

  defp iso8601(nil), do: nil
  defp iso8601(%DateTime{} = instant), do: DateTime.to_iso8601(instant)

  # The overrides an exception sets: the fields with a value.
  defp overrides(%StudentException{} = exception) do
    exception
    |> Map.from_struct()
    |> Map.take(Map.keys(policy()))
    |> Map.reject(fn {_field, value} -> is_nil(value) end)
  end

  defp policy, do: Support.exception_policy()

  # Attribute normalization

  defp normalize(attrs) do
    {:ok,
     attrs
     |> normalize_keys()
     |> normalize_late_policy()
     |> normalize_due_date_alias()}
  rescue
    error in ArgumentError -> {:error, {:invalid_attribute, error.message}}
  end

  defp normalize_keys(attrs) do
    Map.new(attrs, fn
      {key, value} when is_binary(key) -> {string_to_supported_attr!(key), value}
      {key, value} -> {key, value}
    end)
  end

  defp string_to_supported_attr!(key) do
    case Map.fetch(@supported_attr_by_string, key) do
      {:ok, attr} -> attr
      :error -> raise ArgumentError, "unsupported student exception attribute #{inspect(key)}"
    end
  end

  defp normalize_due_date_alias(%{due_date: due_date} = attrs) do
    attrs
    |> Map.delete(:due_date)
    |> Map.put(:end_date, due_date)
  end

  defp normalize_due_date_alias(attrs), do: attrs

  defp normalize_late_policy(%{late_policy: policy} = attrs) do
    changes =
      case policy do
        :allow_late_start_and_late_submit ->
          %{late_start: :allow, late_submit: :allow}

        :allow_late_submit_but_not_late_start ->
          %{late_start: :disallow, late_submit: :allow}

        :disallow_late_start_and_late_submit ->
          %{late_start: :disallow, late_submit: :disallow}

        _ ->
          %{}
      end

    attrs
    |> Map.delete(:late_policy)
    |> Map.merge(changes)
  end

  defp normalize_late_policy(attrs), do: attrs
end
