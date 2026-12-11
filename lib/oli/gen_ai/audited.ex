defmodule Oli.GenAI.Audited do
  @moduledoc """
  Application boundary for audited AI service configuration: Providers, registered models, service
  configurations, and feature configurations (including per-section overrides).

  Each command records `ai_service_settings_changed` in the same transaction as the change.
  Provider endpoint values mask literal Provider keys, and credential fields use redaction markers.
  Callers authorize the actor.

  Providers, registered models, and service configurations are written through `Oli.GenAI.Configuration`,
  which serializes configuration changes, validates Provider membership, and designates probe
  models; the command holds that serialization before it reads the before-state and publishes
  the configuration change after commit.
  """

  # This configuration makes CI fail when code outside this boundary references its private
  # modules, which hold the raw writes. It does not detect writes made through other public
  # functions or directly through the Repo.
  # Keep the boundary top-level and never export internal modules. Outgoing checks are off
  # because this boundary calls into Oli, which depends on it; incoming checks stay on.
  use Boundary, top_level?: true, exports: [], check: [out: false]

  alias Ecto.Multi
  alias Oli.Auditing
  alias Oli.Auditing.{Changes, Command, Context}
  alias Oli.Auditing.EventCatalog.Fields
  alias Oli.GenAI.Completions.{RegisteredModel, ServiceConfig}
  alias Oli.GenAI.{Configuration, FeatureConfig, Provider}

  @configured [:provider, :registered_model, :service_config]

  @type kind :: :provider | :registered_model | :service_config | :feature_config

  @doc "Creates a configuration of `kind` and records its settings."
  @spec create(Context.t(), kind(), map()) :: {:ok, struct()} | {:error, term()}
  def create(context, kind, attrs) when kind in @configured,
    do: configured(context, kind, nil, fn nil -> save(kind, struct(schema(kind)), attrs) end)

  def create(context, kind, attrs),
    do: Command.run(:config, &create_multi(&1, :config, context, {kind, attrs}))

  @doc "Adds a feature configuration creation to `multi`, for callers that own the transaction."
  @spec create_multi(Multi.t(), Multi.name(), Context.t(), {kind(), map()}) :: Multi.t()
  def create_multi(multi, name, _context, {kind, _attrs}) when kind in @configured,
    do: Multi.error(multi, name, :invalid_request)

  def create_multi(multi, name, context, {kind, attrs}) do
    schema = schema(kind)
    Command.insert(multi, name, context, schema.changeset(struct(schema), attrs), spec(kind))
  end

  @doc "Updates the configuration of `kind` with ID `id` and records the settings that changed."
  @spec update(Context.t(), kind(), pos_integer(), map()) :: {:ok, struct()} | {:error, term()}
  def update(context, kind, id, attrs) when kind in @configured,
    do: configured(context, kind, id, &save(kind, &1, attrs))

  def update(context, kind, id, attrs) do
    schema = schema(kind)

    Command.run(:config, fn multi ->
      Command.update(
        multi,
        :config,
        context,
        {schema, id},
        &schema.changeset(&1, attrs),
        spec(kind)
      )
    end)
  end

  @doc """
  Deletes the configuration of `kind` with ID `id` and records the deletion. A configuration
  still in use (for example a service configuration that feature configurations reference)
  returns `{:error, :delete_failed}`.
  """
  @spec delete(Context.t(), kind(), pos_integer()) :: {:ok, struct()} | {:error, term()}
  def delete(context, kind, id) when kind in @configured,
    do: configured(context, kind, id, &remove(kind, &1))

  def delete(context, kind, id) do
    Command.run(:config, &Command.delete(&1, :config, context, {schema(kind), id}, spec(kind)))
  end

  # Runs a write of `Oli.GenAI.Configuration` with its event. The configuration lock is taken
  # first, as every configuration write takes it before any row lock, so the before-state read
  # here cannot be changed by another configuration write. `id` is nil for a creation. The
  # configuration write runs nested and does not broadcast, so the change is published here
  # after commit.
  defp configured(context, kind, id, write) do
    result =
      Command.run(:config, fn multi ->
        multi
        |> Multi.run({:config, :lock}, fn _repo, _changes -> {:ok, Configuration.lock()} end)
        |> Multi.run({:config, :before}, fn repo, _changes -> before(repo, kind, id) end)
        |> Multi.run({:config, :written}, fn _repo, changes ->
          changes |> Map.fetch!({:config, :before}) |> write.()
        end)
        |> Auditing.append({:config, :event}, fn changes ->
          configured_event(
            context,
            kind,
            Map.fetch!(changes, {:config, :before}),
            Map.fetch!(changes, {:config, :written}),
            id
          )
        end)
        |> Multi.run(:config, fn _repo, changes ->
          {:ok, Map.fetch!(changes, {:config, :written})}
        end)
      end)

    with {:ok, _written} <- result do
      Configuration.broadcast_change()
      result
    end
  end

  defp before(_repo, _kind, nil), do: {:ok, nil}

  defp before(repo, kind, id) do
    case Command.lock(repo, schema(kind), id) do
      {:ok, record} -> {:ok, record}
      {:error, :not_found} -> {:error, :not_found}
    end
  end

  defp save(:registered_model, model, attrs), do: Configuration.save_model(model, attrs)
  defp save(:service_config, config, attrs), do: Configuration.save_service_config(config, attrs)
  defp save(:provider, provider, attrs), do: Configuration.save_provider(provider, attrs)

  defp remove(:provider, provider),
    do: provider |> Configuration.delete_provider() |> delete_result()

  defp remove(:registered_model, model),
    do: model |> Configuration.delete_model() |> delete_result()

  defp remove(:service_config, config),
    do: config |> Configuration.delete_service_config() |> delete_result()

  # A row still referenced fails its foreign key constraint.
  defp delete_result({:error, %Ecto.Changeset{}}), do: {:error, :delete_failed}
  defp delete_result(result), do: result

  defp configured_event(context, kind, nil, created, nil),
    do: Command.event(context, spec(kind), created, :created, diff(nil, created))

  defp configured_event(context, kind, before, written, _id) do
    case written.__meta__.state do
      :deleted ->
        Command.event(context, spec(kind), before, :deleted, diff(before, nil))

      _ ->
        case diff(before, written) do
          changes when map_size(changes) == 0 -> :skip
          changes -> Command.event(context, spec(kind), written, :updated, changes)
        end
    end
  end

  defp diff(before, written) do
    # Compare the stored URLs so edits that replace a literal key with a placeholder still register.
    case Changes.diff(before, written, Fields.ai_service()) do
      %{"base_url" => url_change} = changes ->
        safe_change =
          url_change
          |> Map.replace_lazy("before", &Provider.safe_url(&1, keys(before), keys(written)))
          |> Map.replace_lazy("after", &Provider.safe_url(&1, keys(written), keys(before)))

        %{changes | "base_url" => safe_change}

      changes ->
        changes
    end
  end

  # Both states are masked with both key sets, so a URL that still holds a rotated key never
  # stores it.
  defp keys(%Provider{api_key: api_key, organization_key: organization_key}),
    do: [api_key, organization_key]

  defp keys(nil), do: []

  defp spec(kind) do
    %{
      event_type: :ai_service_settings_changed,
      policy: Fields.ai_service(),
      proposal: fn config, operation ->
        %{
          entity:
            {:ai_service, "#{kind}:#{config.id}", %{id: config.id, label: label(kind, config)}},
          scope: scope(config),
          event_key: "ai_service:#{kind}:#{config.id}:#{operation}"
        }
      end
    }
  end

  defp scope(%FeatureConfig{section_id: section_id}) when is_integer(section_id),
    do: %{section_id: section_id}

  defp scope(_config), do: %{}

  defp label(:feature_config, config), do: "Feature #{config.feature}"
  defp label(_kind, config), do: config.name

  defp schema(:provider), do: Provider
  defp schema(:registered_model), do: RegisteredModel
  defp schema(:service_config), do: ServiceConfig
  defp schema(:feature_config), do: FeatureConfig
end
