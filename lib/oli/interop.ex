defmodule Oli.Interop do
  import Ecto.Query, warn: false
  alias Oli.Repo
  alias Oli.Interop.ApiKey

  @doc """
  List all api keys.
  """
  def list_api_keys do
    Repo.all(ApiKey)
  end

  @doc """
  Retrieve a key by its id.
  """
  def get_key(id) do
    Repo.get!(ApiKey, id)
  end

  @doc """
  Creates a changeset for a key.
  """
  def change_key(%ApiKey{} = key) do
    ApiKey.changeset(key, %{})
  end

  @doc """
  Validates that a key can be used for the payments scope.

  Returns true if valid, false if not.
  """
  def validate_for_payments(code) do
    validate(code, :payments_enabled)
  end

  @doc """
  Validates that a key can be used for the products scope.

  Returns true if valid, false if not.
  """
  def validate_for_products(code) do
    validate(code, :products_enabled)
  end

  @doc """
  Validates that a key can be used for the activity registration scope.

  Returns true if valid, false if not.
  """
  def validate_for_registration(code) do
    validate(code, :registration_enabled)
  end

  def validate_for_automation_setup(code) do
    validate(code, :automation_setup_enabled)
  end

  @doc """
  Returns the enabled key for the payments scope that `code` matches, or `nil`. The payments
  API records the key as a reference of the codes it generates.
  """
  @spec payments_key(String.t()) :: %ApiKey{} | nil
  def payments_key(code), do: enabled_key(code, :payments_enabled)

  defp validate(code, field), do: not is_nil(enabled_key(code, field))

  defp enabled_key(code, field) do
    hash = :crypto.hash(:md5, code) |> Base.encode16()

    case Repo.get_by(ApiKey, hash: hash) do
      nil ->
        nil

      key ->
        case Map.get(key, field) == true and key.status == :enabled do
          true -> key
          false -> nil
        end
    end
  end

  @doc """
  Returns the registration namespace present in a key.
  """
  def get_namespace(code) do
    hash = :crypto.hash(:md5, code) |> Base.encode16()

    case Repo.get_by(ApiKey, hash: hash) do
      nil -> nil
      key -> Map.get(key, :registration_namespace)
    end
  end
end
