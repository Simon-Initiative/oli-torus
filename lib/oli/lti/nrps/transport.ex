defmodule Oli.Lti.NRPS.Transport do
  @moduledoc "Bounded HTTPS requests to verified LMS destinations. No redirects or credential logging."

  @doc "Allows HTTPS on port 443 or the explicitly configured local development origin."
  def allowed_origin?(%URI{scheme: "https", host: host, port: port}) do
    port == 443 or not is_nil(local_ca_path(host, port))
  end

  def allowed_origin?(_), do: false

  @doc """
  Sends one TLS request for the original hostname. Connections use a pinned public
  IPv4 address, or loopback for the configured development origin.
  """
  def request(method, %URI{scheme: "https", host: host, port: port} = uri, headers, body) do
    with {:ok, conn} <- connect(host, port) do
      try do
        {reply, _conn} = exchange(conn, method, uri, headers, body)
        public_reply(reply)
      after
        Mint.HTTP.close(conn)
      end
    end
  end

  @doc "Reuses a verified HTTPS connection for roster GETs during one retrieval."
  def with_connection_reuse(retrieve) do
    {:ok, session} = Agent.start_link(fn -> nil end)

    try do
      retrieve.(fn
        "GET", %URI{scheme: "https", host: host, port: port} = uri, headers, nil ->
          Agent.get_and_update(
            session,
            &get(&1, {host, port}, uri, headers),
            :infinity
          )

        method, uri, headers, body ->
          request(method, uri, headers, body)
      end)
    after
      # Stopping the owning process also closes the TLS socket.
      Agent.stop(session)
    end
  end

  defp get({origin, conn}, origin, uri, headers) do
    case exchange(conn, "GET", uri, headers, nil) do
      {{:error, :closed}, closed} ->
        Mint.HTTP.close(closed)
        get(nil, origin, uri, headers)

      result ->
        keep_connection(origin, result)
    end
  end

  defp get(previous, {host, port} = origin, uri, headers) do
    case previous do
      {_, conn} -> Mint.HTTP.close(conn)
      nil -> :ok
    end

    case connect(host, port) do
      {:ok, conn} -> keep_connection(origin, exchange(conn, "GET", uri, headers, nil))
      {:error, _} = error -> {error, nil}
    end
  end

  defp keep_connection(origin, {{:ok, _, _, _} = reply, conn}) do
    {reply, if(Mint.HTTP.open?(conn), do: {origin, conn})}
  end

  defp keep_connection(_origin, {error, conn}) do
    Mint.HTTP.close(conn)
    {public_reply(error), nil}
  end

  defp public_reply({:error, :closed}), do: {:error, :communication}
  defp public_reply(reply), do: reply

  defp connect(host, port) do
    with {:ok, address, tls_options} <- destination(host, port),
         {:ok, conn} <-
           Mint.HTTP.connect(:https, address, port,
             hostname: host,
             mode: :passive,
             protocols: [:http1],
             transport_opts: [timeout: 5_000] ++ tls_options
           ) do
      {:ok, conn}
    else
      {:error, :untrusted_destination} = error -> error
      _ -> {:error, :communication}
    end
  end

  defp exchange(conn, method, uri, headers, body) do
    target = URI.to_string(%URI{path: uri.path || "/", query: uri.query})

    case Mint.HTTP.request(conn, method, target, headers, body) do
      {:ok, conn, ref} ->
        read(conn, ref, System.monotonic_time(:millisecond) + 15_000, %{
          status: nil,
          headers: [],
          body: [],
          size: 0
        })

      {:error, conn, error} ->
        {connection_error(error), conn}
    end
  end

  defp connection_error(%{reason: :closed}), do: {:error, :closed}
  defp connection_error(_), do: {:error, :communication}

  defp destination(host, port) do
    case local_ca_path(host, port) do
      path when is_binary(path) -> {:ok, {127, 0, 0, 1}, [cacertfile: path]}
      nil when port == 443 -> public_destination(host)
      nil -> {:error, :untrusted_destination}
    end
  end

  defp local_ca_path(host, port) do
    case Application.get_env(:oli, __MODULE__) do
      %{local_origin: {^host, ^port}, ca_cert_path: path} -> path
      _ -> nil
    end
  end

  defp public_destination(host) do
    with {:ok, addresses} <- :inet.getaddrs(String.to_charlist(host), :inet) do
      case Enum.find(addresses, &public?/1) do
        nil -> {:error, :untrusted_destination}
        address -> {:ok, address, []}
      end
    end
  end

  defp public?({a, b, c, _}) do
    a not in [0, 10, 127] and a < 224 and
      {a, b} not in [{169, 254}, {192, 168}, {192, 0}, {192, 2}, {198, 18}, {198, 19}] and
      not (a == 172 and b in 16..31) and not (a == 100 and b in 64..127) and
      {a, b, c} not in [{192, 88, 99}, {198, 51, 100}, {203, 0, 113}]
  end

  defp read(conn, ref, deadline, response) do
    remaining = deadline - System.monotonic_time(:millisecond)

    with true <- remaining > 0,
         {:ok, conn, events} <- Mint.HTTP.recv(conn, 0, remaining) do
      case Enum.reduce_while(events, response, fn
             {:status, ^ref, status}, acc ->
               {:cont, %{acc | status: status}}

             {:headers, ^ref, headers}, acc ->
               {:cont, %{acc | headers: acc.headers ++ headers}}

             {:data, ^ref, data}, acc when acc.size + byte_size(data) <= 4_194_304 ->
               {:cont, %{acc | body: [data | acc.body], size: acc.size + byte_size(data)}}

             {:data, ^ref, _}, _ ->
               {:halt, {:error, :response_too_large}}

             {:done, ^ref}, acc ->
               {:halt,
                {:ok, acc.status, acc.headers, IO.iodata_to_binary(Enum.reverse(acc.body))}}

             _, _ ->
               {:halt, {:error, :communication}}
           end) do
        %{} = next -> read(conn, ref, deadline, next)
        result -> {result, conn}
      end
    else
      {:error, conn, error, _events} -> {connection_error(error), conn}
      false -> {{:error, :communication}, conn}
    end
  end
end
