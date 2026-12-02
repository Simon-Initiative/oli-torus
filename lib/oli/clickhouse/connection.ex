defmodule Oli.Clickhouse.Connection do
  @moduledoc "Builds ClickHouse HTTP endpoints from Torus connection settings."

  @doc """
  Builds an HTTP endpoint with optional query parameters.

  Secure mode uses HTTPS. Otherwise, an HTTPS scheme in the configured host
  still selects HTTPS for compatibility with existing configurations.
  """
  def http_url(config, params \\ nil) do
    host =
      config
      |> Map.get(:host, "localhost")
      |> to_string()
      |> String.trim()

    uri =
      case URI.parse(host) do
        %URI{scheme: scheme} = uri when scheme in ["http", "https", "tcp"] -> uri
        _ -> URI.parse("http://" <> host)
      end

    scheme = if config[:secure] || uri.scheme == "https", do: "https", else: "http"
    query = if is_nil(params), do: nil, else: URI.encode_query(params)

    %URI{
      scheme: scheme,
      host: uri.host,
      port: config[:http_port] || 8123,
      path: "/",
      query: query
    }
    |> URI.to_string()
  end
end
