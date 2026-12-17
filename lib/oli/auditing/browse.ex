defmodule Oli.Auditing.Browse do
  @moduledoc """
  The queries behind the Audit Log list and search. The LiveView and its table model run no
  query of their own; everything that reads `audit_log_events` for browsing is here.

  The history can be very large, so every shape below was chosen by measuring it on 1M and
  10M rows. The numbers, and the shapes that failed, are in
  `docs/exec-plans/current/features/audit-log-expansion/evidence/pr-07-audit-log-queries.md`.

  ## Filters

  Every filter in `Oli.Auditing.BrowseOptions` is an AND on an indexed column:

    * families and the event become `event_type = ANY(types)`, so the planner sees each type's
      frequency (one branch per type hid it and read every partition for a rare type);
    * dates bound `inserted_at`, the partition key, as UTC days;
    * project, section, actor, and affected use their `(column, inserted_at)` indexes;
    * the operation uses the `(operation_id, event_key)` index.

  Rows are ordered by `inserted_at` and `id` in the chosen direction, with `LIMIT` and
  `OFFSET`. They load every field the page shows, which leaves out `search_text`.

  ## Text search

  Text matches the stored search text (`search_vector`), and also the events of the accounts,
  projects, and sections whose current name, email, title, or slug matches
  (`Oli.Auditing.Browse.Identities`; `search_identities/1` resolves them once for a caller
  that reuses them). A single query with `OR` reads the whole history when
  matches are sparse, so the rows query combines one branch per predicate with `UNION ALL`:

    * **the text branch** - a probe first counts the text matches through the GIN index,
      capped at 10,001. Up to the cap, the matches are collected in a `MATERIALIZED`
      CTE and sorted; past it, they are dense, and the branch walks the time index and stops
      at the end of the page. Without the probe the planner guesses, and a guess that walks
      the time index for a rare term reads every partition;
    * **one branch per resolved ID and column** - a `LATERAL` subquery reads that ID's newest
      rows through the column's `(column, inserted_at)` index.

  Each branch keeps the other filters and returns at most `offset + limit` keys. The union is
  deduplicated, ordered, and paged, then joined back to load the page's rows.

  ## Count

  The count stops at the cap (`LIMIT cap + 1`), so a broad filter never counts the whole
  history. With text, it uses the plain `OR` predicate: without ordering, PostgreSQL combines
  the indexes with a bitmap and stops at the cap.

  ## Operation sizes

  `operation_sizes/1` counts, for the operation IDs of a page, how many events each one
  recorded, in one grouped query through the `(operation_id, event_key)` index.

  ## Custom plans

  Every query runs in a transaction with `SET LOCAL plan_cache_mode = force_custom_plan`.
  Ecto prepares statements, and after a few executions PostgreSQL may switch to a generic
  plan, which does not see the values; that blindness is what made the slow shapes slow.
  """

  import Ecto.Query, warn: false

  alias Oli.Auditing.{BrowseOptions, EventCatalog, LogEvent}
  alias Oli.Auditing.Browse.{Identities, TextQuery}
  alias Oli.Repo
  alias Oli.Repo.Paging

  @count_cap 10_000
  @probe_cap 10_000

  @id_columns [
    users: [:user_id, :affected_user_id],
    authors: [:author_id, :affected_author_id],
    projects: [:project_id],
    sections: [:section_id]
  ]

  @doc """
  Returns the accounts, projects, and sections that `text_search` names
  (`Oli.Auditing.Browse.Identities`), or `nil` when it has nothing to search.

  `events/3` and `count/3` take the result, so a caller that resolves a search once can
  reuse it for the rows, the count, and every page of the same search.
  """
  @spec search_identities(String.t() | nil) :: Identities.t() | nil
  def search_identities(text_search) do
    case TextQuery.terms(text_search) do
      :empty -> nil
      {:ok, tsquery, tokens} -> with_custom_plans(fn -> Identities.resolve(tokens, tsquery) end)
    end
  end

  @doc """
  Returns the page of events matching `options`, ordered by `inserted_at` and `id` in
  `options.direction`.

  A text search uses `identities` from `search_identities/1`; with `nil` it resolves them.
  """
  @spec events(BrowseOptions.t(), Paging.t(), Identities.t() | nil) :: [LogEvent.t()]
  def events(%BrowseOptions{} = options, %Paging{offset: offset, limit: limit}, identities \\ nil) do
    with_custom_plans(fn ->
      case TextQuery.terms(options.text_search) do
        :empty ->
          options
          |> filtered()
          |> ordered(options.direction)
          |> page(offset, limit)
          |> shown_fields()
          |> Repo.all()

        {:ok, tsquery, tokens} ->
          ids = identities || Identities.resolve(tokens, tsquery)
          search_page(options, tsquery, ids, offset, limit)
      end
    end)
  end

  @doc """
  Counts the events matching `options`, stopping at `cap`.

  Returns `{:exact, n}` up to the cap and `{:at_least, cap}` past it. A text search uses
  `identities` as `events/3` does.
  """
  @spec count(BrowseOptions.t(), pos_integer(), Identities.t() | nil) ::
          {:exact, non_neg_integer()} | {:at_least, pos_integer()}
  def count(%BrowseOptions{} = options, cap \\ @count_cap, identities \\ nil) do
    query =
      case TextQuery.terms(options.text_search) do
        :empty ->
          filtered(options)

        {:ok, tsquery, tokens} ->
          ids = identities || Identities.resolve(tokens, tsquery)
          options |> filtered() |> where(^text_or_ids(tsquery, ids))
      end

    n = with_custom_plans(fn -> capped_count(query, cap) end)

    case n > cap do
      true -> {:at_least, cap}
      false -> {:exact, n}
    end
  end

  @doc """
  Returns how many events each of `operation_ids` recorded, only for the operations that
  recorded more than one.
  """
  @spec operation_sizes([Ecto.UUID.t()]) :: %{optional(Ecto.UUID.t()) => pos_integer()}
  def operation_sizes([]), do: %{}

  def operation_sizes(operation_ids) when is_list(operation_ids) do
    ids = Enum.uniq(operation_ids)

    with_custom_plans(fn ->
      from(e in LogEvent,
        where: e.operation_id in ^ids,
        group_by: e.operation_id,
        having: count() > 1,
        select: {e.operation_id, count()}
      )
      |> Repo.all()
      |> Map.new()
    end)
  end

  # -- Filters ---------------------------------------------------------------------------------

  defp filtered(%BrowseOptions{} = options) do
    from(e in LogEvent, as: :event)
    |> where(^event_types(options))
    |> where(^actor_type(options.actor_type))
    |> where(^date_range(options.date_from, options.date_to))
    |> where(^column(:project_id, options.project_id))
    |> where(^column(:section_id, options.section_id))
    |> where(^account(:actor, options.actor))
    |> where(^account(:affected, options.affected))
    |> where(^column(:operation_id, options.operation_id))
  end

  defp event_types(%BrowseOptions{families: [], event_type: nil}), do: true

  defp event_types(%BrowseOptions{families: families, event_type: event_type}) do
    family_types = Enum.flat_map(families, &EventCatalog.family_events/1)

    types =
      case {family_types, event_type} do
        {types, nil} -> types
        {[], event} -> [event]
        {types, event} -> Enum.filter(types, &(&1 == event))
      end

    dynamic([event: e], e.event_type in ^types)
  end

  defp actor_type(nil), do: true
  defp actor_type(:user), do: dynamic([event: e], not is_nil(e.user_id))
  defp actor_type(:author), do: dynamic([event: e], not is_nil(e.author_id))
  defp actor_type(:system), do: dynamic([event: e], e.actor_type == :system)

  defp date_range(from, to) do
    lower =
      case from do
        nil -> true
        date -> dynamic([event: e], e.inserted_at >= ^day_start(date))
      end

    case to do
      nil -> lower
      date -> dynamic([event: e], ^lower and e.inserted_at < ^day_start(Date.add(date, 1)))
    end
  end

  defp day_start(date), do: DateTime.new!(date, ~T[00:00:00.000000], "Etc/UTC")

  defp column(_column, nil), do: true
  defp column(column, id), do: dynamic([event: e], field(e, ^column) == ^id)

  defp account(_role, nil), do: true
  defp account(:actor, {:user, id}), do: column(:user_id, id)
  defp account(:actor, {:author, id}), do: column(:author_id, id)
  defp account(:affected, {:user, id}), do: column(:affected_user_id, id)
  defp account(:affected, {:author, id}), do: column(:affected_author_id, id)

  defp ordered(query, :asc), do: order_by(query, [event: e], asc: e.inserted_at, asc: e.id)
  defp ordered(query, :desc), do: order_by(query, [event: e], desc: e.inserted_at, desc: e.id)

  defp page(query, offset, limit), do: query |> offset(^offset) |> limit(^limit)

  # -- Text search -----------------------------------------------------------------------------

  defp text_match(tsquery),
    do: dynamic([event: e], fragment("? @@ to_tsquery('simple', ?)", e.search_vector, ^tsquery))

  defp text_or_ids(tsquery, ids) do
    Enum.reduce(id_predicates(ids), text_match(tsquery), fn {column, values}, acc ->
      dynamic([event: e], ^acc or field(e, ^column) in ^values)
    end)
  end

  defp id_predicates(ids) do
    for {kind, columns} <- @id_columns,
        values = Map.fetch!(ids, kind),
        values != [],
        column <- columns,
        do: {column, values}
  end

  defp search_page(options, tsquery, ids, offset, limit) do
    reach = offset + limit
    base = filtered(options)
    text_query = where(base, ^text_match(tsquery))

    {text_branch, text_cte} =
      case probe(text_query) do
        :few -> {few_text_branch(options.direction, reach), keys(text_query)}
        :many -> {text_query |> ordered(options.direction) |> limit(^reach) |> keys(), nil}
      end

    # A union's first query lends its ORDER BY and LIMIT to the whole union, so the text
    # branch is wrapped to keep them its own.
    union =
      Enum.reduce(
        id_predicates(ids),
        from(t in subquery(text_branch), select: %{id: t.id, inserted_at: t.inserted_at}),
        fn {column, values}, acc ->
          union_all(acc, ^id_branch(base, column, values, options.direction, reach))
        end
      )

    page_keys =
      from(k in subquery(union),
        as: :event,
        distinct: true,
        select: %{id: k.id, inserted_at: k.inserted_at}
      )
      |> ordered(options.direction)
      |> page(offset, limit)

    from(e in LogEvent,
      as: :event,
      join: k in subquery(page_keys),
      on: k.id == e.id and k.inserted_at == e.inserted_at
    )
    |> ordered(options.direction)
    |> with_text_cte(text_cte)
    |> shown_fields()
    |> Repo.all()
  end

  defp probe(text_query) do
    case capped_count(text_query, @probe_cap) > @probe_cap do
      true -> :many
      false -> :few
    end
  end

  # The CTE is attached to the outer query; the branch only reads it.
  defp few_text_branch(direction, reach) do
    from(t in "audit_text_matches", as: :event)
    |> ordered(direction)
    |> limit(^reach)
    |> select([event: e], %{id: e.id, inserted_at: e.inserted_at})
  end

  defp with_text_cte(query, nil), do: query

  defp with_text_cte(query, text_keys),
    do: with_cte(query, "audit_text_matches", as: ^text_keys, materialized: true)

  defp id_branch(base, column, values, direction, reach) do
    branch =
      base
      |> where([event: e], field(e, ^column) == parent_as(:key).id)
      |> ordered(direction)
      |> limit(^reach)
      |> keys()

    from(k in fragment("SELECT unnest(?::bigint[]) AS id", ^values),
      as: :key,
      inner_lateral_join: b in subquery(branch),
      on: true,
      select: %{id: b.id, inserted_at: b.inserted_at}
    )
  end

  # Reads at most `cap + 1` matching IDs and counts them, so it stops reading past the cap.
  defp capped_count(query, cap) do
    from(e in subquery(query |> limit(^(cap + 1)) |> select([e], %{id: e.id})), select: count())
    |> Repo.one()
  end

  # The page never shows `search_text`, the searchable copy of each event's text, so it is not
  # loaded: it would only sit in the LiveView's memory. The struct keeps its default, "".
  defp shown_fields(query),
    do:
      select(
        query,
        [event: e],
        struct(e, ^(LogEvent.__schema__(:query_fields) -- [:search_text]))
      )

  defp keys(query), do: select(query, [event: e], %{id: e.id, inserted_at: e.inserted_at})

  defp with_custom_plans(fun) do
    {:ok, result} =
      Repo.transaction(fn ->
        Repo.query!("SET LOCAL plan_cache_mode = force_custom_plan")
        fun.()
      end)

    result
  end
end
