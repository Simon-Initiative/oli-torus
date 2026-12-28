defmodule Oli.Delivery.Depot.DepotDesc do
  @enforce_keys [:name, :schema, :table_name_prefix, :key_field, :table_id_field]

  defstruct name: nil,
            schema: nil,
            table_name_prefix: nil,
            key_field: nil,
            table_id_field: nil

  @doc """
  Returns the name of the depot table for `value` (the table ID, such as a section ID),
  creating its atom when needed. Use `existing_table_name/2` for IDs that may never have had a
  table, since atoms are never freed.
  """
  @spec table_name(%__MODULE__{}, term()) :: atom()
  def table_name(depot_desc, value) do
    depot_desc |> table_name_string(value) |> String.to_atom()
  end

  @doc """
  Returns the table's name only when its atom already exists, without creating one; `:error`
  means no table by that name was ever created on this node.
  """
  @spec existing_table_name(%__MODULE__{}, term()) :: {:ok, atom()} | :error
  def existing_table_name(depot_desc, value) do
    {:ok, depot_desc |> table_name_string(value) |> String.to_existing_atom()}
  rescue
    ArgumentError -> :error
  end

  defp table_name_string(depot_desc, value), do: "#{depot_desc.table_name_prefix}_#{value}"
end
