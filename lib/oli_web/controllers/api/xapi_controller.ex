defmodule OliWeb.Api.XAPIController do
  @moduledoc """
  Endpoints to allow client-side posting of xapi statements.
  """
  alias Oli.Accounts.SyntheticUsers
  alias Oli.Analytics.XAPI
  require Logger

  use OliWeb, :controller

  @doc """
  Emits the given client-side event. Events of synthetic users (see `Oli.Accounts.SyntheticUsers`)
  are accepted but not emitted.
  """
  def emit(conn, %{"event" => event, "key" => key}) do
    current_user = conn.assigns[:current_user]

    case SyntheticUsers.synthetic?(current_user) do
      true -> json(conn, %{"result" => "success"})
      false -> emit_event(conn, event, key, current_user)
    end
  end

  defp emit_event(conn, event, key, current_user) do
    # Add the host_name to the event, which is used to construct the xapi statement
    event =
      Map.put(event, "host_name", host_name())
      |> Map.put("key", key)

    case XAPI.construct_bundle(event, current_user.id) do
      {:ok, bundle} ->
        XAPI.emit(bundle)
        json(conn, %{"result" => "success"})

      {:error, e} ->
        Logger.error("Error constructing xapi bundle: #{inspect(e)}")
        Oli.Utils.Appsignal.capture_error("Error constructing xapi bundle: #{inspect(e)}")

        json(conn, %{"result" => "failure", "reason" => e})
    end
  end

  defp host_name() do
    Application.get_env(:oli, OliWeb.Endpoint)
    |> Keyword.get(:url)
    |> Keyword.get(:host)
  end
end
