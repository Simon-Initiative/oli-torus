defmodule Oli.Lti.NRPS.Client do
  @moduledoc "Retrieves complete course rosters, passing each validated page to a staging callback."

  alias Oli.Lti.NRPS.Transport
  @scope "https://purl.imsglobal.org/spec/lti-nrps/scope/contextmembership.readonly"
  @media "application/vnd.ims.lti-nrps.v2.membershipcontainer+json"

  @pagination ~w(page offset cursor limit per_page from start startindex page_size page_token pagetoken bookmark)
  @filters ~w(role rlid resource_link_id since differences)

  @doc "Accepts a verified, unfiltered starting URL for an entire course roster."
  def endpoint(url) do
    with {:ok, uri} <- https_endpoint(url),
         {:ok, params} <- query_params(uri),
         true <-
           Enum.all?(Map.keys(params), &(String.downcase(&1) not in (@filters ++ @pagination))) do
      {:ok, uri}
    else
      _ -> {:error, :untrusted_destination}
    end
  end

  defp https_endpoint(url) when is_binary(url) do
    case URI.new(url) do
      {:ok, %URI{scheme: "https", host: host, userinfo: nil, fragment: nil, path: path} = uri}
      when is_binary(host) and host != "" and is_binary(path) and path != "" ->
        if Transport.allowed_origin?(uri), do: {:ok, uri}, else: {:error, :untrusted_destination}

      _ ->
        {:error, :untrusted_destination}
    end
  end

  defp https_endpoint(_), do: {:error, :untrusted_destination}

  defp query_params(uri) do
    Enum.reduce_while(URI.query_decoder(uri.query || ""), {:ok, %{}}, fn {key, value},
                                                                         {:ok, seen} ->
      if key == "" or not String.valid?(key) or Map.has_key?(seen, key),
        do: {:halt, {:error, :invalid_pagination}},
        else: {:cont, {:ok, Map.put(seen, key, value)}}
    end)
  end

  @doc "Fetches all pages outside business transactions. A stage error aborts the snapshot."
  def retrieve(section, stage, transport \\ Transport)

  def retrieve(section, stage, Transport) do
    Transport.with_connection_reuse(&retrieve_with(section, stage, &1))
  end

  def retrieve(section, stage, transport) do
    retrieve_with(section, stage, &transport.request/4)
  end

  defp retrieve_with(section, stage, request) do
    reg = section.lti_1p3_deployment.registration

    with {:ok, uri} <- endpoint(section.nrps_context_memberships_url),
         {:ok, token} <- token(reg, request) do
      pages(
        uri,
        uri,
        section.context_id,
        {reg, request},
        token,
        stage,
        MapSet.new(),
        0,
        {System.monotonic_time(:second) + 300, 32 * 1024 * 1024}
      )
    end
  end

  defp token(reg, transport) do
    with {:ok, uri} <- https_endpoint(reg.auth_token_url),
         {:ok, key} <- Lti_1p3.get_active_jwk(),
         signer = Joken.Signer.create("RS256", %{"pem" => key.pem}, %{"kid" => key.kid}),
         aud = if(reg.auth_server in [nil, ""], do: reg.auth_token_url, else: reg.auth_server),
         {:ok, jwt, _} <-
           Lti_1p3.JokenConfig.generate_and_sign(
             %{"iss" => reg.client_id, "sub" => reg.client_id, "aud" => aud},
             signer
           ),
         form =
           URI.encode_query(
             grant_type: "client_credentials",
             client_assertion_type: "urn:ietf:params:oauth:client-assertion-type:jwt-bearer",
             client_assertion: jwt,
             scope: @scope
           ),
         {:ok, body, _} <-
           request(
             transport,
             "POST",
             uri,
             [{"content-type", "application/x-www-form-urlencoded"}],
             form
           ),
         {:ok, %{"access_token" => token} = response} <- Jason.decode(body),
         true <- is_binary(token) and token != "",
         type when is_binary(type) <- response["token_type"],
         true <- String.downcase(type) == "bearer",
         scopes when is_binary(scopes) <- Map.get(response, "scope", @scope),
         true <- @scope in String.split(scopes) do
      {:ok, token}
    else
      {:error, reason} when is_atom(reason) or is_tuple(reason) -> {:error, reason}
      _ -> {:error, :credentials}
    end
  end

  defp pages(
         uri,
         origin,
         context,
         {reg, transport} = client,
         token,
         stage,
         visited,
         total,
         {deadline, remaining_bytes}
       ) do
    with true <- MapSet.size(visited) < 500 and System.monotonic_time(:second) < deadline,
         false <- MapSet.member?(visited, uri),
         {:ok, body, headers, token} <- get_page(reg, transport, uri, token),
         true <-
           byte_size(body) <= remaining_bytes and not List.keymember?(headers, "content-range", 0),
         true <-
           Enum.any?(headers, fn {k, v} ->
             k == "content-type" and String.trim(hd(String.split(v, ";"))) == @media
           end),
         {:ok, %{"context" => %{"id" => ^context}, "id" => id, "members" => members}} <-
           Jason.decode(body),
         {:ok, _} <- same_endpoint(origin, id),
         true <- is_list(members) and total + length(members) <= 10_000,
         {:ok, normalized} <- normalize(members),
         {:ok, next} <- next_link(headers, uri, origin),
         :ok <- stage.(normalized) do
      case next do
        nil ->
          :ok

        next ->
          pages(
            next,
            origin,
            context,
            client,
            token,
            stage,
            MapSet.put(visited, uri),
            total + length(members),
            {deadline, remaining_bytes - byte_size(body)}
          )
      end
    else
      {:error, %Jason.DecodeError{}} -> {:error, :invalid_roster}
      {:error, _} = error -> error
      _ -> {:error, :invalid_roster}
    end
  end

  defp get_page(reg, transport, uri, token) do
    fetch = fn t ->
      request(transport, "GET", uri, [{"authorization", "Bearer " <> t}, {"accept", @media}], nil)
    end

    case fetch.(token) do
      {:ok, body, headers} ->
        {:ok, body, headers, token}

      {:error, :expired_token} ->
        with {:ok, fresh} <- token(reg, transport),
             {:ok, body, headers} <- fetch.(fresh),
             do: {:ok, body, headers, fresh}

      error ->
        error
    end
  end

  defp request(transport, method, uri, headers, body) do
    started = System.monotonic_time(:millisecond)
    response = transport.(method, uri, headers, body)
    duration = System.monotonic_time(:millisecond) - started

    status =
      case response do
        {:ok, code, _, _} -> code
        {:error, _} -> 0
      end

    :telemetry.execute([:oli, :roster_sync, :http], %{duration_ms: duration, count: 1}, %{
      method: method,
      status: status
    })

    Appsignal.add_distribution_value("oli.roster_sync.http_ms", duration, %{
      method: method,
      status: to_string(status)
    })

    case response do
      {:ok, 200, headers, body} ->
        {:ok, body, headers}

      {:ok, 401, _, _} ->
        {:error, :expired_token}

      {:ok, 403, _, _} ->
        {:error, :credentials}

      {:ok, 404, _, _} ->
        {:error, :unavailable}

      {:ok, status, headers, _} when status in [429, 503] ->
        {:error, {:retry, retry_after(List.keyfind(headers, "retry-after", 0))}}

      {:ok, status, _, _} when status in 500..599 ->
        {:error, :communication}

      {:ok, _, _, _} ->
        {:error, :invalid_response}

      {:error, _} = error ->
        error
    end
  end

  defp retry_after(nil), do: 0

  defp retry_after({_, value}) do
    case Integer.parse(value) do
      {seconds, ""} when seconds >= 0 ->
        seconds

      _ ->
        case :httpd_util.convert_request_date(String.to_charlist(value)) do
          :bad_date ->
            1

          date ->
            max(
              1,
              :calendar.datetime_to_gregorian_seconds(date) -
                :calendar.datetime_to_gregorian_seconds(:calendar.universal_time())
            )
        end
    end
  end

  defp same_endpoint(origin, url) do
    with {:ok, uri} <- https_endpoint(url),
         true <- {uri.host, uri.port, uri.path} == {origin.host, origin.port, origin.path},
         {:ok, fixed} <- query_params(origin),
         {:ok, all} <- query_params(uri),
         true <- Map.take(all, Map.keys(fixed)) == fixed,
         true <-
           Enum.all?(
             Map.keys(Map.drop(all, Map.keys(fixed))),
             &(String.downcase(&1) in @pagination)
           ) do
      {:ok, uri}
    else
      _ -> {:error, :untrusted_destination}
    end
  end

  # An advertised previous page on the first request proves this isn't a full
  # snapshot. Ignore optional differences links without ever sending a token to them.
  defp next_link(headers, uri, origin) do
    links = for {"link", value} <- headers, link <- :cow_link.parse_link(value), do: link
    relations = fn rel -> Enum.filter(links, &(rel in String.split(&1.rel))) end

    with false <- uri == origin and relations.("prev") ++ relations.("previous") != [] do
      case relations.("next") do
        [] ->
          # A different advertised last page is evidence that a continuation is missing.
          case relations.("last") do
            [] ->
              {:ok, nil}

            [%{target: target}] ->
              if URI.merge(uri, target) == uri,
                do: {:ok, nil},
                else: {:error, :invalid_pagination}

            _ ->
              {:error, :invalid_pagination}
          end

        [%{target: target, attributes: attributes}] ->
          with false <- List.keymember?(attributes, "anchor", 0),
               {:ok, relative} <- URI.new(target),
               {:ok, dest} <- same_endpoint(origin, URI.to_string(URI.merge(uri, relative))) do
            {:ok, dest}
          else
            _ -> {:error, :invalid_pagination}
          end

        _ ->
          {:error, :invalid_pagination}
      end
    else
      _ -> {:error, :invalid_pagination}
    end
  rescue
    _ in [FunctionClauseError, MatchError, ArgumentError] -> {:error, :invalid_pagination}
  end

  defp normalize(members) do
    Enum.reduce_while(members, {:ok, []}, fn
      %{"user_id" => sub, "roles" => roles} = raw, {:ok, acc}
      when is_binary(sub) and byte_size(sub) in 1..255 and is_list(roles) ->
        status = Map.get(raw, "status", "Active")
        name = raw["name"]

        if status in ["Active", "Inactive"] and String.trim(sub) != "" and persistable?(sub) and
             length(roles) <= 100 and
             Enum.all?(roles, &(is_binary(&1) and byte_size(&1) in 1..1024 and persistable?(&1))) and
             (is_nil(name) or (is_binary(name) and byte_size(name) <= 255 and persistable?(name))) do
          row = %{
            subject: sub,
            status: String.downcase(status),
            roles: Enum.sort(Enum.uniq(roles)),
            name: name
          }

          {:cont, {:ok, [row | acc]}}
        else
          {:halt, {:error, :invalid_member}}
        end

      _, _ ->
        {:halt, {:error, :invalid_member}}
    end)
  end

  defp persistable?(text), do: String.valid?(text) and not String.contains?(text, <<0>>)
end
