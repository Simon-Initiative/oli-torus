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
  export. `%{}` matches everything. Each key narrows the rows its entry names, and a row must
  match every key that applies to it:

    * `:text_search` (`search_criteria/1`) - in the batch list, batches whose name contains the
      text or that hold a code containing it; in a batch's codes, the codes containing it. Codes
      are compared as `code_query/1` normalizes them.
    * `:created_after`, `:created_before` and `:created_by` (`batch_criteria/2`) - batches created
      at or after an instant, batches created before an instant, and batches under one of
      `creator_options/1`. A batch without a recorded creation time fails either bound.
    * `:status` (`code_criteria/1`) - codes with that status.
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
  @api "API"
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

  @filter_statuses Map.delete(@statuses, "inconsistent")
  @status_names Map.new(@filter_statuses, fn {name, status} -> {status, name} end)
  @invalid_minute "Enter a complete date and time."
  @reversed_minutes "The before date must be later than the after date."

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
  trimmed and cut to #{@maximum_search_length} characters, or `%{}` when nothing remains or the
  value is not text.
  """
  @spec search_criteria(term()) :: map()
  def search_criteria(text) when is_binary(text) do
    case text |> String.trim() |> String.slice(0, @maximum_search_length) do
      "" -> %{}
      text -> %{text_search: text}
    end
  end

  def search_criteria(_text), do: %{}

  @doc """
  Builds the criteria map of the batch list from request parameters (string keys):

    * `"text_search"` - read by `search_criteria/1`
    * `"created_after"` and `"created_before"` - a minute typed as `YYYY-MM-DDTHH:MM` in
      `time_zone`, both inclusive: `:created_after` is the instant the minute starts and
      `:created_before` the instant the minute ends, which the list excludes. A minute that
      a daylight saving change skips or repeats is read so the range only widens. An unknown
      time zone reads the minutes as UTC. A blank value is no bound.
    * `"created_by"` - `"author-<id>"`, `"api"` or `"not_available"`, read as `{:author, id}`,
      `:api` or `:not_available` (see `creator_options/1`); any other value is dropped.

  A key is present only when its filter is active. Returns `{:ok, criteria}`, or
  `{:error, errors}` with a message for each date field that cannot be read, or for
  `:created_before` when it is earlier than `created_after` as typed.
  """
  @spec batch_criteria(map(), String.t()) :: {:ok, map()} | {:error, %{atom() => String.t()}}
  def batch_criteria(params, time_zone) when is_map(params) and is_binary(time_zone) do
    after_minute = parse_minute(params["created_after"])
    before_minute = parse_minute(params["created_before"])

    with :ok <- check_minutes(after_minute, before_minute) do
      {:ok,
       params["text_search"]
       |> search_criteria()
       |> put_bound(:created_after, after_minute, time_zone)
       |> put_bound(:created_before, before_minute, time_zone)
       |> put_creator(params["created_by"])}
    end
  end

  @doc """
  Builds the criteria map of a batch's codes from request parameters (string keys):
  `"text_search"`, read by `search_criteria/1`, and `"status"`, one of `"unused"`, `"redeemed"`,
  `"deactivated"` or `"invalidated"`, read as `:status`. Any other status is dropped, so an
  inconsistent code is found only without a status.
  """
  @spec code_criteria(map()) :: map()
  def code_criteria(params) when is_map(params) do
    criteria = search_criteria(params["text_search"])

    case Map.fetch(@filter_statuses, params["status"]) do
      {:ok, status} -> Map.put(criteria, :status, status)
      :error -> criteria
    end
  end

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
  Returns one page of the batches in `scope` that match `criteria` (see the module
  documentation), and how many match.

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
    total_count =
      from(b in PaymentCodeBatch, as: :batch)
      |> scope_batches(scope)
      |> filter_batches(criteria)
      |> Repo.aggregate(:count)

    rows =
      batch_summary_query(scope, criteria)
      |> filter_batches(criteria)
      |> sort_batches(sorting)
      |> limit(^limit)
      |> offset(^offset)
      |> Repo.all()
      |> Enum.map(&finalize_batch/1)

    %{rows: rows, total_count: total_count}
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
    batch_summary_query(scope, %{})
    |> where([batch: b], b.id == ^batch_id)
    |> Repo.one()
    |> case do
      nil -> {:error, :not_found}
      batch -> {:ok, finalize_batch(batch)}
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

      rows =
        query
        |> sort_codes(sorting)
        |> limit(^limit)
        |> offset(^offset)
        |> Repo.all()
        |> Enum.map(&finalize_code/1)

      total_count =
        if criteria == %{}, do: batch.total_codes, else: Repo.aggregate(query, :count)

      {:ok, %{batch: batch, rows: rows, total_count: total_count}}
    end
  end

  @doc """
  Calls `consume` with the summary of batch `batch_id` and a lazy stream of every code of that
  batch that matches `criteria`, in creation order, and returns `{:ok, result}` with the value
  `consume` returns. Returns `{:error, :not_found}`, without calling `consume`, when the batch does
  not belong to `scope`. Database errors raise.

  The batch is looked up within `scope`, and its codes are then read by batch alone, so a transfer
  of the batch to another template that commits in between loses none of them. The codes come from
  a single query read through a cursor, #{@export_rows_per_fetch} rows at a time, inside a
  transaction: batches of any size are exported without holding them in memory. `consume` must
  enumerate the stream before returning.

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
        case get_batch(scope, batch_id) do
          {:ok, batch} ->
            codes =
              codes_query(:global, batch.id, criteria)
              |> order_by([payment: p], asc: p.id)
              |> Repo.stream(max_rows: @export_rows_per_fetch)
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
  The creators that the batches of `scope` can be filtered by, as `{label, value}` pairs:
  each author whose name a batch row shows, ordered by that name, then `{"API", "api"}` and
  `{"Not available", "not_available"}` when a batch row shows that label (see
  `creator_label/1`). `batch_criteria/2` reads the values.
  """
  @spec creator_options(scope()) :: [{String.t(), String.t()}]
  def creator_options(scope) do
    # Batches without a named creator can span several rows (no author, a nil id, or authors with
    # a blank name), so API and Not available are read across all of them.
    {named, unnamed} =
      from(b in PaymentCodeBatch, as: :batch)
      |> scope_batches(scope)
      |> join_creator()
      |> group_by([creator: a], a.id)
      |> order_by([creator: a], [
        {:asc_nulls_last,
         fragment("lower(?)", display_name(a.name, a.given_name, a.family_name))},
        {:asc, a.id}
      ])
      |> select([batch: b, creator: a], %{
        id: a.id,
        name: display_name(a.name, a.given_name, a.family_name),
        api?: filter(count(b.id), b.source == :api) > 0,
        other?: filter(count(b.id), b.source != :api) > 0
      })
      |> Repo.all()
      |> Enum.split_with(& &1.name)

    Enum.map(named, &{&1.name, "author-#{&1.id}"}) ++
      for {label, value, present?} <- [
            {@api, "api", Enum.any?(unnamed, & &1.api?)},
            {@not_available, "not_available", Enum.any?(unnamed, & &1.other?)}
          ],
          present?,
          do: {label, value}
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
  def creator_label(%{source: :api}), do: @api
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
  # Criteria

  defp parse_minute(nil), do: nil

  defp parse_minute(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      _ -> read_minute(value)
    end
  end

  defp parse_minute(_value), do: :error

  # Year 0 is refused, as date inputs do: east of UTC its first hours fall before year 0, which
  # the time zone conversion cannot represent.
  defp read_minute(value) do
    with true <- Regex.match?(~r/\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}\z/, value),
         {:ok, %NaiveDateTime{year: year} = minute} when year > 0 <-
           NaiveDateTime.from_iso8601(value <> ":00") do
      {:ok, minute}
    else
      _ -> :error
    end
  end

  # Compared as typed: distinct minutes that a daylight saving change maps to one instant keep
  # their order.
  defp check_minutes({:ok, after_minute}, {:ok, before_minute}) do
    case NaiveDateTime.compare(before_minute, after_minute) do
      :lt -> {:error, %{created_before: @reversed_minutes}}
      _ -> :ok
    end
  end

  defp check_minutes(after_minute, before_minute) do
    errors =
      for {field, :error} <- [created_after: after_minute, created_before: before_minute],
          into: %{},
          do: {field, @invalid_minute}

    case errors do
      errors when map_size(errors) == 0 -> :ok
      errors -> {:error, errors}
    end
  end

  defp put_bound(criteria, _key, nil, _time_zone), do: criteria

  defp put_bound(criteria, :created_after, {:ok, minute}, time_zone),
    do: Map.put(criteria, :created_after, to_utc(minute, time_zone, :first))

  defp put_bound(criteria, :created_before, {:ok, minute}, time_zone),
    do: Map.put(criteria, :created_before, minute_end(minute, time_zone))

  # A skipped minute lasts no time, so it ends where the gap does.
  defp minute_end(minute, time_zone) do
    case DateTime.from_naive(minute, time_zone) do
      {:gap, _just_before, just_after} -> DateTime.shift_zone!(just_after, "Etc/UTC")
      _ -> minute |> to_utc(time_zone, :second) |> DateTime.add(60)
    end
  end

  # A minute skipped by a daylight saving change reads as the first instant after the gap, and a
  # repeated one as its first occurrence for a lower bound and its second for an upper bound, so
  # the range only widens.
  defp to_utc(minute, time_zone, occurrence) do
    datetime =
      case DateTime.from_naive(minute, time_zone) do
        {:ok, datetime} -> datetime
        {:gap, _just_before, just_after} -> just_after
        {:ambiguous, first, _second} when occurrence == :first -> first
        {:ambiguous, _first, second} -> second
        {:error, _reason} -> DateTime.from_naive!(minute, "Etc/UTC")
      end

    DateTime.shift_zone!(datetime, "Etc/UTC")
  end

  defp put_creator(criteria, "api"), do: Map.put(criteria, :created_by, :api)
  defp put_creator(criteria, "not_available"), do: Map.put(criteria, :created_by, :not_available)

  defp put_creator(criteria, "author-" <> id) do
    with true <- Regex.match?(~r/\A[1-9][0-9]{0,18}\z/, id),
         id when id <= @maximum_bigint <- String.to_integer(id) do
      Map.put(criteria, :created_by, {:author, id})
    else
      _ -> criteria
    end
  end

  defp put_creator(criteria, _value), do: criteria

  # ------------------------------------------------------------------
  # Queries

  defp scope_batches(query, {:template, template_id}) when is_integer(template_id),
    do: where(query, [batch: b], b.section_id == ^template_id)

  defp scope_batches(query, :global), do: query

  defp filter_batches(query, criteria), do: Enum.reduce(criteria, query, &filter_batch/2)

  # EXISTS lists a batch once, however many of its codes match.
  defp filter_batch({:text_search, text}, query) do
    matching_codes = batch_codes() |> filter_codes(%{text_search: text}) |> select(1)

    where(
      query,
      [batch: b],
      ilike(b.name, ^"%#{escape_like(text)}%") or exists(matching_codes)
    )
  end

  # A batch without a recorded creation time fails both comparisons.
  defp filter_batch({:created_after, %DateTime{} = instant}, query),
    do: where(query, [batch: b], b.created_at >= ^instant)

  defp filter_batch({:created_before, %DateTime{} = instant}, query),
    do: where(query, [batch: b], b.created_at < ^instant)

  defp filter_batch({:created_by, creator}, query),
    do: query |> join_creator() |> where(^creator_match(creator))

  defp filter_batch(_criterion, query), do: query

  defp join_creator(query) do
    case has_named_binding?(query, :creator) do
      true ->
        query

      false ->
        join(query, :left, [batch: b], a in Author,
          as: :creator,
          on: a.id == b.created_by_author_id
        )
    end
  end

  # The same rule as creator_label/1: a batch is under the option whose label its row shows.
  defp creator_match({:author, author_id}) do
    dynamic(
      [batch: b, creator: a],
      b.created_by_author_id == ^author_id and
        not is_nil(display_name(a.name, a.given_name, a.family_name))
    )
  end

  defp creator_match(:api) do
    dynamic(
      [batch: b, creator: a],
      is_nil(display_name(a.name, a.given_name, a.family_name)) and b.source == :api
    )
  end

  defp creator_match(:not_available) do
    dynamic(
      [batch: b, creator: a],
      is_nil(display_name(a.name, a.given_name, a.family_name)) and b.source != :api
    )
  end

  defp filter_codes(query, criteria), do: Enum.reduce(criteria, query, &filter_code/2)

  defp filter_code({:text_search, text}, query), do: where(query, ^code_match(text))

  defp filter_code({:status, status}, query) when is_map_key(@status_names, status),
    do: where(query, [payment: p], code_status(p) == ^Map.fetch!(@status_names, status))

  defp filter_code(_criterion, query), do: query

  defp code_match(text) do
    case code_query(text) do
      nil ->
        dynamic(false)

      # The query holds only Crockford characters, so it needs no escaping.
      query ->
        dynamic(
          [payment: p],
          fragment("crockford_base32_encode(?) LIKE ?", p.code, ^"%#{query}%")
        )
    end
  end

  defp escape_like(text), do: String.replace(text, ["\\", "%", "_"], &("\\" <> &1))

  defp batch_summary_query(scope, criteria) do
    from(b in PaymentCodeBatch, as: :batch)
    |> scope_batches(scope)
    |> join(:left, [batch: b], s in Section, as: :template, on: s.id == b.section_id)
    |> join(:left, [batch: b], a in Author, as: :creator, on: a.id == b.created_by_author_id)
    |> join(:inner_lateral, [], c in subquery(summary_counts(criteria)), as: :counts, on: true)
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
      unused_count: c.unused,
      matching_codes: c.matching
    })
  end

  defp summary_counts(criteria) do
    batch_codes()
    |> select([payment: p], %{
      total: count(p.id),
      redeemed: filter(count(p.id), code_status(p) == "redeemed"),
      unused: filter(count(p.id), code_status(p) == "unused")
    })
    |> count_matching(criteria)
  end

  defp count_matching(query, %{text_search: text}) do
    match = code_match(text)
    select_merge(query, ^%{matching: dynamic([payment: p], filter(count(p.id), ^match))})
  end

  defp count_matching(query, _criteria), do: select_merge(query, %{matching: 0})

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

  defp finalize_batch(row) do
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
      matching_codes: row.matching_codes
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
