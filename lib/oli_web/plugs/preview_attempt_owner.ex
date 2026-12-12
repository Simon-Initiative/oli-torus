defmodule OliWeb.Plugs.PreviewAttemptOwner do
  @moduledoc """
  Rejects (403) a request that names an attempt owned by a preview user unless the request
  carries a validated preview context for that same user (see `OliWeb.Plugs.PreviewContext`).
  It never falls back to the session's learner.

  Options name the params that hold attempt guids, as a single guid or a list:

    * `:activity` - activity attempt guids
    * `:resource` - resource attempt guids

      plug OliWeb.Plugs.PreviewAttemptOwner, activity: ["activity_attempt_guid"]
  """

  import Plug.Conn

  alias Oli.Delivery.PreviewContext

  @doc false
  def init(opts), do: opts

  @doc """
  Lets the request through, or halts it with 403 as described in the module doc.
  """
  def call(conn, opts) do
    owner_ids =
      Enum.flat_map([:activity, :resource], fn kind ->
        PreviewContext.preview_attempt_owner_ids(kind, guids(conn.params, opts[kind]))
      end)

    case Enum.all?(owner_ids, &(&1 == context_user_id(conn))) do
      true ->
        conn

      false ->
        conn
        |> send_resp(403, "Forbidden")
        |> halt()
    end
  end

  defp guids(_params, nil), do: []

  defp guids(params, names) do
    names
    |> Enum.flat_map(&List.wrap(params[&1]))
    |> Enum.filter(&is_binary/1)
  end

  defp context_user_id(%{assigns: %{preview_context: %PreviewContext{preview_user: user}}}),
    do: user.id

  defp context_user_id(_conn), do: nil
end
