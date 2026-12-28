defmodule Oli.GenAI.TestProviders do
  @moduledoc """
  Unaudited Provider writes for test setup. Administrative writes use `Oli.GenAI.Audited`.
  """

  alias Oli.GenAI.{Configuration, Provider}

  @doc "Creates a Provider from `attrs`."
  @spec create(map()) :: {:ok, %Provider{}} | {:error, term()}
  def create(attrs), do: Configuration.save_provider(%Provider{}, attrs)

  @doc "Updates `provider` with `attrs`."
  @spec update(%Provider{}, map()) :: {:ok, %Provider{}} | {:error, term()}
  def update(provider, attrs), do: Configuration.save_provider(provider, attrs)

  @doc "Deletes `provider`; a Provider still referenced by registered models returns an error."
  @spec delete(%Provider{}) :: {:ok, %Provider{}} | {:error, term()}
  def delete(provider), do: Configuration.delete_provider(provider)
end
