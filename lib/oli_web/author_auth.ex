defmodule OliWeb.AuthorAuth do
  use OliWeb, :verified_routes

  import Plug.Conn
  import Phoenix.Controller

  alias Oli.Accounts
  alias Oli.Auditing.Context
  alias Oli.Accounts.{User, Author}

  require Logger

  # Make the remember me cookie valid for 60 days.
  # If you want bump or reduce this value, also change
  # the token expiry itself in AuthorToken.
  @max_age 60 * 60 * 24 * 60
  @remember_me_cookie "_oli_web_author_remember_me"
  @remember_me_options [sign: true, max_age: @max_age, same_site: "Lax"]

  # Shared by the plugs and their on_mount counterparts so both entry points
  # show the same message.
  @admin_required_message "You are not authorized to access this page."
  @account_admin_required_message "You must be an account admin to access this page."
  @system_admin_required_message "You must be a system admin to access this page."
  @email_confirmation_required_message "You must confirm your email to continue."
  @account_locked_message "Your account has been locked. Please contact support for assistance."

  @doc """
  Logs the author in after a password check. The session is issued and recorded through
  `Oli.Accounts.Audited.issue_session/4` with `:password`; if that fails, the author is sent back
  to the login page.
  """
  def log_in_author(conn, author, params \\ %{}) do
    case Accounts.Audited.issue_session(
           Context.for_actor(author, source: :ui),
           author,
           :password
         ) do
      {:ok, %{token: token}} -> finish_log_in(conn, author, token, params)
      {:error, _reason} -> log_in_failed(conn, author, params)
    end
  end

  defp finish_log_in(conn, author, token, params) do
    # Renew session before linking author account
    conn = renew_session(conn)

    conn = maybe_link_user_author_account(conn, author)

    # Get the return path AFTER account linking to respect any changes made
    author_return_to =
      redirect_path(params["request_path"]) ||
        redirect_path(get_session(conn, :author_return_to)) ||
        signed_in_path(conn)

    conn
    |> delete_session(:author_return_to)
    |> put_token_in_session(token)
    |> put_author_id_in_session(author.id)
    |> maybe_write_remember_me_cookie(token, params)
    |> redirect(to: author_return_to)
  end

  defp maybe_write_remember_me_cookie(conn, token, %{"remember_me" => "true"}) do
    put_resp_cookie(conn, @remember_me_cookie, token, @remember_me_options)
  end

  defp maybe_write_remember_me_cookie(conn, _token, _params) do
    conn
  end

  @doc """
  Creates a new session for the author after it authenticated with an identity provider
  (`:sso` or `:cognito`). The session is issued and recorded through
  `Oli.Accounts.Audited.issue_session/4`.

  Returns `{:ok, conn}`, or `{:error, :session_not_issued}` with nothing written to the browser
  session, so the caller shows its own sign-in error.

  It renews the session ID and clears the whole session
  to avoid fixation attacks. See the renew_session
  function to customize this behaviour.

  It also sets a `:author_live_socket_id` key in the session,
  so LiveView sessions are identified and automatically
  disconnected on log out. The line can be safely removed
  if you are not using LiveView.
  """
  def create_session(conn, author, auth_method) when auth_method in [:sso, :cognito] do
    case Accounts.Audited.issue_session(
           Context.for_actor(author, source: :ui),
           author,
           auth_method
         ) do
      {:ok, %{token: token}} -> {:ok, install_session(conn, author, token)}
      {:error, _reason} -> {:error, :session_not_issued}
    end
  end

  # Like a wrong password: only the error and the typed email reach the login page, and a login
  # started from the link-account page goes back there without leaving the pending link behind.
  defp log_in_failed(conn, author, params) do
    {conn, redirect_to} =
      case get_session(conn, :link_account_user_id) do
        nil ->
          {conn, ~p"/authors/log_in"}

        _user_id ->
          redirect_to =
            case redirect_path(params["request_path"]) do
              nil -> ~p"/users/link_account"
              path -> ~p"/users/link_account?#{%{request_path: path}}"
            end

          {delete_session(conn, :link_account_user_id), redirect_to}
      end

    conn
    |> clear_flash()
    |> put_flash(:error, "We couldn't sign you in. Please try again.")
    |> put_flash(:email, String.slice(author.email || "", 0, 160))
    |> redirect(to: redirect_to)
    |> halt()
  end

  @doc """
  Installs a committed session `token` for `author` in the browser session, renewing the session
  ID. Used by callers that issue the session inside their own transaction.
  """
  def install_session(conn, author, token) do
    conn
    |> renew_session()
    |> put_token_in_session(token)
    # A lot of existing liveviews depends on the current_author_id being in the session.
    # We eventually want to remove this, but for now, we will add it to appease the existing code.
    |> put_author_id_in_session(author.id)
  end

  # This function renews the session ID and erases the whole
  # session to avoid fixation attacks. If there is any data
  # in the session you may want to preserve after log in/log out,
  # you must explicitly fetch the session data before clearing
  # and then immediately set it after clearing, for example:
  #
  #     defp renew_session(conn) do
  #       preferred_locale = get_session(conn, :preferred_locale)
  #
  #       conn
  #       |> configure_session(renew: true)
  #       |> clear_session()
  #       |> put_session(:preferred_locale, preferred_locale)
  #     end
  #
  defp renew_session(conn) do
    # when clearing the session, we want to preserve the following keys
    # so that the renew doesn't affect an user's session or other data
    # unrelated to the author session.
    preserve_session_data =
      get_session(conn)
      |> Map.take([
        "browser_timezone",
        "user_token",
        "user_live_socket_id",
        "current_user_id",
        "datashop_session_id",
        "link_account_user_id",
        "author_return_to",
        # Preserve invitation data for SSO flows
        "invitation_project_slug",
        "invitation_email",
        "invitation_token",
        "validated_invitation_email"
      ])

    conn
    |> configure_session(renew: true)
    |> clear_session()
    |> restore_preserved_session_data(preserve_session_data)
  end

  defp restore_preserved_session_data(conn, data) do
    Enum.reduce(data, conn, fn {key, value}, conn ->
      put_session(conn, key, value)
    end)
  end

  @doc """
  Logs the author out.

  It clears all session data for safety. See renew_session.
  """
  def log_out_author(conn, params \\ %{}) do
    author_token = get_session(conn, :author_token)
    author_token && Accounts.Audited.revoke_session(:author, author_token)

    if author_live_socket_id = get_session(conn, :author_live_socket_id) do
      OliWeb.Endpoint.broadcast(author_live_socket_id, "disconnect", %{})
    end

    redirect_to =
      redirect_path(params["request_path"]) || ~p"/authors/log_in"

    conn
    |> renew_session()
    |> delete_resp_cookie(@remember_me_cookie)
    |> redirect(to: redirect_to)
  end

  @doc """
  Authenticates the author by looking into the session
  and remember me token.
  """
  def fetch_current_author(conn, _opts) do
    {author_token, conn} = ensure_author_token(conn)

    author =
      case author_token do
        nil -> nil
        token -> Accounts.get_author_by_session_token(token)
      end

    conn
    |> assign(:current_author, author)
    |> assign(:is_admin, Accounts.is_admin?(author))
  end

  defp ensure_author_token(conn) do
    if token = get_session(conn, :author_token) do
      # Add basic token format validation
      if valid_token_format?(token) do
        {token, conn}
      else
        {nil, delete_session(conn, :author_token)}
      end
    else
      conn = fetch_cookies(conn, signed: [@remember_me_cookie])

      if token = conn.cookies[@remember_me_cookie] do
        if valid_token_format?(token) do
          {token, put_token_in_session(conn, token)}
        else
          {nil, delete_resp_cookie(conn, @remember_me_cookie)}
        end
      else
        {nil, conn}
      end
    end
  end

  defp valid_token_format?(token) when is_binary(token) do
    byte_size(token) >= 32 and byte_size(token) <= 255
  end

  defp valid_token_format?(_), do: false

  @doc """
  Handles mounting and authenticating the current_author in LiveViews.

  ## `on_mount` arguments

    * `:mount_current_author` - Assigns current_author
      to socket assigns based on author_token, or nil if
      there's no author_token or no matching author.

    * `:ensure_authenticated` - Authenticates the author from the session,
      and assigns the current_author to socket assigns based
      on author_token.
      Redirects to login page if there's no logged author.

    * `:redirect_if_author_is_authenticated` - Authenticates the author from the session.
      Redirects to signed_in_path if there's a logged author.

    * `:ensure_admin`, `:ensure_account_admin`, `:ensure_system_admin` - Behave like
      `:ensure_authenticated` and additionally require a confirmed, unlocked account
      that holds the given admin role, mirroring `require_authenticated_author/2` and
      the `require_admin/2`, `require_account_admin/2` and `require_system_admin/2`
      plugs. Unlike the plugs, they also run on live navigation, so role-restricted
      LiveViews must use them.
      Redirects with the same flash messages and paths as those plugs.

  ## Examples

  Use the `on_mount` lifecycle macro in LiveViews to mount or authenticate
  the current_author:

      defmodule OliWeb.PageLive do
        use OliWeb, :live_view

        on_mount {OliWeb.AuthorAuth, :mount_current_author}
        ...
      end

  Or use the `live_session` of your router to invoke the on_mount callback:

      live_session :authenticated, on_mount: [{OliWeb.AuthorAuth, :ensure_authenticated}] do
        live "/profile", ProfileLive, :index
      end
  """
  def on_mount(:mount_current_author, _params, session, socket) do
    {:cont, mount_current_author(socket, session)}
  end

  def on_mount(:ensure_authenticated, _params, session, socket) do
    socket
    |> mount_current_author(session)
    |> require_author()
  end

  def on_mount(:redirect_if_author_is_authenticated, _params, session, socket) do
    socket = mount_current_author(socket, session)

    if socket.assigns.current_author do
      {:halt, Phoenix.LiveView.redirect(socket, to: signed_in_path(socket))}
    else
      {:cont, socket}
    end
  end

  def on_mount(:ensure_admin, params, session, socket) do
    ensure_role(
      params,
      session,
      socket,
      &Accounts.is_admin?/1,
      @admin_required_message
    )
  end

  def on_mount(:ensure_account_admin, params, session, socket) do
    ensure_role(
      params,
      session,
      socket,
      &Accounts.at_least_account_admin?/1,
      @account_admin_required_message
    )
  end

  def on_mount(:ensure_system_admin, params, session, socket) do
    ensure_role(
      params,
      session,
      socket,
      &Accounts.is_system_admin?/1,
      @system_admin_required_message
    )
  end

  @doc """
  Re-runs the `on_mount(:ensure_admin, ...)` checks against the database for a page that is
  already open. Returns `{:cont, socket}`, or `{:halt, socket}` redirected as that mount would.
  """
  def reauthorize(socket, session, :ensure_admin) do
    with {:cont, socket} <-
           socket
           |> Phoenix.Component.assign(:current_author, author_from_session(session))
           |> maybe_is_admin()
           |> require_author() do
      authorize_role(socket, &Accounts.is_admin?/1, @admin_required_message)
    end
  end

  defp require_author(socket) do
    if socket.assigns.current_author do
      {:cont, socket}
    else
      socket =
        socket
        |> Phoenix.LiveView.put_flash(:error, "You must log in to access this page.")
        |> Phoenix.LiveView.redirect(to: ~p"/authors/log_in")

      {:halt, socket}
    end
  end

  defp ensure_role(params, session, socket, authorized?, message) do
    with {:cont, socket} <- on_mount(:ensure_authenticated, params, session, socket) do
      authorize_role(socket, authorized?, message)
    end
  end

  defp authorize_role(socket, authorized?, message) do
    with {:cont, socket} <- ensure_account_active(socket) do
      case authorized?.(socket.assigns.current_author) do
        true -> {:cont, socket}
        false -> halt_with_flash(socket, :error, message, ~p"/workspaces/course_author")
      end
    end
  end

  # Mirrors require_confirmed_email/1 and check_account_lock/1, which only run on HTTP
  # requests. A LiveView cannot renew the session, so it redirects to an HTTP route whose
  # pipeline clears it.
  defp ensure_account_active(socket) do
    case socket.assigns.current_author do
      %Accounts.Author{email_confirmed_at: nil} ->
        halt_with_flash(socket, :info, @email_confirmation_required_message, ~p"/authors/confirm")

      %Accounts.Author{locked_at: locked_at} when not is_nil(locked_at) ->
        halt_with_flash(socket, :error, @account_locked_message, ~p"/authors/log_in")

      _ ->
        {:cont, socket}
    end
  end

  defp halt_with_flash(socket, kind, message, path) do
    socket =
      socket
      |> Phoenix.LiveView.put_flash(kind, message)
      |> Phoenix.LiveView.redirect(to: path)

    {:halt, socket}
  end

  def mount_current_author(socket, session) do
    socket
    |> Phoenix.Component.assign_new(:current_author, fn -> author_from_session(session) end)
    |> maybe_is_admin()
  end

  defp author_from_session(session) do
    token = session["author_token"]
    if valid_token_format?(token), do: Accounts.get_author_by_session_token(token)
  end

  defp maybe_is_admin(socket) do
    if author = socket.assigns[:current_author] do
      Phoenix.Component.assign(socket, is_admin: Accounts.is_admin?(author))
    else
      Phoenix.Component.assign(socket, is_admin: false)
    end
  end

  @doc """
  Used for routes that require the author to not be authenticated.
  """
  def redirect_if_author_is_authenticated(conn, _opts) do
    if conn.assigns[:current_author] do
      conn
      |> redirect(to: signed_in_path(conn))
      |> halt()
    else
      conn
    end
  end

  @doc """
  Used for routes that require the author to be authenticated.

  If you want to enforce the author email is confirmed before
  they use the application at all, here would be a good place.
  """
  def require_authenticated_author(conn, _opts) do
    if conn.assigns[:current_author] do
      conn
      |> require_confirmed_email()
      |> check_account_lock()
    else
      conn
      |> put_flash(:error, "You must log in to access this page.")
      |> maybe_store_return_to()
      |> redirect(to: ~p"/authors/log_in")
      |> halt()
    end
  end

  defp require_confirmed_email(conn) do
    case conn.assigns[:current_author] do
      nil ->
        conn

      %Accounts.Author{email_confirmed_at: nil} ->
        conn
        |> renew_session()
        |> delete_resp_cookie(@remember_me_cookie)
        |> put_flash(:info, @email_confirmation_required_message)
        |> redirect(to: ~p"/authors/confirm")
        |> halt()

      _ ->
        conn
    end
  end

  defp check_account_lock(conn) do
    case conn.assigns[:current_author] do
      nil ->
        conn

      %Accounts.Author{locked_at: nil} ->
        conn

      _ ->
        conn
        |> renew_session()
        |> delete_resp_cookie(@remember_me_cookie)
        |> put_flash(:error, @account_locked_message)
        |> redirect(to: ~p"/authors/log_in")
        |> halt()
    end
  end

  def require_admin(conn, _opts) do
    if Accounts.is_admin?(conn.assigns[:current_author]) do
      conn
    else
      conn
      |> put_flash(:error, @admin_required_message)
      |> redirect(to: ~p"/workspaces/course_author")
      |> halt()
    end
  end

  def require_account_admin(conn, _opts) do
    if Accounts.at_least_account_admin?(conn.assigns[:current_author]) do
      conn
    else
      conn
      |> put_flash(:error, @account_admin_required_message)
      |> redirect(to: ~p"/workspaces/course_author")
      |> halt()
    end
  end

  def require_content_admin(conn, _opts) do
    if Accounts.at_least_content_admin?(conn.assigns[:current_author]) do
      conn
    else
      conn
      |> put_flash(:error, "You must be a content admin to access this page.")
      |> redirect(to: ~p"/workspaces/course_author")
      |> halt()
    end
  end

  def require_system_admin(conn, _opts) do
    if Accounts.is_system_admin?(conn.assigns[:current_author]) do
      conn
    else
      conn
      |> put_flash(:error, @system_admin_required_message)
      |> redirect(to: ~p"/workspaces/course_author")
      |> halt()
    end
  end

  defp put_token_in_session(conn, token) do
    conn
    |> put_session(:author_token, token)
    |> put_session(:author_live_socket_id, "authors_sessions:#{Base.url_encode64(token)}")
  end

  defp put_author_id_in_session(conn, author_id) do
    conn
    |> put_session(:current_author_id, author_id)
  end

  defp maybe_store_return_to(%{method: "GET"} = conn) do
    put_session(conn, :author_return_to, current_path(conn))
  end

  defp maybe_store_return_to(conn), do: conn

  defp signed_in_path(_conn), do: ~p"/workspaces/course_author"

  defp redirect_path(path) do
    if valid_local_path?(path), do: path, else: nil
  end

  defp valid_local_path?("/" <> rest), do: rest != "" and not String.starts_with?(rest, "/")
  defp valid_local_path?(_), do: false

  @doc """
  Stores the link_account_user_id (if specified) of the user account to link an
  author account to after subsequent successful login.
  """
  def maybe_store_link_account_user_id(conn, %{"link_account_user_id" => link_account_user_id})
      when is_binary(link_account_user_id) and byte_size(link_account_user_id) <= 20 do
    # Do some validation to ensure the user_id is a valid integer and that
    # the user_id is the same as the current_user_id
    with {user_id, ""} <- Integer.parse(link_account_user_id),
         # Ensure positive integer
         true <- user_id > 0,
         %User{id: current_user_id} <- conn.assigns[:current_user],
         true <- current_user_id == user_id do
      conn
      |> put_session(:link_account_user_id, user_id)
    else
      _ ->
        # Don't log detailed error information to prevent information disclosure
        conn
    end
  end

  def maybe_store_link_account_user_id(conn, _params), do: conn

  @doc """
  Links the author account to the user account if specified in the session after successful login.
  """
  def maybe_link_user_author_account(conn, %Author{} = author) do
    if link_account_user_id = get_session(conn, :link_account_user_id) do
      # ensure the user being linked to is logged in
      case conn.assigns do
        %{current_user: user = %User{id: current_user_id}}
        when current_user_id == link_account_user_id ->
          case Accounts.Audited.link_accounts(
                 Oli.Auditing.Context.for_actor(author, source: :ui),
                 user.id,
                 author.id
               ) do
            {:ok, _} ->
              author_return_to = get_session(conn, :author_return_to) || ~p"/users/settings"

              conn
              |> delete_session(:link_account_user_id)
              |> put_session(:author_return_to, author_return_to)
              |> put_flash(
                :info,
                "Your authoring account has been linked to your user account."
              )

            {:error, _} ->
              conn
              |> delete_session(:link_account_user_id)
              |> delete_session(:author_return_to)
              |> put_flash(:error, "Something went wrong. Please try again or contact support.")
              |> redirect(to: ~p"/users/settings")
              |> halt()
          end

        _ ->
          conn
          |> delete_session(:link_account_user_id)
          |> delete_session(:author_return_to)
          |> put_flash(:error, "You must be logged in as a user to link your authoring account.")
          |> redirect(to: ~p"/users/log_in")
          |> halt()
      end
    else
      conn
    end
  end

  def maybe_link_user_author_account(conn, _), do: conn
end
