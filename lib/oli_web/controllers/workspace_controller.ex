defmodule OliWeb.WorkspaceController do
  use OliWeb, :controller

  alias Oli.Accounts
  alias Oli.Accounts.Author
  alias Oli.Auditing.Context

  def account(conn, _params) do
    author = conn.assigns.current_author

    render(
      conn,
      "account.html",
      title: "Account",
      active: :account,
      preferences: author.preferences,
      title: "Account",
      changeset: Author.noauth_changeset(author)
    )
  end

  def fetch_preferences(conn, _params) do
    author = conn.assigns.current_author

    case Accounts.get_author_by_email(author.email) do
      author ->
        conn
        |> json(author.preferences)
    end
  end

  def update_preferences(conn, preferences) do
    author = conn.assigns.current_author
    context = Context.for_actor(author, source: :api)

    case Accounts.Audited.update_preferences(context, author, preferences) do
      {:ok, _author} ->
        conn
        |> send_resp(200, "Ok")

      {:error, _reason} ->
        conn
        |> send_resp(500, "Failed to update preferences")
    end
  end
end
