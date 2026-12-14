defmodule Oli.Clickhouse.AdminOperations do
  @moduledoc """
  Safe admin-only ClickHouse operations exposed in the analytics dashboard.

  Operations start through `Oli.Clickhouse.Audited.start_operation/3`, which records the
  request and the finish; this module keeps the kinds and the PubSub topic that reports
  their progress.
  """

  alias Phoenix.PubSub

  @pubsub_topic "clickhouse_admin_operations"
  @allowed_kinds [:setup, :migrate_up, :migrate_down]
  @spec allowed_kinds() :: [atom()]
  def allowed_kinds, do: @allowed_kinds

  @spec topic() :: String.t()
  def topic, do: @pubsub_topic

  @spec subscribe() :: :ok | {:error, term()}
  def subscribe, do: PubSub.subscribe(Oli.PubSub, @pubsub_topic)
end
