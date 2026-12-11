defmodule Oli.Resources.Collaboration.Audited do
  @moduledoc """
  Application boundary for audited moderation of posts in a section, both course discussion
  posts and page notes: deleting a post or a thread, rejecting a post, and approving or
  archiving it.

  Each command locks the post, which must belong to the section it receives (otherwise
  `:not_found`), writes the change, and records its event in one transaction, so a change is
  never committed without its event and a failed change records nothing. Deleting a root
  post with its replies records `thread_deleted`; deleting any other post, or a root post
  alone, records `post_deleted`. Both carry `cascade_count`, the replies deleted with the
  post, and `reply_ids`, their IDs (at most 1,000, with `reply_ids_truncated` when there were
  more), so the event of any deleted post can be found. A status change records
  `post_moderated` with the status before and after. Every event carries `post_kind`:
  `discussion` for a post on the section's root container (the course discussion board) and
  `note` for a post on a page. The post author is the affected user, so a self-deletion names
  the same person as actor and affected user. The message body is never recorded. A post that
  is already deleted, or a status that does not change, records nothing.

  Commands do not authorize the actor: callers keep their existing authorization, and the
  single-post deletion's owner, instructor, or admin check, which lived in the moved function,
  still runs inside the transaction when the caller asks for it. The writes moved into a
  private module under this namespace; the Boundary compiler rejects references to it from
  outside the facade. It does not detect writes through other public functions or the Repo;
  the restricted owner-edit writer (`Oli.Resources.Collaboration.update_post/2`) and the
  caller inventory cover those.
  """

  # This configuration is what makes CI fail when code outside this facade references its
  # private modules.
  # Keep the boundary top-level and never export internal modules. Outgoing checks are off
  # because this boundary calls into Oli, which depends on it; incoming checks stay on.
  use Boundary, top_level?: true, exports: [], check: [out: false]

  alias Oli.Accounts.User
  alias Oli.Auditing.Context
  alias Oli.Delivery.Sections.Section
  alias Oli.Resources.Collaboration.Audited.Moderation
  alias Oli.Resources.Collaboration.Post

  @type command_error ::
          :invalid_request
          | :not_found
          | :unauthorized
          | :nested_transaction
          | Ecto.Changeset.t()
          | Oli.Auditing.Error.t()
          | term()

  @doc """
  Marks the post with `post_id` in `section` deleted and records its event. Returns the number
  of posts deleted (`0` when the post and its replies were already deleted, which records
  nothing).

  Options:

    * `:cascade` - when `true` (the default), also deletes the post's replies and, for a root
      post, its thread; when `false`, deletes only the post.
    * `:authorize` - a user who must be the post's author or an instructor or admin of
      `section`; otherwise the command returns `:unauthorized` and writes nothing.
    * `:moderation` - `:rejected` when an instructor rejects the post, recorded in the
      event's details.
  """
  @spec delete_post(Context.t(), %Section{}, pos_integer(), keyword()) ::
          {:ok, non_neg_integer()} | {:error, command_error()}
  def delete_post(context, section, post_id, opts \\ [])

  def delete_post(%Context{} = context, %Section{} = section, post_id, opts)
      when is_integer(post_id) and is_list(opts) do
    case valid_options?(opts) do
      true -> Moderation.delete(context, section, post_id, opts)
      false -> {:error, :invalid_request}
    end
  end

  def delete_post(_context, _section, _post_id, _opts), do: {:error, :invalid_request}

  @doc """
  Sets the status of the post with `post_id` in `section` to `status` (`:approved` to approve
  or unarchive it, `:archived` to archive it) and records `post_moderated`. A deleted
  post returns `:not_found`; an unchanged status records nothing.
  """
  @spec moderate_post(Context.t(), %Section{}, pos_integer(), :approved | :archived) ::
          {:ok, %Post{}} | {:error, command_error()}
  def moderate_post(%Context{} = context, %Section{} = section, post_id, status)
      when is_integer(post_id) and status in [:approved, :archived],
      do: Moderation.moderate(context, section, post_id, status)

  def moderate_post(_context, _section, _post_id, _status), do: {:error, :invalid_request}

  defp valid_options?(opts) do
    Enum.all?(opts, fn
      {:cascade, value} -> is_boolean(value)
      {:authorize, %User{}} -> true
      {:moderation, :rejected} -> true
      _option -> false
    end)
  end
end
