defmodule Oli.Delivery.Paywall.PaymentCodeBatches do
  @moduledoc """
  Read queries and CSV export for payment code batch management.

  Every function takes a scope assigned by the server, never by request parameters:

    * `{:template, template_id}` - only the batches the template owns (`payment_code_batches.section_id`)
    * `:global` - batches of every template

  Batch ownership is authoritative: a code belongs to its batch even when an enrollment transfer
  moved its payment to a course section, so membership is never inferred from
  `payments.section_id`. The student and course section of a redeemed code come from the
  redeeming enrollment.

  Code statuses are derived in SQL, the same way for rows, counts and exports:

    * `:unused` - deferred, enabled, with no enrollment and no application date
    * `:deactivated` - deferred, disabled, with no enrollment and no application date
    * `:redeemed` - deferred, with both an enrollment and an application date
    * `:invalidated` - an invalidated code payment
    * `:inconsistent` - anything else, e.g. a deferred code with only one of the redemption
      fields; it is never counted as unused

  A batch's total counts every code, so redeemed plus unused can be less than the total.

  Criteria (`criteria` arguments) are one map shared by the batch list, the code table and the
  export, built by `search_criteria/1`: `%{}` matches everything, and `%{text_search: text}`
  matches, in the batch list, batches whose name contains the text or that hold a code containing
  it, and in a batch's codes, the codes containing it. Codes are compared as `code_query/1`
  normalizes them.
  """

  import Ecto.Query, warn: false

  alias Oli.Accounts.{Author, User}
  alias Oli.Delivery.Paywall.{Payment, PaymentCodeBatch}
  alias Oli.Delivery.Sections.{Enrollment, Section}
  alias Oli.Repo
  alias Oli.Repo.{Paging, Sorting}

  @type scope :: {:template, integer()} | :global

  @maximum_bigint 9_223_372_036_854_775_807
  @export_rows_per_fetch 1_000
  @export_timeout :timer.minutes(5)
  @not_available "Not available"
  @maximum_search_length 255

  @batch_sort_fields [
    :name,
    :total_codes,
    :redeemed_count,
    :unused_count,
    :created_at,
    :created_by
  ]
  @code_sort_fields [:code, :status, :redeemed_by, :redeemed_for]

  @statuses %{
    "unused" => :unused,
    "deactivated" => :deactivated,
    "redeemed" => :redeemed,
    "invalidated" => :invalidated,
    "inconsistent" => :inconsistent
  }

  defmacrop code_status(payment) do
    quote do
      fragment(
        """
        CASE
          WHEN ? = 'invalidated' THEN 'invalidated'
          WHEN ? <> 'deferred' THEN 'inconsistent'
          WHEN ? IS NOT NULL AND ? IS NOT NULL THEN 'redeemed'
          WHEN ? IS NOT NULL OR ? IS NOT NULL THEN 'inconsistent'
          WHEN ? THEN 'unused'
          ELSE 'deactivated'
        END
        """,
        unquote(payment).type,
        unquote(payment).type,
        unquote(payment).enrollment_id,
        unquote(payment).application_date,
        unquote(payment).enrollment_id,
        unquote(payment).application_date,
        unquote(payment).code_enabled
      )
    end
  end

  # The name shown for an author or a user: "Given Family" when both are known, otherwise the
  # full name, otherwise whichever part is known. Display and sorting both use this expression.
  defmacrop display_name(name, given_name, family_name) do
    quote do
      fragment(
        """
        CASE
          WHEN NULLIF(btrim(?), '') IS NOT NULL AND NULLIF(btrim(?), '') IS NOT NULL
            THEN btrim(?) || ' ' || btrim(?)
          ELSE COALESCE(NULLIF(btrim(?), ''), NULLIF(btrim(?), ''), NULLIF(btrim(?), ''))
        END
        """,
        unquote(given_name),
        unquote(family_name),
        unquote(given_name),
        unquote(family_name),
        unquote(name),
        unquote(given_name),
        unquote(family_name)
      )
    end
  end

  @doc """
  The batch fields that `browse_batches/3` can sort by.
  """
  @spec batch_sort_fields() :: [atom()]
  def batch_sort_fields, do: @batch_sort_fields

  @doc """
  The code fields that `browse_codes/5` can sort by.
  """
  @spec code_sort_fields() :: [atom()]
  def code_sort_fields, do: @code_sort_fields

  @doc """
  Builds the criteria map for a search typed by an admin: `%{text_search: text}` with the text
  trimmed, cut to #{@maximum_search_length} characters and trimmed again, or `%{}` when nothing
  remains or the value is not text. The second trim keeps the result stable: building criteria
  from the text of earlier criteria gives the same criteria.
  """
  @spec search_criteria(term()) :: map()
  def search_criteria(text) when is_binary(text) do
    case text
         |> String.trim()
         |> String.slice(0, @maximum_search_length)
         |> String.trim_trailing() do
      "" -> %{}
      text -> %{text_search: text}
    end
  end

  def search_criteria(_text), do: %{}

  @doc """
  The text of a payment code search as codes are stored and shown, normalized the way a code is
  read before redemption: separators (`-`) removed, upper case, `O` read as `0` and `I` or `L`
  as `1`. Returns nil when the result is empty or holds a character that no code can contain
  (anything outside Crockford's Base 32 alphabet, such as spaces or `%`), so the text matches no
  code.
  """
  @spec code_query(String.t()) :: String.t() | nil
  def code_query(text) when is_binary(text) do
    query =
      text
      |> String.replace("-", "")
      |> String.upcase()
      |> String.replace("O", "0")
      |> String.replace(["I", "L"], "1")

    if Regex.match?(~r/\A[0-9A-HJKMNP-TV-Z]+\z/, query), do: query
  end

  @doc """
  Returns one page of the batches in `scope` that match `criteria` (see `search_criteria/1`), and
  how many match.

  Each row is a batch summary as described in `get_batch/2`, plus `:matching_codes`: how many of
  the batch's codes contain the searched text (zero for a batch found only by its name, and
  without a search). The other counts always describe the whole batch. Rows are sorted by
  `sorting.field` (one of `batch_sort_fields/0`; any other field sorts by creation time) with the
  batch id as the tie-breaker. Batches without a creation time or creator sort last in both
  directions.

  Returns `%{rows: [map()], total_count: non_neg_integer()}`.
  """
  @spec browse_batches(scope(), map(), Paging.t(), Sorting.t()) :: %{
          rows: [map()],
          total_count: non_neg_integer()
        }
  def browse_batches(scope, criteria, %Paging{limit: limit, offset: offset}, %Sorting{} = sorting) do
    opts = search_query_options(criteria)

    total_count =
      from(b in PaymentCodeBatch, as: :batch)
      |> scope_batches(scope)
      |> filter_batches(criteria)
      |> Repo.aggregate(:count, opts)

    rows =
      batch_summary_query(scope)
      |> filter_batches(criteria)
      |> sort_batches(sorting)
      |> limit(^limit)
      |> offset(^offset)
      |> Repo.all(opts)

    matching = count_matching_codes(scope, rows, criteria, opts)

    %{
      rows: Enum.map(rows, &finalize_batch(&1, Map.get(matching, &1.id, 0))),
      total_count: total_count
    }
  end

  @doc """
  Returns the summary of batch `batch_id` when it belongs to `scope`.

  The summary is a map with the batch's `:id`, `:name`, `:source`, `:created_at` and
  `:created_by_name` (nil when unknown), its `:template` (a map with `:id`, `:title`, `:slug` and
  `:amount`, the template's current cost; nil when the template was deleted), and the
  `:total_codes`, `:redeemed_count` and `:unused_count` counts of its codes.

  Returns `{:ok, summary}`, or `{:error, :not_found}` when the id is not a positive integer or no
  such batch belongs to the scope.
  """
  @spec get_batch(scope(), term()) :: {:ok, map()} | {:error, :not_found}
  def get_batch(scope, batch_id)
      when is_integer(batch_id) and batch_id > 0 and
             batch_id <= @maximum_bigint do
    batch_summary_query(scope)
    |> where([batch: b], b.id == ^batch_id)
    |> Repo.one()
    |> case do
      nil -> {:error, :not_found}
      batch -> {:ok, finalize_batch(batch, 0)}
    end
  end

  def get_batch(_scope, _batch_id), do: {:error, :not_found}

  @doc """
  Returns the summary of batch `batch_id` (see `get_batch/2`) with one page of its codes that
  match `criteria`, and how many match.

  Returns `{:ok, %{batch: summary, rows: [map()], total_count: count}}`, or
  `{:error, :not_found}` when the batch does not belong to `scope`. Each row is a code as
  described in `stream_export/4`'s rows. Rows are sorted by `sorting.field` (one of
  `code_sort_fields/0`; any other field sorts by the formatted code) with the payment id as the
  tie-breaker. Without criteria, the count is the summary's total, so no separate count runs.
  """
  @spec browse_codes(scope(), term(), map(), Paging.t(), Sorting.t()) ::
          {:ok, %{batch: map(), rows: [map()], total_count: non_neg_integer()}}
          | {:error, :not_found}
  def browse_codes(
        scope,
        batch_id,
        criteria,
        %Paging{limit: limit, offset: offset},
        %Sorting{} = sorting
      ) do
    with {:ok, batch} <- get_batch(scope, batch_id) do
      query = codes_query(scope, batch.id, criteria)
      opts = search_query_options(criteria)

      rows =
        query
        |> sort_codes(sorting)
        |> limit(^limit)
        |> offset(^offset)
        |> Repo.all(opts)
        |> Enum.map(&finalize_code/1)

      total_count =
        if criteria == %{}, do: batch.total_codes, else: Repo.aggregate(query, :count, opts)

      {:ok, %{batch: batch, rows: rows, total_count: total_count}}
    end
  end

  @doc """
  Calls `consume` with the summary of batch `batch_id` and a lazy stream of every code of that
  batch that matches `criteria`, in creation order, and returns `{:ok, result}` with the value
  `consume` returns. Returns `{:error, :not_found}`, without calling `consume`, when the batch does
  not belong to `scope`. Database errors raise.

  The summary and code cursor both enforce `scope` and use the same repeatable-read snapshot.
  A concurrent transfer therefore appears either before or after the entire export. The cursor
  fetches #{@export_rows_per_fetch} rows at a time. `consume` must enumerate it before returning.

  The export sets the isolation level of its own transaction, so it must not run inside another
  transaction that has already queried the database (PostgreSQL then refuses the change and the
  call raises), unless that transaction is itself repeatable read.

  Each code is a map with `:id`, `:code` (the formatted payment code), `:status` (see the module
  documentation), `:amount` (the code's original value, a `Money`), `:redeemed_on` (the
  application date) and, from the redeeming enrollment, `:student` (a map with `:id` and `:name`)
  and `:section` (a map with `:id`, `:slug`, `:title` and `:status`); the last three are nil for
  codes that were not redeemed.
  """
  @spec stream_export(scope(), term(), map(), (map(), Enumerable.t() -> result)) ::
          {:ok, result} | {:error, :not_found}
        when result: term()
  def stream_export(scope, batch_id, criteria, consume) do
    Repo.transaction(
      fn ->
        Repo.query!("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ")

        case get_batch(scope, batch_id) do
          {:ok, batch} ->
            codes =
              codes_query(scope, batch.id, criteria)
              |> order_by([payment: p], asc: p.id)
              |> Repo.stream([max_rows: @export_rows_per_fetch] ++ search_query_options(criteria))
              |> Stream.map(&finalize_code/1)

            consume.(batch, codes)

          {:error, :not_found} ->
            Repo.rollback(:not_found)
        end
      end,
      timeout: @export_timeout
    )
  end

  @doc """
  Writes `codes`, codes of `batch` as streamed by `stream_export/4`, to a new CSV file at `path`:
  the `csv_headers/0` row, then one `csv_row/2` per code.

  Returns `{:ok, rows}`, the number of codes written, or `{:error, reason}` when the file cannot
  be created or written; writing stops at the first failure.
  """
  @spec write_csv(Path.t(), map(), Enumerable.t()) :: {:ok, non_neg_integer()} | {:error, term()}
  def write_csv(path, batch, codes) do
    result =
      File.open(path, [:write, :binary], fn file ->
        [csv_headers()]
        |> Stream.concat(Stream.map(codes, &csv_row(batch, &1)))
        |> CSV.encode()
        |> Enum.reduce_while({:ok, -1}, fn line, {:ok, rows} ->
          # IO.binwrite/2 raises on a failed write; :file.write/2 returns the error.
          case :file.write(file, line) do
            :ok -> {:cont, {:ok, rows + 1}}
            {:error, reason} -> {:halt, {:error, reason}}
          end
        end)
      end)

    case result do
      {:ok, written} -> written
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Returns the CSV header row of `csv_row/2`.
  """
  @spec csv_headers() :: [String.t()]
  def csv_headers do
    [
      "Payment code",
      "Status",
      "Template",
      "Batch ID",
      "Batch name",
      "Batch created (UTC)",
      "Batch created by",
      "Code amount",
      "Code currency",
      "Redeemed by",
      "Redeemed on (UTC)",
      "Redeemed for"
    ]
  end

  @doc """
  Returns the CSV cells of `code`, a code of `batch` as returned by `stream_export/4`.

  Redemption cells are empty for codes that were not redeemed. Batch metadata that was never
  recorded, such as the creation time and creator of historical batches, reads "Not available".
  Every cell that a spreadsheet could read as a formula is prefixed with an apostrophe.
  """
  @spec csv_row(map(), map()) :: [String.t()]
  def csv_row(batch, code) do
    [
      code.code,
      status_label(code.status),
      template_label(batch),
      Integer.to_string(batch.id),
      batch.name,
      utc_timestamp(batch.created_at) || @not_available,
      creator_label(batch),
      money_amount(code.amount),
      money_currency(code.amount),
      code.student && code.student.name,
      utc_timestamp(code.redeemed_on),
      code.section && code.section.title
    ]
    |> Enum.map(&csv_cell/1)
  end

  @doc """
  The readable label of a code status.
  """
  @spec status_label(atom()) :: String.t()
  def status_label(:unused), do: "Unused"
  def status_label(:deactivated), do: "Deactivated"
  def status_label(:redeemed), do: "Redeemed"
  def status_label(:invalidated), do: "Invalidated"
  def status_label(_), do: "Inconsistent"

  @doc """
  The label of the admin who created `batch`: the creator's name, "API" for a batch created
  through the payment API, or "Not available" when the creator was never recorded or was deleted.
  """
  @spec creator_label(map()) :: String.t()
  def creator_label(%{created_by_name: name}) when is_binary(name) and name != "", do: name
  def creator_label(%{source: :api}), do: "API"
  def creator_label(_batch), do: @not_available

  @doc """
  The title of the template that owns `batch`, or "Not available" when it was deleted.
  """
  @spec template_label(map()) :: String.t()
  def template_label(%{template: %{title: title}}) when is_binary(title), do: title
  def template_label(_batch), do: @not_available

  @doc """
  The label shown for batch metadata that was never recorded.
  """
  @spec not_available() :: String.t()
  def not_available, do: @not_available

  # ------------------------------------------------------------------
  # Queries

  # A SQL bind value can contain a complete redeemable payment code.
  defp search_query_options(%{text_search: _}), do: [log: false]
  defp search_query_options(_criteria), do: []

  defp scope_batches(query, {:template, template_id}) when is_integer(template_id),
    do: where(query, [batch: b], b.section_id == ^template_id)

  defp scope_batches(query, :global), do: query

  # EXISTS lists a batch once, however many of its codes match.
  defp filter_batches(query, %{text_search: text} = criteria) do
    matching_codes = batch_codes() |> filter_codes(criteria) |> select(1)

    where(
      query,
      [batch: b],
      ilike(b.name, ^"%#{escape_like(text)}%") or exists(matching_codes)
    )
  end

  defp filter_batches(query, _criteria), do: query

  defp filter_codes(query, %{text_search: text}), do: where(query, ^code_match(text))
  defp filter_codes(query, _criteria), do: query

  # Both forms find the query anywhere in the code's Crockford form. A query of three or more
  # characters is a LIKE that payments_code_trgm_index serves, so only candidate codes are read.
  # A shorter one has no trigram to look up: it is written with strpos, which that index cannot
  # serve, so it is checked on the codes of the batches being searched, read through their batch.
  defp code_match(text) do
    case code_query(text) do
      nil ->
        dynamic(false)

      query when byte_size(query) < 3 ->
        dynamic(
          [payment: p],
          fragment("strpos(crockford_base32_encode(?), ?) > 0", p.code, ^query)
        )

      # The query holds only Crockford characters, so it needs no escaping. The NULL test matches
      # the index's predicate.
      query ->
        dynamic(
          [payment: p],
          not is_nil(p.code) and
            fragment("crockford_base32_encode(?) LIKE ?", p.code, ^"%#{query}%")
        )
    end
  end

  defp escape_like(text), do: String.replace(text, ["\\", "%", "_"], &("\\" <> &1))

  defp batch_summary_query(scope) do
    from(b in PaymentCodeBatch, as: :batch)
    |> scope_batches(scope)
    |> join(:left, [batch: b], s in Section, as: :template, on: s.id == b.section_id)
    |> join(:left, [batch: b], a in Author, as: :creator, on: a.id == b.created_by_author_id)
    |> join(:inner_lateral, [], c in subquery(summary_counts()), as: :counts, on: true)
    |> select([batch: b, template: s, creator: a, counts: c], %{
      id: b.id,
      name: b.name,
      source: b.source,
      created_at: b.created_at,
      created_by_name: display_name(a.name, a.given_name, a.family_name),
      template_id: s.id,
      template_title: s.title,
      template_slug: s.slug,
      template_amount: s.amount,
      total_codes: c.total,
      redeemed_count: c.redeemed,
      unused_count: c.unused
    })
  end

  defp summary_counts do
    batch_codes()
    |> select([payment: p], %{
      total: count(p.id),
      redeemed: filter(count(p.id), code_status(p) == "redeemed"),
      unused: filter(count(p.id), code_status(p) == "unused")
    })
  end

  # Counted for the listed page only, by one query that can use the code index. Counting inside
  # the summary would match every code of every batch that matches, before the page is cut. The
  # scope is applied again: a batch transferred since the page was read counts no codes.
  defp count_matching_codes(scope, [_ | _] = rows, %{text_search: text}, opts) do
    batch_ids = Enum.map(rows, & &1.id)

    from(p in Payment,
      as: :payment,
      join: b in PaymentCodeBatch,
      as: :batch,
      on: b.id == p.payment_code_batch_id,
      where: p.payment_code_batch_id in ^batch_ids,
      group_by: p.payment_code_batch_id,
      select: {p.payment_code_batch_id, count(p.id)}
    )
    |> scope_batches(scope)
    |> where(^code_match(text))
    |> Repo.all(opts)
    |> Map.new()
  end

  defp count_matching_codes(_scope, _rows, _criteria, _opts), do: %{}

  defp batch_codes do
    from(p in Payment, as: :payment, where: p.payment_code_batch_id == parent_as(:batch).id)
  end

  defp sort_batches(query, %Sorting{field: field, direction: direction}) do
    direction = if direction == :asc, do: :asc, else: :desc

    case field do
      :name ->
        order_by(query, [batch: b], [
          {^direction, fragment("lower(?)", b.name)},
          {^direction, b.id}
        ])

      :total_codes ->
        order_by(query, [batch: b, counts: c], [{^direction, c.total}, {^direction, b.id}])

      :redeemed_count ->
        order_by(query, [batch: b, counts: c], [{^direction, c.redeemed}, {^direction, b.id}])

      :unused_count ->
        order_by(query, [batch: b, counts: c], [{^direction, c.unused}, {^direction, b.id}])

      :created_by ->
        order_by(query, [batch: b, creator: a], [
          {^nulls_last(direction),
           fragment("lower(?)", display_name(a.name, a.given_name, a.family_name))},
          {^direction, b.id}
        ])

      _created_at ->
        order_by(query, [batch: b], [
          {^nulls_last(direction), b.created_at},
          {^direction, b.id}
        ])
    end
  end

  defp nulls_last(:asc), do: :asc_nulls_last
  defp nulls_last(:desc), do: :desc_nulls_last

  defp codes_query(scope, batch_id, criteria) do
    from(p in Payment,
      as: :payment,
      join: b in PaymentCodeBatch,
      as: :batch,
      on: b.id == p.payment_code_batch_id,
      left_join: e in Enrollment,
      as: :enrollment,
      on: e.id == p.enrollment_id,
      left_join: u in User,
      as: :student,
      on: u.id == e.user_id,
      left_join: s in Section,
      as: :section,
      on: s.id == e.section_id,
      where: b.id == ^batch_id,
      select: %{
        id: p.id,
        code: p.code,
        status: code_status(p),
        amount: p.amount,
        redeemed_on: p.application_date,
        student_id: u.id,
        student_name: display_name(u.name, u.given_name, u.family_name),
        section_id: s.id,
        section_slug: s.slug,
        section_title: s.title,
        section_status: s.status
      }
    )
    |> scope_batches(scope)
    |> filter_codes(criteria)
  end

  defp sort_codes(query, %Sorting{field: field, direction: direction}) do
    direction = if direction == :asc, do: :asc, else: :desc

    case field do
      :status ->
        order_by(query, [payment: p], [
          {^direction,
           fragment(
             """
             CASE ?
               WHEN 'unused' THEN 1
               WHEN 'redeemed' THEN 2
               WHEN 'deactivated' THEN 3
               WHEN 'invalidated' THEN 4
               ELSE 5
             END
             """,
             code_status(p)
           )},
          {^direction, p.id}
        ])

      :redeemed_by ->
        order_by(query, [payment: p, student: u], [
          {^nulls_last(direction),
           fragment("lower(?)", display_name(u.name, u.given_name, u.family_name))},
          {^direction, p.id}
        ])

      :redeemed_for ->
        order_by(query, [payment: p, section: s], [
          {^nulls_last(direction), fragment("lower(?)", s.title)},
          {^direction, p.id}
        ])

      _code ->
        order_by(query, [payment: p], [
          {^direction, fragment("crockford_base32_encode(?)", p.code)},
          {^direction, p.id}
        ])
    end
  end

  # ------------------------------------------------------------------
  # Row shaping

  defp finalize_batch(row, matching_codes) do
    template =
      case row.template_id do
        nil ->
          nil

        id ->
          %{
            id: id,
            title: row.template_title,
            slug: row.template_slug,
            amount: row.template_amount
          }
      end

    %{
      id: row.id,
      name: row.name,
      source: row.source,
      created_at: row.created_at,
      created_by_name: row.created_by_name,
      template: template,
      total_codes: row.total_codes,
      redeemed_count: row.redeemed_count,
      unused_count: row.unused_count,
      matching_codes: matching_codes
    }
  end

  defp finalize_code(row) do
    student =
      case row.student_id do
        nil ->
          nil

        id ->
          %{id: id, name: row.student_name || @not_available}
      end

    section =
      case row.section_id do
        nil ->
          nil

        id ->
          %{id: id, slug: row.section_slug, title: row.section_title, status: row.section_status}
      end

    %{
      id: row.id,
      code: Payment.to_human_readable(row.code),
      status: Map.get(@statuses, row.status, :inconsistent),
      amount: row.amount,
      redeemed_on: row.redeemed_on,
      student: student,
      section: section
    }
  end

  # ------------------------------------------------------------------
  # CSV cells

  defp utc_timestamp(nil), do: nil

  defp utc_timestamp(%DateTime{} = datetime),
    do: datetime |> DateTime.truncate(:second) |> DateTime.to_iso8601()

  defp money_amount(%Money{amount: amount}), do: Decimal.to_string(amount, :normal)
  defp money_amount(_), do: nil

  defp money_currency(%Money{currency: currency}), do: to_string(currency)
  defp money_currency(_), do: nil

  defp csv_cell(nil), do: ""

  defp csv_cell(value) when is_binary(value) do
    if formula?(value), do: "'" <> value, else: value
  end

  # A cell is read as a formula when it starts, after whitespace or a byte order mark, with one
  # of = + - @; a leading tab or carriage return can also start one.
  defp formula?(<<char::utf8, _rest::binary>>) when char in [?\t, ?\r], do: true

  defp formula?(value) do
    value
    |> String.replace_prefix("\uFEFF", "")
    |> String.trim_leading()
    |> case do
      <<char::utf8, _rest::binary>> when char in [?=, ?+, ?-, ?@] -> true
      _ -> false
    end
  end
end
