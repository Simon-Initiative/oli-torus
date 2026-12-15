defmodule Oli.Lti.NRPS.ClientTest do
  use Oli.DataCase, async: true
  import Oli.Factory
  alias Oli.Lti.NRPS.Client

  @url "https://lms.example.edu/members"
  @scope "https://purl.imsglobal.org/spec/lti-nrps/scope/contextmembership.readonly"
  @media "application/vnd.ims.lti-nrps.v2.membershipcontainer+json"
  defmodule ScriptedTransport do
    def request(method, uri, headers, body) do
      [{expected, response} | rest] = Process.get(:responses)
      ^expected = method
      Process.put(:responses, rest)
      send(self(), {:request, method, uri, headers, body})
      response
    end
  end

  setup do
    s = insert(:section, nrps_context_memberships_url: @url)
    reg = %{s.lti_1p3_deployment.registration | auth_token_url: "https://lms.example.edu/token"}
    s = %{s | lti_1p3_deployment: %{s.lti_1p3_deployment | registration: reg}}
    %{section: s}
  end

  defp token(value),
    do: {:ok, 200, [], Jason.encode!(%{access_token: value, token_type: "Bearer", scope: @scope})}

  defp retrieve(s, script) do
    Process.put(:responses, script)

    Client.retrieve(
      s,
      fn records ->
        send(self(), {:members, records})
        :ok
      end,
      ScriptedTransport
    )
  end

  test "a saved pagination URL or filtered endpoint cannot serve as a full course roster" do
    for query <- ["page=2", "cursor=next", "rlid=one", "role=Instructor", "since=1", "id=1&id=2"] do
      assert {:error, :untrusted_destination} = Client.endpoint(@url <> "?" <> query)
    end

    assert {:ok, _} = Client.endpoint(@url <> "?id=course")
  end

  test "requests only the membership scope and refreshes an expired token once", %{section: s} do
    body =
      Jason.encode!(%{
        id: @url,
        context: %{id: s.context_id},
        members: [%{user_id: "u", roles: []}]
      })

    assert :ok =
             retrieve(s, [
               {"POST", token("first")},
               {"GET", {:ok, 401, [], ""}},
               {"POST", token("second")},
               {"GET", {:ok, 200, [{"content-type", @media}], body}}
             ])

    assert_receive {:request, "POST", _, _, encoded}
    assert URI.decode_query(encoded)["scope"] == @scope

    assert_receive {:request, "GET", _, [{"authorization", "Bearer second"}, {"accept", @media}],
                    nil}

    assert_receive {:members, [%{name: nil, status: "active", subject: "u"}]}
    assert [] == Process.get(:responses)
  end

  test "rejects invalid credentials, truncated containers and repeated unauthorized responses", %{
    section: s
  } do
    for payload <- [
          %{access_token: "a", token_type: %{}},
          %{access_token: "a", token_type: "Bearer", scope: []},
          %{access_token: "a", token_type: "Bearer", scope: "something_else"}
        ] do
      assert {:error, :credentials} =
               retrieve(s, [{"POST", {:ok, 200, [], Jason.encode!(payload)}}])
    end

    assert {:error, :expired_token} =
             retrieve(s, [
               {"POST", token("a")},
               {"GET", {:ok, 401, [], ""}},
               {"POST", token("b")},
               {"GET", {:ok, 401, [], ""}}
             ])

    for {response, expected} <- [
          {{:ok, 200, [{"content-type", @media}], "{"}, :invalid_roster},
          {{:ok, 200, [{"content-type", "text/html"}], "{}"}, :invalid_roster},
          {{:ok, 403, [], ""}, :credentials},
          {{:ok, 404, [], ""}, :unavailable},
          {{:ok, 500, [], ""}, :communication},
          {{:error, :communication}, :communication}
        ] do
      assert {:error, ^expected} = retrieve(s, [{"POST", token("a")}, {"GET", response}])
    end

    refute_received {:members, _}
  end
end

defmodule Oli.Lti.NRPS.LocalOriginTest do
  use ExUnit.Case, async: false

  alias Oli.Lti.NRPS.{Client, Transport}

  test "a nonstandard HTTPS port requires an exact development origin" do
    url = "https://moodle.test:8443/members"
    original = Application.fetch_env(:oli, Transport)

    on_exit(fn ->
      case original do
        {:ok, value} -> Application.put_env(:oli, Transport, value)
        :error -> Application.delete_env(:oli, Transport)
      end
    end)

    Application.delete_env(:oli, Transport)
    assert {:error, :untrusted_destination} = Client.endpoint(url)

    Application.put_env(:oli, Transport, %{
      local_origin: {"moodle.test", 8443},
      ca_cert_path: "/local-ca.crt"
    })

    assert {:ok, %URI{port: 8443}} = Client.endpoint(url)
    assert {:ok, %URI{port: 443}} = Client.endpoint("https://lms.example.edu/members")

    for rejected <- [
          "http://moodle.test:8443/members",
          "https://moodle.test:8444/members",
          "https://another.test:8443/members",
          url <> "?role=Instructor"
        ] do
      assert {:error, :untrusted_destination} = Client.endpoint(rejected)
    end

    assert {:error, :untrusted_destination} =
             Transport.request("GET", URI.parse("https://another.test:8443/members"), [], nil)
  end
end
