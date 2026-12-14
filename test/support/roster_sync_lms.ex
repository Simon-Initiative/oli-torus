defmodule Oli.Test.RosterSyncLMS do
  @moduledoc "Controlled NRPS transport for headless and LiveView tests."
  alias Oli.Repo

  @url "https://lms.example.edu/course/roster"

  @doc "Makes the section eligible for preview and approval for the duration of the test."
  def configure(section) do
    registration = section.lti_1p3_deployment.registration

    registration
    |> Ecto.Changeset.change(auth_token_url: "https://lms.example.edu/token")
    |> Repo.update!()

    old_scopes = Application.get_env(:oli, :roster_sync_scopes)
    old_transport = Application.get_env(:oli, :nrps_transport)
    Application.put_env(:oli, :nrps_transport, __MODULE__)

    Application.put_env(:oli, :roster_sync_scopes, %{
      to_string(section.id) => %{
        "deployment_id" => section.lti_1p3_deployment_id,
        "context_id" => section.context_id,
        "endpoint" => @url,
        "mode" => "apply"
      }
    })

    ExUnit.Callbacks.on_exit(fn ->
      restore(:roster_sync_scopes, old_scopes)
      restore(:nrps_transport, old_transport)
    end)

    :ok
  end

  @doc "Supplies an OAuth token or the configured page to the worker in the calling test."
  def request("POST", _uri, _, _body) do
    {:ok, 200, [], Jason.encode!(%{access_token: "test", token_type: "Bearer"})}
  end

  def request("GET", uri, [{"authorization", "Bearer test"} | _], nil) do
    Process.get(:lms_pages) |> Map.fetch!(URI.to_string(uri))
  end

  @doc "Builds a full course membership page."
  def page(section, members, headers \\ []) do
    {:ok, 200,
     [{"content-type", "application/vnd.ims.lti-nrps.v2.membershipcontainer+json"} | headers],
     Jason.encode!(%{id: @url, context: %{id: section.context_id}, members: members})}
  end

  defp restore(key, nil), do: Application.delete_env(:oli, key)
  defp restore(key, value), do: Application.put_env(:oli, key, value)
end
