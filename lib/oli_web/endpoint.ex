defmodule OliWeb.Endpoint do
  use Phoenix.Endpoint, otp_app: :oli

  @session_options [
    store: :cookie,
    key: "_oli_key",
    signing_salt: "KydU49lB",
    # LTI form_post launches and embedded delivery require this cross-site cookie.
    same_site: "None",
    secure: true,
    http_only: true
  ]

  socket("/v1/api/state", OliWeb.UserSocket,
    websocket: [connect_info: [session: @session_options]],
    longpoll: false
  )

  # Adaptive exam timers. Session auth (CSRF-checked) also covers secure assessment
  # sessions, which have no client token for the socket above.
  socket("/v1/deadline", OliWeb.DeadlineSocket,
    websocket: [connect_info: [session: @session_options]],
    longpoll: false
  )

  socket("/live", Phoenix.LiveView.Socket,
    websocket: [connect_info: [:user_agent, session: @session_options]]
  )

  # Apply HTTPS/HSTS to static responses as well as dynamic routes. The SSL plug
  # retains the internal health-check exception and respects FORCE_SSL.
  unless Mix.env() == :test do
    plug(Oli.Plugs.SSL,
      rewrite_on: [:x_forwarded_proto],
      hsts: true,
      expires: 31_536_000,
      subdomains: false,
      preload: false,
      log: false
    )
  end

  # Serve at "/" the static files from "priv/static" directory.
  #
  # You should set gzip to true if you are running phx.digest
  # when deploying your static files in production.
  plug(Plug.Static,
    at: "/",
    from: :oli,
    gzip: Mix.env() in [:prod, :preview, :playwright],
    only:
      ~w(assets css fonts images js custom branding vlab favicon.ico robots.txt flame_graphs ebsco superactivity)
  )

  plug Plug.Static, at: "/schemas", from: {:oli, "priv/schemas"}, gzip: true

  if Code.ensure_loaded?(Tidewave) do
    plug Tidewave
  end

  # Code reloading can be explicitly enabled under the
  # :code_reloader configuration of your endpoint.
  if code_reloading? do
    socket("/phoenix/live_reload/socket", Phoenix.LiveReloader.Socket)
    plug(Phoenix.LiveReloader)
    plug(Phoenix.CodeReloader)
  end

  plug(Phoenix.LiveDashboard.RequestLogger,
    param_key: "request_logger",
    cookie_key: "request_logger"
  )

  plug(Plug.RequestId)
  plug(Plug.Telemetry, event_prefix: [:phoenix, :endpoint])

  # Static assets have already been served. Protect dynamic responses, including
  # redirects and errors, before parsers and routing can send a response.
  plug(Oli.Plugs.NoCache)
  plug(OliWeb.Plugs.ContentSecurityPolicy)

  plug(OliWeb.Plugs.RequestParsers,
    parsers: [:urlencoded, :multipart, :json],
    pass: ["*/*"],
    # 512mb is the max body size our file-upload client code can generate.
    length: 512_000_000,
    json_decoder: Phoenix.json_library(),
    body_reader: {OliWeb.CacheBodyReader, :read_body, []}
  )

  plug(Plug.MethodOverride)
  plug(Plug.Head)

  # The session will be stored in the cookie and signed,
  # this means its contents can be read but not tampered with.
  # Set :encryption_salt if you would also like to encrypt it.
  plug(Plug.Session, @session_options)

  plug(OliWeb.Router)
end
