defmodule OliWeb.Admin.AuditLog.Params do
  @moduledoc """
  The Audit Log's URL state: parses query parameters into `Oli.Auditing.BrowseOptions` and
  paging, and builds them back, so a reload, the back button, or a copied link shows the same
  page.

  | Parameter | Values |
  | --- | --- |
  | `q` | search text, at most 200 characters |
  | `family` | comma-separated catalog family names |
  | `event` | one catalog event name |
  | `actor_type` | `user`, `author`, or `system` |
  | `from`, `to` | ISO dates, inclusive UTC days |
  | `project`, `section` | positive integers |
  | `actor`, `affected` | `user:<id>` or `author:<id>` |
  | `operation` | an operation UUID |
  | `sort` | `desc` (default) or `asc` |
  | `offset`, `limit` | paging; `limit` is 10, 20 (the default), 50, or 100, the table's page sizes |

  Unknown or invalid values are dropped, never raised on, and no atom is created from input.
  Defaults are left out of built parameters, so the plain path is the default page.
  """

  alias Oli.Auditing.{BrowseOptions, EventCatalog}
  alias Oli.Repo.Paging

  @default_limit 20
  @limits [10, 20, 50, 100]
  @max_offset 10_000
  @max_text 200

  @families Map.new(EventCatalog.families(), &{Atom.to_string(&1), &1})
  @actor_types %{"user" => :user, "author" => :author, "system" => :system}
  @account_kinds %{"user" => :user, "author" => :author}
  @directions %{"asc" => :asc, "desc" => :desc}

  @doc "Returns the largest offset a URL may ask for."
  @spec max_offset() :: pos_integer()
  def max_offset, do: @max_offset

  @doc """
  Parses URL query parameters into browse options and paging.

      iex> {options, paging} = OliWeb.Admin.AuditLog.Params.parse(%{"event" => "user_deleted", "actor" => "user:7", "offset" => "-1"})
      iex> {options.event_type, options.actor, paging.offset}
      {:user_deleted, {:user, 7}, 0}
  """
  @spec parse(map()) :: {BrowseOptions.t(), Paging.t()}
  def parse(params) when is_map(params) do
    options = %BrowseOptions{
      text_search: text(params["q"]),
      families: families(params["family"]),
      event_type: event(params["event"]),
      actor_type: lookup(@actor_types, params["actor_type"]),
      date_from: date(params["from"]),
      date_to: date(params["to"]),
      project_id: positive_integer(params["project"]),
      section_id: positive_integer(params["section"]),
      actor: account(params["actor"]),
      affected: account(params["affected"]),
      operation_id: uuid(params["operation"]),
      direction: lookup(@directions, params["sort"]) || :desc
    }

    limit =
      case positive_integer(params["limit"]) do
        limit when limit in @limits -> limit
        _ -> @default_limit
      end

    offset =
      case non_negative_integer(params["offset"]) do
        offset when is_integer(offset) and offset <= @max_offset -> offset
        _ -> 0
      end

    {options, %Paging{offset: offset, limit: limit}}
  end

  @doc """
  Builds URL query parameters from browse options and paging, leaving out defaults.

      iex> OliWeb.Admin.AuditLog.Params.to_params(
      ...>   %Oli.Auditing.BrowseOptions{families: [:account, :project], actor: {:author, 3}},
      ...>   %Oli.Repo.Paging{offset: 0, limit: 20}
      ...> )
      %{"family" => "account,project", "actor" => "author:3"}
  """
  @spec to_params(BrowseOptions.t(), Paging.t()) :: %{String.t() => String.t()}
  def to_params(%BrowseOptions{} = options, %Paging{} = paging) do
    [
      {"q", options.text_search},
      {"family", Enum.map_join(options.families, ",", &Atom.to_string/1)},
      {"event", options.event_type},
      {"actor_type", options.actor_type},
      {"from", options.date_from && Date.to_iso8601(options.date_from)},
      {"to", options.date_to && Date.to_iso8601(options.date_to)},
      {"project", options.project_id},
      {"section", options.section_id},
      {"actor", account_param(options.actor)},
      {"affected", account_param(options.affected)},
      {"operation", options.operation_id},
      {"sort", options.direction != :desc && options.direction},
      {"offset", paging.offset != 0 && paging.offset},
      {"limit", paging.limit != @default_limit && paging.limit}
    ]
    |> Enum.reject(fn {_key, value} -> value in [nil, false, ""] end)
    |> Map.new(fn {key, value} -> {key, to_string(value)} end)
  end

  defp text(value) when is_binary(value) do
    case value |> String.slice(0, @max_text) |> String.trim() do
      "" -> nil
      text -> text
    end
  end

  defp text(_value), do: nil

  defp families(value) when is_binary(value) do
    value
    |> String.split(",", trim: true)
    |> Enum.map(&Map.get(@families, &1))
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
  end

  defp families(_value), do: []

  defp event(value) when is_binary(value) do
    case EventCatalog.cast_name(value) do
      {:ok, name} -> name
      :error -> nil
    end
  end

  defp event(_value), do: nil

  defp lookup(map, value) when is_binary(value), do: Map.get(map, value)
  defp lookup(_map, _value), do: nil

  defp date(value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> date
      {:error, _reason} -> nil
    end
  end

  defp date(_value), do: nil

  defp account(value) when is_binary(value) do
    with [kind, id] <- String.split(value, ":", parts: 2),
         {:ok, kind} <- Map.fetch(@account_kinds, kind),
         id when is_integer(id) <- positive_integer(id) do
      {kind, id}
    else
      _ -> nil
    end
  end

  defp account(_value), do: nil

  defp uuid(value) when is_binary(value) do
    case Ecto.UUID.cast(value) do
      {:ok, uuid} -> uuid
      :error -> nil
    end
  end

  defp uuid(_value), do: nil

  defp account_param(nil), do: nil
  defp account_param({kind, id}), do: "#{kind}:#{id}"

  defp positive_integer(value) do
    case non_negative_integer(value) do
      n when is_integer(n) and n > 0 -> n
      _ -> nil
    end
  end

  # Postgres integer columns hold at most 2^31 - 1; larger values could never match and would
  # fail to encode.
  defp non_negative_integer(value) when is_binary(value) do
    case Integer.parse(value) do
      {n, ""} when n >= 0 and n <= 2_147_483_647 -> n
      _ -> nil
    end
  end

  defp non_negative_integer(_value), do: nil
end
