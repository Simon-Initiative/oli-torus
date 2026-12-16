defmodule Oli.Delivery.Gating do
  @moduledoc """
  The Delivery.Gating context.
  """

  import Ecto.Query, warn: false

  alias Oli.Repo
  alias Oli.Repo.{Paging, Sorting}
  alias Oli.Delivery.Gating.GatingCondition
  alias Oli.Publishing.DeliveryResolver
  alias Oli.Delivery.Sections
  alias Oli.Delivery.Sections.Section
  alias Oli.Delivery.Sections.SectionResource
  alias Oli.Delivery.Sections.SectionResourceDepot
  alias Oli.Delivery.Sections.SectionResourceMigration
  alias Oli.Delivery.Hierarchy
  alias Oli.Delivery.Hierarchy.HierarchyNode
  alias Oli.Accounts.User
  alias Oli.Delivery.Gating.ConditionTypes.ConditionContext
  alias Oli.Delivery.Gating.ConditionTypes

  def browse_gating_conditions(
        %Section{id: section_id, slug: section_slug},
        %Paging{limit: limit, offset: offset},
        %Sorting{field: field, direction: direction},
        parent_gate_id,
        text_search \\ nil
      ) do
    filter_by_text =
      if text_search == "" or is_nil(text_search) do
        true
      else
        dynamic(
          [_sr, _, _, _, rev, _gc, u],
          ilike(rev.title, ^"%#{text_search}%") or
            ilike(u.name, ^"%#{text_search}%") or
            ilike(u.email, ^"%#{text_search}%") or
            ilike(u.given_name, ^"%#{text_search}%") or
            ilike(u.family_name, ^"%#{text_search}%")
        )
      end

    filter_by_parent_gate_id =
      if is_nil(parent_gate_id) do
        dynamic(
          [_sr, _, _, _, _rev, gc, _u],
          is_nil(gc.parent_id)
        )
      else
        dynamic(
          [_sr, _, _, _, _rev, gc, _u],
          gc.parent_id == ^parent_gate_id
        )
      end

    query =
      from(
        [sr, _, _, _, rev] in DeliveryResolver.section_resource_revisions(section_slug),
        join: gc in GatingCondition,
        on: gc.resource_id == rev.resource_id,
        left_join: u in User,
        on: u.id == gc.user_id,
        where: ^filter_by_text,
        where: ^filter_by_parent_gate_id,
        where: gc.section_id == ^section_id,
        limit: ^limit,
        offset: ^offset,
        select: gc,
        select_merge: %{
          total_count: fragment("count(*) OVER()"),
          revision: rev,
          user: u
        }
      )

    query =
      case field do
        :title ->
          order_by(query, [_sr, _, _, _, rev, _gc, _u], {^direction, rev.title})

        :user ->
          order_by(query, [_sr, _, _, _, _rev, _gc, u], {^direction, u.name})

        :details ->
          query

        :numbering_index ->
          order_by(query, [sr, _, _, _, _rev, _gc, _u], {^direction, sr.numbering_index})

        _ ->
          order_by(query, [_sr, _, _, _, _rev, gc, _u], {^direction, field(gc, ^field)})
      end

    Repo.all(query)
  end

  def count_exceptions(gate_id) do
    Repo.one(from gc in GatingCondition, select: count("*"), where: gc.parent_id == ^gate_id)
  end

  @doc """
  Duplicates top-level gates from a source section into a destination section.

  Student-specific exceptions are never duplicated. `condition_types` can be `:all` or a list
  of gate types, allowing callers to copy schedule-shaped gates separately from content gates.
  """
  @spec duplicate_gates(%Section{}, %Section{}, :all | [atom()]) ::
          {:ok, non_neg_integer()} | {:error, term()}
  def duplicate_gates(%Section{} = source, %Section{} = destination, condition_types \\ :all) do
    Repo.transaction(fn ->
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      attrs =
        source.id
        |> list_gating_conditions(true)
        |> Enum.filter(&matches_condition_types?(&1, condition_types))
        |> Enum.map(fn gating_condition ->
          gating_condition
          |> Map.take([:type, :graded_resource_policy, :resource_id])
          |> Map.merge(%{
            parent_id: nil,
            user_id: nil,
            section_id: destination.id,
            data: gate_data_attrs(gating_condition.data)
          })
        end)

      with {:ok, rows} <- validate_gate_rows(attrs, now),
           {count, _} <- Repo.insert_all(GatingCondition, rows),
           true <- count == length(rows) do
        count
      else
        false -> Repo.rollback(:gate_copy_incomplete)
        {:error, error} -> Repo.rollback(error)
      end
    end)
  end

  defp validate_gate_rows(attrs, now) do
    Enum.reduce_while(attrs, {:ok, []}, fn attrs, {:ok, rows} ->
      changeset = GatingCondition.changeset(%GatingCondition{}, attrs)

      case Ecto.Changeset.apply_action(changeset, :insert) do
        {:ok, gate} ->
          row =
            gate
            |> Map.from_struct()
            |> Map.take([
              :type,
              :graded_resource_policy,
              :resource_id,
              :section_id,
              :user_id,
              :parent_id,
              :data
            ])
            |> Map.merge(%{inserted_at: now, updated_at: now})

          {:cont, {:ok, [row | rows]}}

        {:error, changeset} ->
          {:halt, {:error, changeset}}
      end
    end)
    |> case do
      {:ok, rows} -> {:ok, Enum.reverse(rows)}
      error -> error
    end
  end

  defp gate_data_attrs(nil), do: %{}
  defp gate_data_attrs(data), do: Map.from_struct(data)

  defp matches_condition_types?(_gating_condition, :all), do: true

  defp matches_condition_types?(%GatingCondition{type: type}, types) when is_list(types),
    do: type in types

  @doc """
  Returns the list of gating_conditions for a section, optionally restricted
  to only top-level conditions (i.e., not ones that are student exceptions)

  ## Examples

      iex> list_gating_conditions(123)
      [%GatingCondition{}, ...]

       iex> list_gating_conditions(123, true)
      [%GatingCondition{}, ...]

  """
  @spec list_gating_conditions(integer(), boolean()) :: [%GatingCondition{}]
  def list_gating_conditions(section_id, top_level_only \\ false) do
    filter_by_top_level =
      case top_level_only do
        true ->
          dynamic(
            [gc],
            is_nil(gc.parent_id)
          )

        _ ->
          true
      end

    query =
      GatingCondition
      |> where(^filter_by_top_level)
      |> where([gc], gc.section_id == ^section_id)

    Repo.all(query)
  end

  @doc """
  Returns the list of gating_conditions for a section, a user, and list of resource ids

  ## Examples

      iex> list_gating_conditions(123, 34, [1,2,3])
      [%GatingCondition{}, ...]

  """
  def list_gating_conditions(section_id, user_id, resource_ids) do
    from(gc in GatingCondition,
      where:
        gc.section_id == ^section_id and
          (is_nil(gc.user_id) or gc.user_id == ^user_id) and
          gc.resource_id in ^resource_ids
    )
    |> Repo.all()
  end

  @doc """
  Gets a single gating_condition.

  Raises `Ecto.NoResultsError` if the Gating condition does not exist.

  ## Examples

      iex> get_gating_condition!(123)
      %GatingCondition{}

      iex> get_gating_condition!(456)
      ** (Ecto.NoResultsError)

  """
  def get_gating_condition!(id), do: Repo.get!(GatingCondition, id)

  @doc """
  Creates a gating_condition.

  ## Examples

      iex> create_gating_condition(%{field: value})
      {:ok, %GatingCondition{}}

      iex> create_gating_condition(%{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def create_gating_condition(attrs \\ %{}) do
    %GatingCondition{}
    |> GatingCondition.changeset(attrs)
    |> Repo.insert()
  end

  @doc """
  Creates a gate and its enforcement index atomically under the section lifecycle
  lock. Student exceptions do not change the shared index and skip its rebuild.
  Request-facing callers must authorize the destination section first.
  """
  @spec create_gating_condition_with_index(map()) ::
          {:ok, %GatingCondition{}} | {:error, term()}
  def create_gating_condition_with_index(attrs) do
    %GatingCondition{}
    |> GatingCondition.changeset(attrs)
    |> persist_gate_with_index(:insert)
  end

  @doc """
  Updates a gate and its enforcement index atomically under the section lifecycle
  lock. Moving a gate to another section is not supported. Callers must authorize
  the section before invoking this persistence operation. The index is rebuilt
  only when the gate's top-level resource membership changes, not for changes to
  its condition, dates, or student exception configuration.
  """
  @spec update_gating_condition_with_index(%GatingCondition{}, map()) ::
          {:ok, %GatingCondition{}} | {:error, term()}
  def update_gating_condition_with_index(%GatingCondition{} = gate, attrs) do
    gate
    |> GatingCondition.changeset(attrs)
    |> Ecto.Changeset.validate_change(:section_id, fn :section_id, section_id ->
      case section_id == gate.section_id do
        true -> []
        false -> [section_id: "cannot move a gate to another section"]
      end
    end)
    |> persist_gate_with_index(:update, attrs)
  end

  @doc """
  Deletes a gate (and any child exceptions) and refreshes its index atomically
  under the section lifecycle lock. Deleting a student exception leaves the
  shared index unchanged. Callers must authorize the section first.
  """
  @spec delete_gating_condition_with_index(%GatingCondition{}) ::
          {:ok, %GatingCondition{}, non_neg_integer()} | {:error, term()}
  def delete_gating_condition_with_index(%GatingCondition{} = gate) do
    with_gating_index(gate.section_id, gate.id, :delete, &delete_gating_condition/1)
  end

  defp persist_gate_with_index(changeset, operation, attrs \\ %{})

  defp persist_gate_with_index(%Ecto.Changeset{valid?: false} = changeset, _operation, _attrs),
    do: {:error, changeset}

  defp persist_gate_with_index(changeset, operation, attrs) do
    section_id = Ecto.Changeset.get_field(changeset, :section_id)

    with_gating_index(section_id, changeset.data.id, operation, fn current_gate ->
      case operation do
        :insert -> Repo.insert(changeset)
        :update -> current_gate |> GatingCondition.changeset(attrs) |> Repo.update()
      end
    end)
  end

  defp with_gating_index(section_id, gate_id, operation, mutation) do
    Repo.transaction(fn ->
      section = SectionResourceMigration.lock_section!(section_id)

      # Read membership under the lock, rather than relying on a caller's stale
      # gate struct. Apply only the requested changes to that current row.
      before_gate =
        case gate_id do
          nil ->
            nil

          id ->
            case Repo.get_by(GatingCondition, id: id, section_id: section_id) do
              nil -> Repo.rollback(:gating_condition_not_found)
              gate -> gate
            end
        end

      case mutation.(before_gate) do
        result when elem(result, 0) == :ok ->
          after_gate =
            case operation do
              :delete -> nil
              _ -> elem(result, 1)
            end

          case indexed_resource(before_gate) == indexed_resource(after_gate) do
            true ->
              result

            false ->
              case rebuild_resource_gating_index(section) do
                {:ok, _section} -> result
                {:error, reason} -> Repo.rollback(reason)
              end
          end

        {:error, reason} ->
          Repo.rollback(reason)
      end
    end)
    |> case do
      {:ok, result} -> result
      {:error, reason} -> {:error, reason}
    end
  end

  defp indexed_resource(%GatingCondition{parent_id: nil, resource_id: resource_id}),
    do: resource_id

  defp indexed_resource(_gate), do: nil

  @doc """
  Updates a gating_condition.

  ## Examples

      iex> update_gating_condition(gating_condition, %{field: new_value})
      {:ok, %GatingCondition{}}

      iex> update_gating_condition(gating_condition, %{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def update_gating_condition(%GatingCondition{} = gating_condition, attrs) do
    gating_condition
    |> GatingCondition.changeset(attrs)
    |> Repo.update()
  end

  @doc """
  Deletes a gating_condition, including any student-specific exceptions.

  ## Examples

      iex> delete_gating_condition(gating_condition)
      {:ok, %GatingCondition{}, 1}

      iex> delete_gating_condition(gating_condition_with_exceptions)
      {:ok, %GatingCondition{}, 5}

      iex> delete_gating_condition(gating_condition)
      {:error, %Ecto.Changeset{}}

  """
  def delete_gating_condition(%GatingCondition{id: id, parent_id: nil} = gating_condition) do
    case from(gc in GatingCondition, where: gc.id == ^id or gc.parent_id == ^id)
         |> Repo.delete_all() do
      {0, _} -> {:error, "Could not delete gating condition"}
      {count, _} -> {:ok, gating_condition, count}
    end
  end

  def delete_gating_condition(%GatingCondition{} = gating_condition) do
    case Repo.delete(gating_condition) do
      {:ok, gc} -> {:ok, gc, 1}
      e -> e
    end
  end

  @doc """
  Returns an `%Ecto.Changeset{}` for tracking gating_condition changes.

  ## Examples

      iex> change_gating_condition(gating_condition)
      %Ecto.Changeset{data: %GatingCondition{}}

  """
  def change_gating_condition(%GatingCondition{} = gating_condition, attrs \\ %{}) do
    GatingCondition.changeset(gating_condition, attrs)
  end

  @doc """
  Updates a sections resource gating index
  """
  def update_resource_gating_index(%Section{} = section) do
    section
    |> Sections.update_section(%{
      resource_gating_index: generate_resource_gating_index(section)
    })
  end

  @doc """
  Rebuilds the enforcement index from persisted section resources and gates.

  Intended for lifecycle creation and atomic gate edits, where the resource depot
  may not yet exist or reflect in-transaction writes. The caller must hold the
  section lifecycle lock inside a transaction. Ordinary delivery reads continue
  to use the depot-backed `generate_resource_gating_index/1`.
  """
  @spec rebuild_resource_gating_index(%Section{}) :: {:ok, %Section{}} | {:error, term()}
  def rebuild_resource_gating_index(%Section{} = section) do
    resources =
      from(sr in SectionResource,
        where: sr.section_id == ^section.id,
        select: %{id: sr.id, resource_id: sr.resource_id, children: sr.children}
      )
      |> Repo.all()
      |> Map.new(&{&1.id, &1})

    gated_resources =
      section.id
      |> list_gating_conditions(true)
      |> Map.new(&{&1.resource_id, true})

    index =
      case gating_hierarchy(section.root_section_resource_id, resources, MapSet.new()) do
        nil -> %{}
        hierarchy -> Hierarchy.gated_ancestry_map(hierarchy, gated_resources)
      end

    Sections.update_section(section, %{resource_gating_index: index})
  end

  defp gating_hierarchy(id, resources, ancestors) do
    case {Map.get(resources, id), MapSet.member?(ancestors, id)} do
      {nil, _} ->
        nil

      {_, true} ->
        nil

      {resource, false} ->
        ancestors = MapSet.put(ancestors, id)

        children =
          resource.children
          |> List.wrap()
          |> Enum.map(&gating_hierarchy(&1, resources, ancestors))
          |> Enum.reject(&is_nil/1)

        %HierarchyNode{resource_id: resource.resource_id, children: children}
    end
  end

  @doc """
  Returns a resource gating index for a particular section hierarchy

  A resource gating index is a map from resource_id to a list of resource_ids.
  The resource_ids in the list represent all hierarchy parent resources which
  have gating conditions associated with them
  """
  def generate_resource_gating_index(%Section{id: section_id} = section) do
    hierarchy = SectionResourceDepot.get_delivery_resolver_full_hierarchy(section)

    gated_resource_id_map =
      list_gating_conditions(section_id)
      |> Enum.reduce(%{}, fn rc, acc -> Map.put(acc, rc.resource_id, true) end)

    Hierarchy.gated_ancestry_map(hierarchy, gated_resource_id_map)
  end

  @doc """
  Returns true if all gating conditions pass for a resource and it's ancestors
  """
  def blocked_by(
        section,
        user,
        resource_id
      )
      when is_integer(resource_id),
      do: blocked_by(section, user, Integer.to_string(resource_id))

  def blocked_by(
        %Section{id: section_id, resource_gating_index: resource_gating_index} = section,
        %User{id: user_id} = user,
        resource_id
      ) do
    context = ConditionContext.init(user, section)

    if Map.has_key?(resource_gating_index, resource_id) do
      list_gating_conditions(section_id, user_id, Map.get(resource_gating_index, resource_id))
      |> blocks_access(context)
    else
      []
    end
  end

  @doc "Tests whether any candidate resource passes its own and its ancestors' gates."
  def any_unblocked?(_section, _user, []), do: false

  def any_unblocked?(%Section{} = section, %User{} = user, resource_ids) do
    gate_ids_by_resource =
      Enum.map(resource_ids, &Map.get(section.resource_gating_index, Integer.to_string(&1), []))

    if [] in gate_ids_by_resource do
      true
    else
      gate_ids = gate_ids_by_resource |> List.flatten() |> Enum.uniq()

      conditions =
        section.id
        |> list_gating_conditions(user.id, gate_ids)
        |> Enum.group_by(& &1.resource_id)

      gate_ids_by_resource
      |> Enum.reduce_while(ConditionContext.init(user, section), fn ids, context ->
        case ids |> Enum.flat_map(&Map.get(conditions, &1, [])) |> evaluate_gates(context) do
          {_, []} -> {:halt, true}
          {context, _} -> {:cont, context}
        end
      end)
      |> Kernel.==(true)
    end
  end

  # Returns true if the gating condition passes
  defp evaluate_condition(
         %GatingCondition{type: type} = gating_condition,
         %ConditionContext{} = context
       ) do
    ConditionTypes.types()
    |> Enum.find(fn {_name, ct} -> ct.type() == type end)
    |> then(fn {_name, ct} -> ct.evaluate(gating_condition, context) end)
  end

  @doc """
  From a collection of gating conditions, return the conditions that block access to
  the resource.  This takes into account user-specific overrides.
  """
  def blocks_access(gating_conditions, %ConditionContext{} = context) do
    {_, blocks} = evaluate_gates(gating_conditions, context)
    blocks
  end

  defp evaluate_gates(gating_conditions, context) do
    # Get the set of user-specific conditions, if any.  Map them by their parent_id
    # (which is the id of the parent user-wide condition)
    user_specific_map =
      Enum.reduce(gating_conditions, %{}, fn gc, m ->
        if is_nil(gc.parent_id) do
          m
        else
          Map.put(m, gc.parent_id, gc)
        end
      end)

    Enum.reduce(gating_conditions, {context, []}, fn gc, {context, blocks} ->
      # Consider only the user-wide conditions
      if is_nil(gc.user_id) do
        # But allow a user-specific condition to override
        condition =
          case Map.get(user_specific_map, gc.id) do
            nil -> gc
            user_specific -> user_specific
          end

        case evaluate_condition(condition, context) do
          {true, context} -> {context, blocks}
          {false, context} -> {context, [condition | blocks]}
        end
      else
        {context, blocks}
      end
    end)
  end

  @doc """
  Returns a list of reasons why one or more gating conditions blocked access
  """
  def details(
        blocking_gates,
        format_datetime: format_datetime
      )
      when is_list(blocking_gates) do
    Enum.map(blocking_gates, fn gc -> details(gc, format_datetime: format_datetime) end)
  end

  def details(%GatingCondition{type: type} = gating_condition, format_datetime: format_datetime) do
    ConditionTypes.types()
    |> Enum.find(fn {_name, ct} -> ct.type() == type end)
    |> then(fn {_name, ct} ->
      ct.details(gating_condition, format_datetime: format_datetime)
    end)
  end

  @doc """
  Returns a map of resource_id -> boolean indicating which resources are used as source pages
  in gating conditions for a given section.
  """
  def source_page_resource_map(section_id) do
    from(gc in GatingCondition,
      where: gc.section_id == ^section_id,
      where: not is_nil(gc.data),
      select: fragment("?->>'resource_id'", gc.data)
    )
    |> Repo.all()
    |> Enum.reject(&is_nil/1)
    |> Enum.map(&String.to_integer/1)
    |> MapSet.new()
    |> then(fn resource_ids ->
      # Create a map where all resource IDs in the set are true, others are false
      # We'll use this as a lookup map
      resource_ids
    end)
  end
end
