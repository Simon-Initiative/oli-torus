defmodule Oli.Auditing.LogEvent do
  use Ecto.Schema
  import Ecto.Changeset

  # The following are event types that are initiated by user actions,
  # either from an Author or a User (intructor).  Eventually we may
  # introduce "user-less" event types, things that the system is doing
  # itself (like automated fallback of a primary registered LLM model
  # to a backup one). These could be represented by BOTH user_id and
  # author_id being nil. We'd have to also consider updating the filter
  # in the UI to account for System events.
  @event_types [
    :user_deleted,
    :author_deleted,
    :author_role_changed,
    :project_published,
    :section_created,
    :roster_sync_requested,
    :roster_sync_approved,
    :feature_flag_enabled,
    :feature_flag_disabled,
    :feature_flag_removed,
    :google_doc_imported,
    :feature_rollout_stage_changed,
    :feature_rollout_stage_deleted,
    :feature_rollout_exemption_upserted,
    :feature_rollout_exemption_deleted,
    :account_internal_flag_changed,
    :clickhouse_admin_operation_initiated,
    :resource_attempt_deleted,
    :payment_code_owner_inferred
  ]

  schema "audit_log_events" do
    field :user_id, :integer
    field :author_id, :integer
    field :event_type, Ecto.Enum, values: @event_types
    field :section_id, :integer
    field :project_id, :integer
    field :resource_id, :integer
    field :details, :map, default: %{}

    # Virtual fields for actor polymorphism
    field :actor, :any, virtual: true
    field :resource, :any, virtual: true
    field :total_count, :integer, virtual: true

    timestamps(updated_at: false, type: :utc_datetime)
  end

  @doc false
  def changeset(log_event, attrs) do
    log_event
    |> cast(attrs, [
      :user_id,
      :author_id,
      :event_type,
      :section_id,
      :project_id,
      :resource_id,
      :details
    ])
    |> validate_required([:event_type])
    |> validate_inclusion(:event_type, @event_types)
    |> validate_actor()
  end

  # Ensure at least one actor is present for non-system events
  defp validate_actor(changeset) do
    user_id = get_field(changeset, :user_id)
    author_id = get_field(changeset, :author_id)
    event_type = get_field(changeset, :event_type)

    # Allow system events without an actor
    system_events = [:payment_code_owner_inferred]

    if is_nil(user_id) and is_nil(author_id) and event_type not in system_events do
      add_error(changeset, :base, "either user_id or author_id must be present")
    else
      changeset
    end
  end

  @doc """
  Returns the formatted actor name for display purposes.
  """
  def actor_name(%__MODULE__{} = event) do
    cond do
      event.user_id && event.actor ->
        case event.actor do
          %{name: name} when not is_nil(name) and name != "" -> name
          %{email: email} -> email
          _ -> "User ##{event.user_id}"
        end

      event.author_id && event.actor ->
        case event.actor do
          %{name: name} when not is_nil(name) and name != "" -> name
          %{email: email} -> email
          _ -> "Author ##{event.author_id}"
        end

      event.user_id ->
        "User ##{event.user_id}"

      event.author_id ->
        "Author ##{event.author_id}"

      true ->
        "System"
    end
  end

  @doc """
  Returns a human-readable description of the event.
  """
  def event_description(%__MODULE__{} = event) do
    case event.event_type do
      :user_deleted ->
        "Deleted user account"

      :author_deleted ->
        "Deleted author account"

      :author_role_changed ->
        "#{event.details["previous_role"]} → #{event.details["new_role"]}"

      :project_published ->
        "Published project #{get_in(event.details, ["project_title"]) || ""}"

      :section_created ->
        "Created section #{get_in(event.details, ["section_title"]) || ""}"

      :feature_flag_enabled ->
        feature_name = get_in(event.details, ["feature_name"]) || "unknown"
        resource_type = get_in(event.details, ["resource_type"]) || "resource"
        "Enabled feature flag '#{feature_name}' for #{resource_type}"

      :feature_flag_disabled ->
        feature_name = get_in(event.details, ["feature_name"]) || "unknown"
        resource_type = get_in(event.details, ["resource_type"]) || "resource"
        "Disabled feature flag '#{feature_name}' for #{resource_type}"

      :feature_flag_removed ->
        feature_name = get_in(event.details, ["feature_name"]) || "unknown"
        resource_type = get_in(event.details, ["resource_type"]) || "resource"
        "Removed feature flag '#{feature_name}' from #{resource_type}"

      :google_doc_imported ->
        page_title = get_in(event.details, ["page_title"]) || ""
        "Imported Google Doc into page #{page_title}"

      :feature_rollout_stage_changed ->
        feature = get_in(event.details, ["feature_name"]) || "unknown feature"
        scope_type = get_in(event.details, ["scope_type"]) || "scope"

        to_stage =
          get_in(event.details, ["stage"]) || get_in(event.details, ["to_stage"]) || "stage"

        "Updated rollout for #{feature} (#{scope_type}) to #{to_stage}"

      :feature_rollout_stage_deleted ->
        feature = get_in(event.details, ["feature_name"]) || "unknown feature"
        scope_type = get_in(event.details, ["scope_type"]) || "scope"
        "Removed rollout for #{feature} (#{scope_type})"

      :feature_rollout_exemption_upserted ->
        feature = get_in(event.details, ["feature_name"]) || "unknown feature"
        effect = get_in(event.details, ["effect"]) || "effect"
        "Updated exemption for #{feature} (#{effect})"

      :feature_rollout_exemption_deleted ->
        feature = get_in(event.details, ["feature_name"]) || "unknown feature"
        "Removed exemption for #{feature}"

      :account_internal_flag_changed ->
        account_type = get_in(event.details, ["account_type"]) || "account"
        new_value = get_in(event.details, ["is_internal"])
        status = if(new_value, do: "internal", else: "external")
        "Updated internal flag for #{account_type} (#{status})"

      :clickhouse_admin_operation_initiated ->
        operation = get_in(event.details, ["operation_label"]) || "ClickHouse operation"
        "#{operation} initiated"

      _ ->
        "#{event.event_type}"
    end
  end

  @doc """
  Returns the list of valid event types.
  """
  def event_types, do: @event_types
end
