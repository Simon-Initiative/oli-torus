defmodule OliWeb.LiveSessionPlugs.SetPreviewContext do
  @moduledoc """
  LiveView counterpart of `OliWeb.Plugs.PreviewContext`. Must run right before
  `{OliWeb.UserAuth, :ensure_authenticated}`, so an author with a preview context and no
  real login is authenticated as the preview user.

  The token comes from the URL params or, on a connected mount, from the connect params. The
  same rules as the plug apply (including preview entry links, see
  `OliWeb.PreviewContext.entry_path/1`); use `{SetPreviewContext, :instructor_view}` on
  Instructor View live sessions, and `{SetPreviewContext, :token_only}` on sessions whose routes never start a
  preview (they only honor a token the tab already carries). An invalid token re-enters the
  preview with a fresh context when the author may still preview the section (never in
  `:token_only`), and halts otherwise. It never falls back.

  While a context is applied, a `handle_params` hook keeps the token in the URL of views that
  implement `handle_params/3`, so reloading the page keeps the context.
  """

  import Phoenix.Component, only: [assign_new: 3]
  import Phoenix.LiveView, only: [attach_hook: 4, connected?: 1, push_patch: 2, redirect: 2]

  use OliWeb, :verified_routes

  alias Oli.Accounts.User
  alias Oli.Delivery.Sections
  alias OliWeb.{PreviewContext, UserAuth}

  @doc """
  Resolves and applies the preview context on mount, as described in the module doc.
  `mode` is `:default`, `:instructor_view` or `:token_only`.
  """
  def on_mount(_mode, :not_mounted_at_router, _session, socket), do: {:cont, socket}

  def on_mount(mode, params, session, socket) do
    {:cont, socket} = UserAuth.on_mount(:mount_current_user, params, session, socket)
    socket = assign_real_user(socket)
    # On the dead render the plug may have applied a context whose token is not in the URL yet.
    token = PreviewContext.token_from_socket(socket, params) || socket.assigns.preview_token

    case already_applied?(socket, token) do
      true -> {:cont, keep_token_in_url(socket)}
      false -> resolve(socket, token, params, mode)
    end
  end

  defp resolve(socket, token, params, mode) do
    author = socket.assigns[:current_author]

    case PreviewContext.resolve(
           token,
           author,
           socket.assigns.real_user,
           section(token, author, params, mode),
           instructor_view: mode == :instructor_view or PreviewContext.entry_requested?(params),
           remint: mode != :token_only
         ) do
      :none ->
        {:cont, socket}

      {:ok, context, token, _} ->
        {:cont,
         socket
         |> PreviewContext.apply_to_socket(context, token)
         |> keep_token_in_url()}

      {:error, _reason} ->
        {:halt, redirect(socket, to: ~p"/unauthorized")}
    end
  end

  # On the dead render the plug has already moved the real login to `real_user` and set the
  # preview user as `current_user`; on a connected mount `current_user` is the real login.
  defp assign_real_user(socket) do
    socket
    |> assign_new(:real_user, fn
      %{current_user: %User{is_preview: true}} -> nil
      assigns -> assigns[:current_user]
    end)
    |> assign_new(:preview_context, fn -> nil end)
    |> assign_new(:preview_token, fn -> nil end)
  end

  defp already_applied?(socket, token),
    do: not is_nil(token) and socket.assigns.preview_token == token

  # The section is only loaded when a context may be involved: a token, or an author who could
  # start a preview (any author in a project preview section, admins elsewhere).
  defp section(token, author, %{"section_slug" => slug}, mode) do
    case not is_nil(token) or (mode != :token_only and not is_nil(author)) do
      true -> Sections.get_section_by_slug(slug)
      false -> nil
    end
  end

  defp section(_token, _author, _params, _mode), do: nil

  # `push_patch` needs the view to implement `handle_params/3`; views without it keep the
  # context through the connect params and the plug rules instead.
  defp keep_token_in_url(socket) do
    case function_exported?(socket.view, :handle_params, 3) do
      true -> attach_url_hook(socket)
      false -> socket
    end
  end

  defp attach_url_hook(socket) do
    attach_hook(socket, :preview_context_url, :handle_params, fn params, uri, socket ->
      token = socket.assigns.preview_token

      case connected?(socket) and params[PreviewContext.param()] != token do
        true ->
          {:halt, push_patch(socket, to: PreviewContext.with_token(uri, token), replace: true)}

        false ->
          {:cont, socket}
      end
    end)
  end
end
