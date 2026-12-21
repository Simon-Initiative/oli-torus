defmodule Oli.Analytics.DataTables.DataTable do
  alias CSV

  defstruct headers: [],
            rows: []

  @type t() :: %__MODULE__{
          headers: [key: :atom],
          rows: [any()]
        }

  def new(rows \\ []), do: %__MODULE__{rows: rows}

  def headers(%__MODULE__{} = table, headers) do
    %{table | headers: headers}
  end

  def rows(%__MODULE__{} = table, rows) do
    %{table | rows: rows}
  end

  @doc "Encodes rows as CSV with optional encoder settings."
  def to_csv_content(table, opts \\ [])

  def to_csv_content(%__MODULE__{headers: [], rows: rows}, opts) do
    rows
    |> CSV.encode(opts)
    |> Enum.join()
  end

  def to_csv_content(%__MODULE__{headers: headers, rows: rows}, opts) do
    rows
    |> CSV.encode(Keyword.put(opts, :headers, headers))
    |> Enum.join()
  end
end
