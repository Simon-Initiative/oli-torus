defmodule OliWeb.CookieConsentController do
  use OliWeb, :controller
  require Logger

  alias Oli.Accounts
  alias Oli.Auditing.Context
  alias Oli.Consent

  def persist_cookies(conn, params) do
    cookies = Map.get(params, "cookies")
    current_user = Map.get(conn.assigns, :current_user)

    if current_user != nil do
      cookies =
        Enum.map(cookies, fn cookie ->
          %{"expiresIso" => expiresIso, "name" => name, "value" => value} = cookie

          {:ok, expiration} = Timex.parse(expiresIso, "{ISO:Extended:Z}")
          expiration = DateTime.truncate(expiration, :second)

          %{name: name, value: value, expiration: expiration}
        end)

      context = Context.for_actor(current_user, source: :ui)

      case Accounts.Audited.update_cookie_consent(context, current_user, cookies) do
        {:ok, _count} ->
          json(conn, %{"result" => "success", "info" => "cookies persisted"})

        {:error, _reason} ->
          conn
          |> put_status(:internal_server_error)
          |> json(%{"result" => "failure", "info" => "cookies not persisted"})
      end
    else
      json(conn, %{"result" => "success", "info" => "user not found"})
    end
  end

  def retrieve(conn, _params) do
    current_user = Map.get(conn.assigns, :current_user)

    if current_user != nil do
      cookies = Consent.retrieve_cookies(current_user.id)
      json(conn, cookies)
    else
      json(conn, %{"result" => "no-op"})
    end
  end
end
