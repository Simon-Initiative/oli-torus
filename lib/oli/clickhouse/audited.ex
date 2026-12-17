defmodule Oli.Clickhouse.Audited do
  @moduledoc """
  Application boundary for audited ClickHouse administration: the setup and migrations an
  admin requests from the analytics dashboard.

  `start_operation/3` records `clickhouse_schema_change_requested` before the operation starts;
  if the event cannot be recorded, nothing starts. The operation runs as before, and when it
  finishes it records `clickhouse_schema_change_finished` (`succeeded` or `failed`) as the
  requesting admin with source `:job`, before the finish is broadcast. A failure records a
  bounded code (`setup_failed`, `migration_failed`, or `exception`), never the error text,
  which can contain SQL, hosts, or account names. A finish that cannot be recorded is logged
  and does not change the operation's result.

  The command keeps the admin and capability checks of the dashboard. The start moved into a
  private module under this namespace; the Boundary compiler rejects references to it from
  outside the facade.
  """

  # This configuration is what makes CI fail when code outside this facade references its
  # private modules.
  # Keep the boundary top-level and never export internal modules. Outgoing checks are off
  # because this boundary calls into Oli, which depends on it; incoming checks stay on.
  use Boundary, top_level?: true, exports: [], check: [out: false]

  alias Oli.Accounts.Author
  alias Oli.Auditing.Context
  alias Oli.Clickhouse.Audited.Operations

  @allowed_kinds [:setup, :migrate_up, :migrate_down]

  @doc """
  Starts the ClickHouse operation `kind` (`:setup`, `:migrate_up`, or `:migrate_down`)
  requested by `author`, the account of `context`, and returns the running operation.

  Returns `:unauthorized` for an author who is not an admin, the capability errors of the
  dashboard (`:setup_not_available`, `:database_not_setup`, `:migrate_up_not_available`,
  `:clickhouse_unreachable`), `:invalid_author` when `author` is not the account of
  `context`, and `:unsupported_operation` for any other kind.
  """
  @spec start_operation(Context.t(), %Author{}, :setup | :migrate_up | :migrate_down) ::
          {:ok, map()} | {:error, term()}
  def start_operation(
        %Context{actor_type: :author, author_id: author_id} = context,
        %Author{id: author_id} = author,
        kind
      )
      when kind in @allowed_kinds,
      do: Operations.start(context, author, kind)

  def start_operation(_context, _author, kind) when kind in @allowed_kinds,
    do: {:error, :invalid_author}

  def start_operation(_context, _author, _kind), do: {:error, :unsupported_operation}
end
