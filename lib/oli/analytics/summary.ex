defmodule Oli.Analytics.Summary do
  import Ecto.Query
  import Oli.Accounts.SyntheticUsers, only: [is_synthetic: 1]

  alias Oli.Analytics.Summary.{
    AttemptGroup,
    EventualCorrectness,
    ResponseLabel,
    ResourceSummary,
    ResponseSummary,
    ResourcePartResponse,
    StudentResponse
  }

  alias Oli.Analytics.Common.Pipeline
  alias Oli.Activities.AdaptiveParts
  alias Oli
  alias Oli.Repo
  alias Oli.Delivery.Attempts.Core.{ActivityAttempt, PartAttempt, ResourceAccess, ResourceAttempt}
  alias Oli.Delivery.Sections.Section
  alias Oli.Resources.ResourceType
  alias Oli.Resources.Revision

  require Logger

  @resource_fields "project_id, section_id, user_id, resource_id, part_id, resource_type_id, num_correct, num_attempts, num_hints, num_first_attempts, num_first_attempts_correct"
  @response_fields "project_id, section_id, page_id, activity_id, resource_part_response_id, part_id, count"

  @doc """
  Executes the analytics pipeline for a given snapshot attempt summary. This will produce
  the base AttemptGroup struct to upsert resource and response summary tables.
  After upserts are done, the event will be emitted as an xAPI statement bundle.

  Eventually, once snapshots are excised from the system, we will need a different entry
  point for this pipeline. In fact, we will likely relocate the xAPI bundle generation
  at the point where individual parts, activities, and pages are evaluated, and then
  change this pipeline to use a more optimized query for powering the summary upserts.
  """
  def execute_analytics_pipeline(snapshot_attempt_summary, project_id, host_name) do
    Pipeline.init("SummaryAnalyticsPipeline")
    |> AttemptGroup.from_attempt_summary(snapshot_attempt_summary, project_id, host_name)
    |> execute_prebuilt_analytics_pipeline()
  end

  @doc """
  Executes the summary upsert pipeline for an already assembled AttemptGroup.

  Snapshot processing now builds the AttemptGroup once so both learning-model
  application and existing summary/xAPI emission operate from the same evaluated
  attempt set. The three-argument API above remains for existing callers that
  still start from the raw attempt-summary query result.
  """
  def execute_analytics_pipeline(%AttemptGroup{} = attempt_group) do
    Pipeline.init("SummaryAnalyticsPipeline")
    |> Map.put(:data, attempt_group)
    |> Pipeline.step_done(:query)
    |> execute_prebuilt_analytics_pipeline()
  end

  def execute_analytics_pipeline(nil) do
    Pipeline.init("SummaryAnalyticsPipeline")
    |> Map.put(:data, nil)
    |> Pipeline.step_done(:query)
    |> execute_prebuilt_analytics_pipeline()
  end

  @doc """
  Records only the user's own resource summaries for an assembled AttemptGroup.

  Used for synthetic users (see `Oli.Accounts.SyntheticUsers`): they keep their own progress and
  proficiency, but do not count in the section and project totals nor in the response summaries.
  """
  @spec execute_personal_analytics_pipeline(%AttemptGroup{}) :: {:ok, Pipeline.t()}
  def execute_personal_analytics_pipeline(%AttemptGroup{} = attempt_group) do
    Pipeline.init("SummaryAnalyticsPipeline")
    |> Map.put(:data, attempt_group)
    |> Pipeline.step_done(:query)
    |> upsert_resource_summaries([&student_scope/1])
    |> Pipeline.all_done()
  end

  defp execute_prebuilt_analytics_pipeline(%Pipeline{} = pipeline) do
    pipeline
    |> upsert_resource_summaries()
    |> upsert_response_summaries()
    |> Pipeline.all_done()
  end

  # From all of the part attempts that were evaluated, upsert the appropriate records
  # into the resource summary table.
  def upsert_resource_summaries(pipeline, scope_builder_fns \\ resource_scope_builder_fns())

  def upsert_resource_summaries(%Pipeline{data: nil} = pipeline, _scope_builder_fns),
    do: Pipeline.step_done(pipeline, :resource_summary)

  def upsert_resource_summaries(
        %Pipeline{data: attempt_group, errors: []} = pipeline,
        scope_builder_fns
      ) do
    pipeline =
      case assemble_proto_records(attempt_group, scope_builder_fns) |> upsert_counts() do
        {:ok, _} ->
          pipeline

        {:error, error} ->
          Pipeline.add_error(pipeline, error)
      end

    Pipeline.step_done(pipeline, :resource_summary)
  end

  def upsert_resource_summaries(pipeline, _scope_builder_fns),
    do: Pipeline.step_done(pipeline, :resource_summary)

  # From all of the part attempts that were evaluated, upsert the appropriate records
  # into the response summary table.
  def upsert_response_summaries(%Pipeline{data: nil} = pipeline),
    do: Pipeline.step_done(pipeline, :response_summary)

  def upsert_response_summaries(%Pipeline{data: attempt_group, errors: []} = pipeline) do
    registered_activities = registered_activities_by_id()

    attempt_group =
      filter_attempt_group_for_response_summaries(attempt_group, registered_activities)

    pipeline =
      case Oli.Repo.transaction(fn ->
             do_upsert_response_summaries(attempt_group, registered_activities)
           end) do
        {:ok, _} ->
          pipeline

        {:error, error} ->
          Pipeline.add_error(pipeline, error)
      end

    Pipeline.step_done(pipeline, :response_summary)
  end

  def upsert_response_summaries(pipeline), do: Pipeline.step_done(pipeline, :response_summary)

  @doc """
  Rebuilds adaptive response summary tables for a specific adaptive activity resource id.
  """
  def rebuild_adaptive_response_summaries_for_activity(activity_resource_id)
      when is_integer(activity_resource_id) do
    adaptive_registration = Oli.Activities.get_registration_by_slug("oli_adaptive")

    if is_nil(adaptive_registration) do
      {:error, :adaptive_registration_not_found}
    else
      case adaptive_activity_resource?(adaptive_registration.id, activity_resource_id) do
        false ->
          {:error, :not_adaptive_activity}

        true ->
          Repo.transaction(fn ->
            delete_adaptive_response_rows([activity_resource_id])

            registered_activities = registered_activities_by_id()

            adaptive_backfill_stream_for_activity(adaptive_registration.id, activity_resource_id)
            |> Stream.chunk_every(100)
            |> Stream.each(&do_upsert_response_summaries_batch(&1, registered_activities))
            |> Stream.run()
          end)
          |> case do
            {:ok, _} -> {:ok, activity_resource_id}
            {:error, error} -> {:error, error}
          end
      end
    end
  end

  defp adaptive_activity_resource?(adaptive_activity_type_id, activity_resource_id) do
    from(r in Revision,
      where:
        r.resource_id == ^activity_resource_id and
          r.activity_type_id == ^adaptive_activity_type_id,
      select: 1,
      limit: 1
    )
    |> Repo.exists?()
  end

  @doc """
  Determines whether an adaptive activity still has legacy unsupported response summary rows
  and should be repaired.
  """
  def adaptive_response_summaries_stale?(activity_resource_id)
      when is_integer(activity_resource_id) do
    from(rpr in ResourcePartResponse,
      where: rpr.resource_id == ^activity_resource_id and rpr.response == "unsupported",
      select: 1,
      limit: 1
    )
    |> Repo.exists?()
  end

  defp do_upsert_response_summaries(attempt_group, registered_activities) do
    if attempt_group.part_attempts == [] do
      :ok
    else
      part_attempt_tuples =
        upsert_responses(attempt_group.part_attempts, registered_activities)

      create_response_proto_records(attempt_group, part_attempt_tuples)
      |> upsert_response_counts()

      upsert_student_responses(attempt_group, part_attempt_tuples)
    end
  end

  defp do_upsert_response_summaries_batch([], _registered_activities), do: :ok

  defp do_upsert_response_summaries_batch(attempt_groups, registered_activities) do
    entries =
      Enum.flat_map(attempt_groups, fn attempt_group ->
        filter_part_attempts_for_response_summaries(
          attempt_group.part_attempts,
          registered_activities
        )
        |> Enum.map(fn part_attempt ->
          activity_type =
            Map.get(registered_activities, part_attempt.activity_revision.activity_type_id)

          %{
            attempt_group: attempt_group,
            part_attempt: part_attempt,
            response_label: ResponseLabel.build(part_attempt, activity_type.slug)
          }
        end)
      end)

    if entries == [] do
      :ok
    else
      response_id_map = upsert_responses_batch(entries)

      entries
      |> create_response_proto_records_batch(response_id_map)
      |> upsert_response_counts()

      upsert_student_responses_batch(entries, response_id_map)
    end
  end

  defp registered_activities_by_id() do
    Oli.Activities.list_activity_registrations()
    |> Enum.reduce(%{}, fn activity_registration, map ->
      Map.put(map, activity_registration.id, activity_registration)
    end)
  end

  defp filter_attempt_group_for_response_summaries(attempt_group, registered_activities) do
    %{
      attempt_group
      | part_attempts:
          filter_part_attempts_for_response_summaries(
            attempt_group.part_attempts,
            registered_activities
          )
    }
  end

  defp filter_part_attempts_for_response_summaries(part_attempts, registered_activities) do
    Enum.filter(part_attempts, fn part_attempt ->
      case Map.get(registered_activities, part_attempt.activity_revision.activity_type_id) do
        %{slug: "oli_adaptive"} ->
          AdaptiveParts.response_summary_part?(
            part_attempt.activity_revision.content,
            part_attempt.part_id
          )

        _ ->
          true
      end
    end)
  end

  defp delete_adaptive_response_rows(activity_ids) do
    rpr_ids =
      from(rpr in ResourcePartResponse,
        where: rpr.resource_id in ^activity_ids,
        select: rpr.id
      )

    from(sr in StudentResponse, where: sr.resource_part_response_id in subquery(rpr_ids))
    |> Repo.delete_all()

    from(rs in ResponseSummary, where: rs.activity_id in ^activity_ids)
    |> Repo.delete_all()

    from(rpr in ResourcePartResponse, where: rpr.resource_id in ^activity_ids)
    |> Repo.delete_all()

    :ok
  end

  defp adaptive_backfill_stream_for_activity(adaptive_activity_type_id, activity_resource_id) do
    from(pa in PartAttempt,
      join: aa in ActivityAttempt,
      on: aa.id == pa.activity_attempt_id,
      join: activity_revision in Revision,
      on: activity_revision.id == aa.revision_id,
      join: ra in ResourceAttempt,
      on: ra.id == aa.resource_attempt_id,
      join: page_revision in Revision,
      on: page_revision.id == ra.revision_id,
      join: access in ResourceAccess,
      on: access.id == ra.resource_access_id,
      join: user in assoc(access, :user),
      join: section in Section,
      on: section.id == access.section_id,
      where: not is_synthetic(user),
      where: activity_revision.activity_type_id == ^adaptive_activity_type_id,
      where: activity_revision.resource_id == ^activity_resource_id,
      where: pa.lifecycle_state in [:submitted, :evaluated],
      order_by: [asc: pa.id],
      select: %{
        project_id: section.base_project_id,
        section_id: access.section_id,
        user_id: access.user_id,
        page_resource_id: page_revision.resource_id,
        part_attempt: pa,
        activity_revision: activity_revision
      }
    )
    |> Repo.stream()
    |> Stream.map(fn %{
                       project_id: project_id,
                       section_id: section_id,
                       user_id: user_id,
                       page_resource_id: page_resource_id,
                       part_attempt: part_attempt,
                       activity_revision: activity_revision
                     } ->
      %AttemptGroup{
        context: %{
          project_id: project_id,
          section_id: section_id,
          user_id: user_id
        },
        resource_attempt: %{resource_id: page_resource_id},
        part_attempts: [Map.put(part_attempt, :activity_revision, activity_revision)],
        activity_attempts: []
      }
    end)
  end

  defp upsert_student_responses(attempt_group, part_attempt_tuples) do
    proto_records =
      Enum.map(part_attempt_tuples, fn {id, _} ->
        [
          attempt_group.context.section_id,
          id,
          attempt_group.resource_attempt.resource_id,
          attempt_group.context.user_id
        ]
      end)

    {values, params} = to_values_and_params(proto_records)

    sql = """
    INSERT INTO student_responses (section_id, resource_part_response_id, page_id, user_id)
    VALUES
      #{values}
    ON CONFLICT (section_id, resource_part_response_id, page_id, user_id)
    DO NOTHING;
    """

    Ecto.Adapters.SQL.query(Oli.Repo, sql, params)
  end

  defp upsert_student_responses_batch(entries, response_id_map) do
    proto_records =
      Enum.map(entries, fn %{
                             attempt_group: attempt_group,
                             part_attempt: part_attempt,
                             response_label: response_label
                           } ->
        response_id =
          Map.fetch!(
            response_id_map,
            {
              part_attempt.activity_revision.resource_id,
              part_attempt.part_id,
              response_label.response
            }
          )

        [
          attempt_group.context.section_id,
          response_id,
          attempt_group.resource_attempt.resource_id,
          attempt_group.context.user_id
        ]
      end)

    {values, params} = to_values_and_params(proto_records)

    sql = """
    INSERT INTO student_responses (section_id, resource_part_response_id, page_id, user_id)
    VALUES
      #{values}
    ON CONFLICT (section_id, resource_part_response_id, page_id, user_id)
    DO NOTHING;
    """

    Ecto.Adapters.SQL.query(Oli.Repo, sql, params)
  end

  defp create_response_proto_records(attempt_group, part_attempt_tuples) do
    Enum.reduce(part_attempt_tuples, [], fn {id, part_attempt}, proto_records ->
      Enum.map(response_scope_builder_fns(), fn scope_builder_fn ->
        scope_builder_fn.(attempt_group.context) ++
          [
            attempt_group.resource_attempt.resource_id,
            part_attempt.activity_revision.resource_id,
            id,
            part_attempt.part_id,
            1
          ]
      end) ++
        proto_records
    end)
  end

  defp create_response_proto_records_batch(entries, response_id_map) do
    Enum.reduce(entries, [], fn %{
                                  attempt_group: attempt_group,
                                  part_attempt: part_attempt,
                                  response_label: response_label
                                },
                                proto_records ->
      response_id =
        Map.fetch!(
          response_id_map,
          {
            part_attempt.activity_revision.resource_id,
            part_attempt.part_id,
            response_label.response
          }
        )

      Enum.map(response_scope_builder_fns(), fn scope_builder_fn ->
        scope_builder_fn.(attempt_group.context) ++
          [
            attempt_group.resource_attempt.resource_id,
            part_attempt.activity_revision.resource_id,
            response_id,
            part_attempt.part_id,
            1
          ]
      end) ++
        proto_records
    end)
  end

  defp upsert_responses(part_attempts, registered_activities) do
    {values, params} =
      Enum.with_index(part_attempts)
      |> Enum.reduce({[], []}, fn {part_attempt, index}, {values, params} ->
        activity_type =
          Map.get(registered_activities, part_attempt.activity_revision.activity_type_id)

        %ResponseLabel{response: response, label: label} =
          ResponseLabel.build(part_attempt, activity_type.slug)

        values = [
          "($#{index * 4 + 1}, $#{index * 4 + 2}, $#{index * 4 + 3}, $#{index * 4 + 4})"
          | values
        ]

        params = [
          label,
          response,
          part_attempt.part_id,
          part_attempt.activity_revision.resource_id | params
        ]

        {values, params}
      end)

    params = Enum.reverse(params)

    values = Enum.join(values, ", ")

    sql = """
    INSERT INTO resource_part_responses (resource_id, part_id, response, label)
    VALUES
      #{values}
    ON CONFLICT (resource_id, part_id, response)
    DO UPDATE SET label = EXCLUDED.label
    RETURNING id, resource_id, part_id;
    """

    {:ok, %{rows: rows}} = Ecto.Adapters.SQL.query(Oli.Repo, sql, params)

    part_attempt_by_resource_part =
      Enum.reduce(part_attempts, %{}, fn part_attempt, map ->
        Map.put(
          map,
          {part_attempt.activity_revision.resource_id, part_attempt.part_id},
          part_attempt
        )
      end)

    Enum.map(rows, fn [id, resource_id, part_id] ->
      result = Map.get(part_attempt_by_resource_part, {resource_id, part_id})
      {id, result}
    end)
  end

  defp upsert_responses_batch(entries) do
    unique_responses =
      Enum.reduce(entries, %{}, fn %{part_attempt: part_attempt, response_label: response_label},
                                   acc ->
        Map.put(
          acc,
          {
            part_attempt.activity_revision.resource_id,
            part_attempt.part_id,
            response_label.response
          },
          response_label.label
        )
      end)
      |> Enum.to_list()

    {values, params} =
      Enum.with_index(unique_responses)
      |> Enum.reduce({[], []}, fn {{{resource_id, part_id, response}, label}, index},
                                  {values, params} ->
        values = [
          "($#{index * 4 + 1}, $#{index * 4 + 2}, $#{index * 4 + 3}, $#{index * 4 + 4})"
          | values
        ]

        params = [label, response, part_id, resource_id | params]

        {values, params}
      end)

    params = Enum.reverse(params)

    sql = """
    INSERT INTO resource_part_responses (resource_id, part_id, response, label)
    VALUES
      #{Enum.join(values, ", ")}
    ON CONFLICT (resource_id, part_id, response)
    DO UPDATE SET label = EXCLUDED.label
    RETURNING id, resource_id, part_id, response;
    """

    {:ok, %{rows: rows}} = Ecto.Adapters.SQL.query(Oli.Repo, sql, params)

    Enum.reduce(rows, %{}, fn [id, resource_id, part_id, response], acc ->
      Map.put(acc, {resource_id, part_id, response}, id)
    end)
  end

  # For each part attempt that is being updated in the resource summary table, we need to
  # track data counts in serveral different "scopes".  This function returns a list of
  # functions that can be used to build the scope portion of the resource summary table
  # record upserts.
  defp resource_scope_builder_fns() do
    [
      # [project_id, section_id, user_id]

      # Project-wide, agnostic of sections
      fn ctx -> [ctx.project_id, nil, nil] end,

      # Course section speficic, agnostic of publication
      fn ctx -> [nil, ctx.section_id, nil] end,

      # Student specific
      &student_scope/1
    ]
  end

  defp student_scope(ctx), do: [nil, ctx.section_id, ctx.user_id]

  # Similar to response summary scope builder, this function returns a list of functions
  # that build the scope portion of the response summary table record upserts.
  defp response_scope_builder_fns() do
    [
      # [project_id, section_id]

      # Project-wide, agnostic of publications and sections
      fn ctx -> [ctx.project_id, nil] end,

      # Course section speficic, agnostic of publication
      fn ctx -> [nil, ctx.section_id] end
    ]
  end

  defp to_values_and_params(proto_records) do
    proto_records
    |> Enum.with_index()
    |> Enum.reduce({[], []}, fn {record, row_index}, {values, params} ->
      normalized_record =
        Enum.map(record, fn
          nil -> -1
          value -> value
        end)

      width = length(normalized_record)
      base = row_index * width

      placeholders =
        1..width
        |> Enum.map_join(", ", fn offset -> "$#{base + offset}" end)

      {["(#{placeholders})" | values], Enum.reverse(normalized_record) ++ params}
    end)
    |> then(fn {values, params} ->
      {Enum.join(Enum.reverse(values), ", "), Enum.reverse(params)}
    end)
  end

  defp upsert_counts(proto_records) do
    {data, params} = to_values_and_params(proto_records)

    sql = """
      INSERT INTO resource_summary (#{@resource_fields})
      VALUES
      #{data}
      ON CONFLICT (project_id, section_id, user_id, resource_id, resource_type_id, part_id)
      DO UPDATE SET
        num_correct = resource_summary.num_correct + EXCLUDED.num_correct,
        num_attempts = resource_summary.num_attempts + EXCLUDED.num_attempts,
        num_hints = resource_summary.num_hints + EXCLUDED.num_hints,
        num_first_attempts = resource_summary.num_first_attempts + EXCLUDED.num_first_attempts,
        num_first_attempts_correct = resource_summary.num_first_attempts_correct + EXCLUDED.num_first_attempts_correct;
    """

    Ecto.Adapters.SQL.query(Oli.Repo, sql, params)
  end

  defp upsert_response_counts(proto_records) do
    {data, params} = to_values_and_params(proto_records)

    sql = """
      INSERT INTO response_summary (#{@response_fields})
      VALUES
      #{data}
      ON CONFLICT (project_id, section_id, page_id, activity_id, resource_part_response_id, part_id)
      DO UPDATE SET
        count = response_summary.count + EXCLUDED.count;
    """

    Ecto.Adapters.SQL.query(Oli.Repo, sql, params)
  end

  defp assemble_proto_records(attempt_group, scope_builder_fns) do
    context = attempt_group.context

    # Create all activity focused proto-records.
    activity_proto_records =
      Enum.reduce(attempt_group.part_attempts, [], fn part_attempt, proto_records ->
        Enum.map(scope_builder_fns, fn scope_builder_fn ->
          scope_builder_fn.(context) ++ activity(part_attempt) ++ counts(part_attempt)
        end) ++
          proto_records
      end)

    # Objective proto-records
    objective_proto_records =
      Enum.reduce(attempt_group.part_attempts, %{}, fn part_attempt, map ->
        get_objectives(part_attempt)
        |> Enum.reduce(map, fn objective_id, map ->
          case Map.get(map, objective_id) do
            nil ->
              Map.put(map, objective_id, counts(part_attempt))

            existing ->
              updated =
                counts(part_attempt)
                |> Enum.zip(existing)
                |> Enum.map(fn {a, b} -> a + b end)

              Map.put(map, objective_id, updated)
          end
        end)
      end)
      |> Enum.reduce([], fn {objective_id, counts}, all ->
        Enum.map(scope_builder_fns, fn scope_builder_fn ->
          scope_builder_fn.(context) ++ objective(objective_id) ++ counts
        end) ++
          all
      end)

    aggregate_counts =
      Enum.reduce(attempt_group.part_attempts, [0, 0, 0, 0, 0], fn part_attempt, totals ->
        counts(part_attempt)
        |> Enum.zip(totals)
        |> Enum.map(fn {a, b} -> a + b end)
      end)

    page_proto_records =
      Enum.map(scope_builder_fns, fn scope_builder_fn ->
        scope_builder_fn.(context) ++
          page(attempt_group.resource_attempt.resource_id) ++ aggregate_counts
      end)

    activity_proto_records ++ objective_proto_records ++ page_proto_records
  end

  defp get_objectives(part_attempt) do
    case part_attempt.activity_revision.objectives do
      nil -> []
      list when is_list(list) -> list
      map when is_map(map) -> Map.get(map, part_attempt.part_id, [])
    end
  end

  defp activity(pa) do
    [
      pa.activity_revision.resource_id,
      pa.part_id,
      Oli.Resources.ResourceType.id_for_activity()
    ]
  end

  defp objective(objective_id) do
    [
      objective_id,
      "unknown",
      Oli.Resources.ResourceType.id_for_objective()
    ]
  end

  defp page(page_id) do
    [
      page_id,
      "unknown",
      Oli.Resources.ResourceType.id_for_page()
    ]
  end

  defp counts(pa) do
    correct =
      if pa.score == pa.out_of do
        1
      else
        0
      end

    [
      correct,
      1,
      length(pa.hints),
      if pa.attempt_number == 1 and pa.activity_attempt.attempt_number == 1 do
        1
      else
        0
      end,
      if pa.attempt_number == 1 and pa.activity_attempt.attempt_number == 1 do
        correct
      else
        0
      end
    ]
  end

  def create_resource_summary(attrs \\ %{}) do
    %ResourceSummary{}
    |> ResourceSummary.changeset(attrs)
    |> Oli.Repo.insert()
  end

  def create_response_summary(attrs \\ %{}) do
    %ResponseSummary{}
    |> ResponseSummary.changeset(attrs)
    |> Oli.Repo.insert()
  end

  def create_resource_part_response(attrs \\ %{}) do
    %ResourcePartResponse{}
    |> ResourcePartResponse.changeset(attrs)
    |> Oli.Repo.insert()
  end

  def create_student_response(attrs \\ %{}) do
    %StudentResponse{}
    |> StudentResponse.changeset(attrs)
    |> Oli.Repo.insert()
  end

  @doc """
  Retrieves the resource summaries for the activities present on a specified page in a
  specified section, filtered by the provided activity IDs.

  Includes eventual-correct learner counts per part, derived from historical
  student summaries independently of the submission counters.
  """
  def summarize_activities_for_page(section_id, page_id, only_for_activity_ids) do
    activity_constraint = dynamic([rs, _], rs.activity_id in ^only_for_activity_ids)

    # The only way to query resource summary for all activities in a page is
    # to go through the response summary and constrain by page_id
    from(rs in ResponseSummary,
      join: s in ResourceSummary,
      on: rs.activity_id == s.resource_id and rs.section_id == s.section_id,
      left_join:
        ec in subquery(
          EventualCorrectness.counts_query(nil, [section_id], nil,
            resource_ids: only_for_activity_ids
          )
        ),
      on:
        ec.resource_id == s.resource_id and ec.resource_type_id == s.resource_type_id and
          ec.section_id == s.section_id and ec.part_id == s.part_id,
      where:
        rs.project_id == -1 and rs.section_id == ^section_id and
          rs.page_id == ^page_id,
      where: s.user_id == -1 and s.project_id == -1,
      where: ^activity_constraint,
      distinct: [s.resource_id, s.part_id],
      select: %{
        s
        | num_eventually_correct: ec.num_correct,
          num_eventually_attempted: ec.num_attempted
      }
    )
    |> Repo.all()
  end

  @doc """
  Counts the number of attempts made by a list of students for a given activity in a given section.
  """
  @spec count_student_attempts(
          activity_resource_id :: integer(),
          section_id :: integer(),
          student_ids :: [integer()]
        ) :: integer() | nil
  def count_student_attempts(activity_resource_id, section_id, student_ids) do
    page_type_id = ResourceType.get_id_by_type("activity")

    from(rs in ResourceSummary,
      where:
        rs.section_id == ^section_id and rs.resource_id == ^activity_resource_id and
          rs.user_id in ^student_ids and rs.project_id == -1 and
          rs.resource_type_id == ^page_type_id,
      select: sum(rs.num_attempts)
    )
    |> Repo.one()
  end

  @doc """
  Returns a list of response summaries for a given page resource id, section id, and activity resource ids.
  """
  @spec get_response_summary_for(
          page_resource_id :: integer(),
          section_id :: integer(),
          activity_resource_ids :: [integer()]
        ) :: [map()]
  def get_response_summary_for(page_resource_id, section_id, only_for_activity_ids) do
    get_response_summary_for_pages([page_resource_id], section_id, only_for_activity_ids)
  end

  @doc """
  Returns the response summaries for every page an activity may appear on, in one query.
  """
  @spec get_response_summary_for_pages(
          page_resource_ids :: [integer()],
          section_id :: integer(),
          activity_resource_ids :: [integer()]
        ) :: [map()]
  def get_response_summary_for_pages(page_resource_ids, section_id, only_for_activity_ids) do
    activity_constraint = dynamic([s, _], s.activity_id in ^only_for_activity_ids)

    from(rs in ResponseSummary,
      join: rpp in ResourcePartResponse,
      on: rs.resource_part_response_id == rpp.id,
      left_join: sr in StudentResponse,
      on:
        rs.section_id == sr.section_id and
          rs.page_id == sr.page_id and
          rs.resource_part_response_id == sr.resource_part_response_id,
      where:
        rs.section_id == ^section_id and rs.page_id in ^page_resource_ids and
          rs.project_id == -1,
      where: ^activity_constraint,
      group_by: [rs.id, rpp.part_id, rpp.response, rs.count, rs.activity_id],
      select: %{
        part_id: rpp.part_id,
        response: rpp.response,
        count: rs.count,
        activity_id: rs.activity_id,
        users: fragment("COALESCE(array_agg(?), '{}')", sr.user_id)
      }
    )
    |> Repo.all()
  end
end
