defmodule Oli.Lti.NRPS.Transport do
  @moduledoc "Bounded HTTPS requests to verified LMS destinations. No redirects or credential logging."

  @doc "Sends one request using TLS for the original hostname and a pinned public IPv4 address."
  def request(method, %URI{scheme: "https", host: host, port: 443} = uri, headers, body) do
    with {:ok, addresses} <- :inet.getaddrs(String.to_charlist(host), :inet),
         [address | _] <- Enum.filter(addresses, &public?/1),
         {:ok, conn} <-
           Mint.HTTP.connect(:https, address, 443,
             hostname: host,
             mode: :passive,
             protocols: [:http1],
             transport_opts: [timeout: 5_000]
           ) do
      try do
        target = URI.to_string(%URI{path: uri.path || "/", query: uri.query})

        with {:ok, conn, ref} <- Mint.HTTP.request(conn, method, target, headers, body) do
          read(conn, ref, System.monotonic_time(:millisecond) + 15_000, %{
            status: nil,
            headers: [],
            body: [],
            size: 0
          })
        else
          _ -> {:error, :communication}
        end
      after
        Mint.HTTP.close(conn)
      end
    else
      [] -> {:error, :untrusted_destination}
      _ -> {:error, :communication}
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
        result -> result
      end
    else
      _ -> {:error, :communication}
    end
  end
end
