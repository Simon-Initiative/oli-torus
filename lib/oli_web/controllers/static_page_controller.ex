defmodule OliWeb.StaticPageController do
  use OliWeb, :controller

  import Oli.Branding

  alias Oli.Accounts
  alias Oli.Auditing.Context

  plug Oli.Plugs.RestrictAdminAccess when action in [:index]

  def index(conn, _params) do
    if conn.assigns.current_user,
      do: render(conn, "index_logged_in.html"),
      else:
        conn
        |> maybe_put_request_path()
        |> render("index.html")
  end

  defp maybe_put_request_path(%{params: %{"request_path" => enrollment_path}} = conn),
    do: Plug.Conn.put_session(conn, :enrollment_path, enrollment_path)

  defp maybe_put_request_path(conn), do: conn

  def unauthorized(conn, _params) do
    render(conn, "unauthorized.html")
  end

  def not_found(conn, _params) do
    render(conn, "not_found.html")
  end

  def math_syntax(conn, _params) do
    render(conn, "math_syntax.html")
  end

  @doc """
  Stores a supported browser timezone in the session, returning 422 without changing
  the session when the timezone is missing or invalid.
  """
  def timezone(conn, params) do
    with %{"browser_timezone" => browser_timezone} when is_binary(browser_timezone) <- params,
         true <- Tzdata.zone_exists?(browser_timezone) do
      conn
      |> put_session("browser_timezone", browser_timezone)
      |> send_resp(200, "Ok")
    else
      _ -> send_resp(conn, 422, "Invalid browser timezone")
    end
  end

  def site_webmanifest(conn, _params) do
    conn
    |> json(%{
      "name" => brand_name(),
      "short_name" => brand_name(),
      "icons" => [
        %{
          "src" => favicons("android-chrome-192x192.png"),
          "sizes" => "192x192",
          "type" => "image/png"
        },
        %{
          "src" => favicons("android-chrome-512x512.png"),
          "sizes" => "512x512",
          "type" => "image/png"
        }
      ],
      "theme_color" => "#ffffff",
      "background_color" => "#ffffff",
      "display" => "standalone"
    })
  end

  def set_session(conn, %{"dismissed_message" => message_id}) do
    dismissed_messages = get_session(conn, :dismissed_messages) || []
    id = String.to_integer(message_id)

    conn
    |> put_session(:dismissed_messages, [id | dismissed_messages])
    |> send_resp(200, "Ok")
  end

  def list_timezones(conn, _params) do
    timezones =
      Enum.map(Tzdata.zone_list(), fn tz ->
        {tz, tz}
      end)
      |> Enum.map(&Tuple.to_list/1)

    conn
    |> json(%{
      "timezones" => timezones
    })
  end

  def update_timezone(conn, %{
        "timezone" => %{"timezone" => timezone, "redirect_to" => redirect_to}
      }) do
    redirect_to = validate_path(conn, redirect_to)

    # "browser" is a special value which means "use the browser's timezone"
    # internally, this is the default and is represented as nil in the user's preferences
    timezone =
      case timezone do
        "browser" -> nil
        _ -> timezone
      end

    conn =
      case update_session_timezone(conn, timezone) do
        :ok -> put_flash(conn, :info, "Timezone updated successfully.")
        {:error, _} -> put_flash(conn, :error, "There was an error updating the timezone.")
      end

    redirect(conn, to: redirect_to)
  end

  def update_user_preference(conn, %{
        "user_preference" => %{
          "key" => "show_math_previews?",
          "value" => value,
          "redirect_to" => redirect_to
        }
      }) do
    redirect_to = validate_path(conn, redirect_to)
    value = value == "true"

    conn =
      case maybe_update_user_preference(conn, :show_math_previews?, value) do
        :ok -> put_flash(conn, :info, "Preference updated successfully.")
        {:error, _} -> put_flash(conn, :error, "There was an error updating the preference.")
      end

    redirect(conn, to: redirect_to)
  end

  defp validate_path(_, "/" <> _ = path), do: path
  defp validate_path(conn, _), do: Routes.static_page_path(conn, :index)

  # Updates the author and user of the session together; the first one acts.
  defp update_session_timezone(conn, timezone) do
    case Enum.reject([conn.assigns[:current_author], conn.assigns[:current_user]], &is_nil/1) do
      [] ->
        :ok

      [account | _] = accounts ->
        context = Context.for_actor(account, source: :ui)

        case Accounts.Audited.update_timezone(context, accounts, timezone) do
          {:ok, _accounts} -> :ok
          {:error, error} -> {:error, error}
        end
    end
  end

  defp maybe_update_user_preference(
         %Plug.Conn{assigns: %{current_user: user}},
         key,
         value
       )
       when not is_nil(user) do
    context = Context.for_actor(user, source: :ui)

    case Accounts.Audited.update_preferences(context, user, %{key => value}) do
      {:ok, _} -> :ok
      {:error, error} -> {:error, error}
    end
  end

  defp maybe_update_user_preference(_conn, _key, _value), do: :ok
end
