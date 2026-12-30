defmodule OliWeb.PreviewContext do
  @moduledoc """
  Carries an author's preview context (see `Oli.Delivery.PreviewContext`) between the
  browser tab and the server.

  The context travels as a signed token, never in the session: in the `preview_ctx` query
  param, the `x-torus-preview-context` header or the LiveView connect params. Every request
  re-validates it against the logged-in author, so a token is useless without that author's
  login. When a context is applied, `current_user` becomes the preview user and the
  previous `current_user` (the real login, if any) is kept in `real_user`.
  """

  require Logger

  alias Oli.Accounts
  alias Oli.Accounts.{Author, User}
  alias Oli.Delivery.PreviewContext, as: Context
  alias Oli.Delivery.Sections
  alias Oli.Delivery.Sections.Section
  alias OliWeb.Common.SessionContext

  @salt "preview context"
  @max_age 24 * 60 * 60

  @param "preview_ctx"
  @header "x-torus-preview-context"
  @entry_param "preview_entry"

  @doc "The query and connect param that carries the token."
  def param, do: @param

  @doc "The request header that carries the token."
  def header, do: @header

  @doc """
  Signs a token for the context. It holds only the author, preview user and section ids.
  """
  @spec sign(Context.t()) :: String.t()
  def sign(%Context{
        author: %Author{id: author_id},
        preview_user: %User{id: user_id},
        section: %Section{id: section_id}
      }) do
    Phoenix.Token.sign(OliWeb.Endpoint, @salt, %{
      "a" => author_id,
      "u" => user_id,
      "s" => section_id
    })
  end

  @doc """
  Verifies a token signed by `sign/1` and not older than 24 hours.

  Returns `{:ok, %{author_id: id, preview_user_id: id, section_id: id}}` or
  `{:error, :invalid | :expired}`.
  """
  @spec verify(String.t()) ::
          {:ok,
           %{author_id: pos_integer(), preview_user_id: pos_integer(), section_id: pos_integer()}}
          | {:error, :invalid | :expired}
  def verify(token) when is_binary(token) do
    case Phoenix.Token.verify(OliWeb.Endpoint, @salt, token, max_age: @max_age) do
      {:ok, %{"a" => author_id, "u" => user_id, "s" => section_id}}
      when is_integer(author_id) and is_integer(user_id) and is_integer(section_id) ->
        {:ok, %{author_id: author_id, preview_user_id: user_id, section_id: section_id}}

      {:error, :expired} ->
        {:error, :expired}

      _ ->
        {:error, :invalid}
    end
  end

  def verify(_token), do: {:error, :invalid}

  @doc """
  Decides the preview context of a request or LiveView mount.

    * With a token: the token must be valid for `author` and `section`. When it is not and
      `remint: true` is given, a fresh context is established for the author (for example
      after a reset); otherwise the error is returned. It never falls back to another user.
    * Without a token: a context is established only for an admin author in a section when
      there is no real user (a legacy session of a shared hidden instructor counts as none), or, on an Instructor View route or a preview entry link (see
      `entry_path/1`) (`instructor_view: true`), when the real user is not an instructor of
      the section. Otherwise returns `:none`.
    * A project preview section (`type: :preview`) always needs a context: without a token,
      one is established for the logged-in author when `remint: true` is given, whoever else
      is logged in; otherwise `{:error, :missing_context}` is returned.

  Returns `{:ok, context, token, :existing | :new}`, `:none` or `{:error, reason}`.
  """
  @spec resolve(String.t() | nil, Author.t() | nil, User.t() | nil, Section.t() | nil, keyword()) ::
          {:ok, Context.t(), String.t(), :existing | :new} | :none | {:error, atom()}
  def resolve(token, author, real_user, section, opts \\ [])

  def resolve(nil, author, _real_user, %Section{type: :preview} = section, opts) do
    case Keyword.get(opts, :remint, false) do
      true ->
        establish(author, section)

      false ->
        log_rejection(:missing_context, author, section)
        {:error, :missing_context}
    end
  end

  def resolve(nil, author, real_user, section, opts) do
    case establish?(author, real_user, section, Keyword.get(opts, :instructor_view, false)) do
      true -> establish(author, section)
      false -> :none
    end
  end

  def resolve(token, author, _real_user, section, opts) do
    case validate(token, author, section) do
      {:ok, context} ->
        {:ok, context, token, :existing}

      {:error, reason} ->
        log_rejection(reason, author, section)

        case {Keyword.get(opts, :remint, false), section} do
          {true, %Section{}} -> establish(author, section)
          _ -> {:error, reason}
        end
    end
  end

  @doc """
  Reads the token from the `x-torus-preview-context` header, then from the `preview_ctx`
  query param. The conn's query params must be fetched.
  """
  @spec token_from_conn(Plug.Conn.t()) :: String.t() | nil
  def token_from_conn(conn) do
    case Plug.Conn.get_req_header(conn, @header) do
      [token | _] when token != "" -> token
      _ -> non_empty(conn.query_params[@param])
    end
  end

  @doc """
  Reads the token from the LiveView params, then from the connect params (connected mount
  only).
  """
  @spec token_from_socket(Phoenix.LiveView.Socket.t(), map() | atom()) :: String.t() | nil
  def token_from_socket(socket, params) do
    case params do
      %{@param => token} when is_binary(token) and token != "" ->
        token

      _ ->
        case Phoenix.LiveView.connected?(socket) do
          true -> non_empty((Phoenix.LiveView.get_connect_params(socket) || %{})[@param])
          false -> nil
        end
    end
  end

  @doc """
  Applies the context to the conn: `current_user` becomes the preview user, the previous
  `current_user` moves to `real_user`, and `preview_context`, `preview_token` and `ctx` are
  set. A redirect to a `/sections/...` path in the response keeps the token.
  """
  @spec apply_to_conn(Plug.Conn.t(), Context.t(), String.t()) :: Plug.Conn.t()
  def apply_to_conn(conn, %Context{} = context, token) do
    conn =
      conn
      |> Plug.Conn.assign(:real_user, conn.assigns[:current_user])
      |> Plug.Conn.assign(:current_user, Accounts.preload_platform_roles(context.preview_user))
      |> Plug.Conn.assign(:preview_context, context)
      |> Plug.Conn.assign(:preview_token, token)
      |> Plug.Conn.register_before_send(&keep_token_in_redirect(&1, token))

    Plug.Conn.assign(conn, :ctx, SessionContext.init(conn))
  end

  @doc """
  Returns the user logged in to the browser from conn or socket `assigns`: `real_user` when a
  preview context is applied (the preview user is `current_user` then), and `current_user`
  otherwise. A section role that grants access is read from this user, never from a preview
  user, whose enrollment role does not follow later changes to the author's admin role.
  """
  @spec real_user(map()) :: User.t() | nil
  def real_user(%{preview_context: %Context{}} = assigns), do: assigns[:real_user]
  def real_user(assigns), do: assigns[:current_user]

  @doc "The id of the section the request's preview context belongs to, or `nil` without one."
  @spec section_id(map()) :: pos_integer() | nil
  def section_id(%{preview_context: %Context{section: %Section{id: id}}}), do: id
  def section_id(_assigns), do: nil

  @doc """
  Applies the context to the socket, like `apply_to_conn/3`. `real_user` must already be
  assigned. The session context (`ctx`) is built later by `OliWeb.LiveSessionPlugs.SetCtx`.
  """
  @spec apply_to_socket(Phoenix.LiveView.Socket.t(), Context.t(), String.t()) ::
          Phoenix.LiveView.Socket.t()
  def apply_to_socket(socket, %Context{} = context, token) do
    Phoenix.Component.assign(socket,
      current_user: Accounts.preload_platform_roles(context.preview_user),
      preview_context: context,
      preview_token: token
    )
  end

  @doc """
  Returns `path_or_uri` (path and query only) with the `preview_ctx` param set to `token`.
  Without a token, `path_or_uri` is returned unchanged.
  """
  @spec with_token(String.t(), String.t() | nil) :: String.t()
  def with_token(path_or_uri, nil), do: path_or_uri
  def with_token(path_or_uri, token), do: put_query_param(path_or_uri, @param, token)

  @doc """
  Returns the delivery `path` as a preview entry link, for links from the section's management
  pages into its delivery. An admin following it enters the preview as their preview user even
  when a real user is logged in to the browser, the same rule as Instructor View routes (see
  `resolve/5`). For anyone else it is the ordinary link.
  """
  @spec entry_path(String.t()) :: String.t()
  def entry_path(path), do: put_query_param(path, @entry_param, "true")

  @doc "Whether the request or LiveView `params` come from a preview entry link (see `entry_path/1`)."
  @spec entry_requested?(map()) :: boolean()
  def entry_requested?(params), do: params[@entry_param] == "true"

  defp put_query_param(path_or_uri, key, value) do
    uri = URI.parse(path_or_uri)

    query =
      (uri.query || "")
      |> URI.decode_query()
      |> Map.put(key, value)
      |> URI.encode_query()

    URI.to_string(%URI{path: uri.path, query: query, fragment: uri.fragment})
  end

  defp keep_token_in_redirect(%Plug.Conn{status: status} = conn, token)
       when status in 300..399 do
    case Plug.Conn.get_resp_header(conn, "location") do
      ["/sections/" <> _ = location] ->
        Plug.Conn.put_resp_header(conn, "location", with_token(location, token))

      _ ->
        conn
    end
  end

  defp keep_token_in_redirect(conn, _token), do: conn

  defp establish?(author, real_user, %Section{} = section, instructor_view?) do
    Accounts.is_admin?(author) and
      (no_real_user?(real_user) or
         (instructor_view? and not Sections.is_instructor?(real_user, section.slug)))
  end

  defp establish?(_author, _real_user, _section, _instructor_view?), do: false

  # A browser that the removed admin entry left logged in as a section's shared hidden
  # instructor counts as having no real user, so it never keeps acting as that shared user.
  defp no_real_user?(nil), do: true
  defp no_real_user?(%User{hidden: hidden}), do: hidden

  defp establish(author, section) do
    case Context.establish(author, section) do
      {:ok, context} ->
        {:ok, context, sign(context), :new}

      {:error, reason} ->
        log_rejection(reason, author, section)
        {:error, reason}
    end
  end

  @doc """
  Validates `token` for the logged-in `author`: the author must own the token's current preview
  user and may still preview `section`. Requests that name no section (activity, state and
  lifecycle APIs, the user socket) are checked against the section the token was issued for,
  so a revoked access is rejected on them too. A project preview section only accepts a token
  issued for it.

  Returns `{:ok, %Oli.Delivery.PreviewContext{}}` or `{:error, reason}`.
  """
  @spec validate(String.t() | nil, Author.t() | nil, Section.t() | nil) ::
          {:ok, Context.t()} | {:error, atom()}
  def validate(token, author, section \\ nil) do
    with {:ok, %{author_id: author_id, preview_user_id: user_id, section_id: section_id}} <-
           verify(token),
         :ok <- same_author(author, author_id),
         {:ok, section} <- token_section(section, section_id) do
      Context.validate(author, user_id, section)
    end
  end

  defp token_section(%Section{type: :preview, id: id}, section_id) when id != section_id,
    do: {:error, :section_mismatch}

  defp token_section(%Section{} = section, _section_id), do: {:ok, section}

  defp token_section(nil, section_id) do
    case Sections.get_section_by(id: section_id) do
      %Section{} = section -> {:ok, section}
      nil -> {:error, :invalid}
    end
  end

  defp same_author(%Author{id: author_id}, author_id), do: :ok
  defp same_author(nil, _author_id), do: {:error, :unauthorized}
  defp same_author(_author, _author_id), do: {:error, :author_mismatch}

  defp log_rejection(reason, author, section) do
    Logger.info(
      "Preview context rejected: reason=#{reason} author_id=#{id(author)} section_id=#{id(section)}"
    )
  end

  defp id(%{id: id}), do: id
  defp id(_), do: nil

  defp non_empty(value) when is_binary(value) and value != "", do: value
  defp non_empty(_value), do: nil
end
