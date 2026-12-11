defmodule Oli.GenAI do
  @moduledoc """
  Context module for managing GenAI configurations including registered models,
  service configurations, and feature configurations.
  """

  alias Oli.GenAI.Completions.{RegisteredModel, ServiceConfig}
  alias Oli.GenAI.{Configuration, Provider}
  alias Oli.GenAI.FeatureConfig
  alias Oli.Repo

  import Ecto.Query, warn: false

  @doc "Lists configured connection Providers."
  defdelegate providers(), to: Configuration

  @doc "Creates a Provider for test setup. Administrative writes use `Oli.GenAI.Audited`."
  def create_provider(attrs), do: Configuration.save_provider(%Provider{}, attrs)

  @doc "Updates a Provider for configuration tests. Administrative writes use `Oli.GenAI.Audited`."
  def update_provider(provider, attrs), do: Configuration.save_provider(provider, attrs)

  @doc "Deletes an unreferenced Provider for configuration tests. Administrative writes use `Oli.GenAI.Audited`."
  defdelegate delete_provider(provider), to: Configuration

  @doc "Reconciles and returns the deterministic persisted probe model."
  defdelegate reconcile_probe_model(provider_id), to: Configuration

  @doc """
  Returns a list of all registered GenAI models.
  """
  def registered_models do
    query =
      from r in RegisteredModel,
        order_by: r.id,
        select_merge: %{
          service_config_count:
            fragment(
              "(SELECT count(*) FROM completions_service_configs sc
                WHERE sc.primary_model_id = ? OR sc.secondary_model_id = ? OR sc.backup_model_id = ?)",
              r.id,
              r.id,
              r.id
            )
        }

    Repo.all(query)
  end

  @doc """
  Returns all service configurations with their associated models and usage count.
  """
  def service_configs do
    query =
      from r in ServiceConfig,
        order_by: r.id,
        preload: [:primary_model, :secondary_model, :backup_model],
        select_merge: %{
          usage_count:
            fragment(
              "(SELECT count(*) FROM gen_ai_feature_configs fc
                WHERE fc.service_config_id = ?)",
              r.id
            )
        }

    Repo.all(query)
  end

  @doc """
  Checks if a feature configuration exists for the given feature and section.
  """
  def feature_config_exists?(feature, section_id) do
    from(
      g in FeatureConfig,
      where: g.section_id == ^section_id and g.feature == ^feature
    )
    |> Oli.Repo.exists?()
  end

  @doc """
  Returns all feature configurations with their associated service configs and sections.
  """
  def feature_configs do
    query =
      from r in FeatureConfig,
        order_by: r.id,
        preload: [:service_config, :section]

    Repo.all(query)
  end
end
