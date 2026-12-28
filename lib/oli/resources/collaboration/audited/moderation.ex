defmodule Oli.Resources.Collaboration.Audited.Moderation do
  @moduledoc false
  # Deletion and status moderation of posts (course discussion posts and page notes) for
  # `Oli.Resources.Collaboration.Audited`. Moved here:
  #   * `Collaboration.delete_posts/1` (the cascade deletion) and `soft_delete_post/2` (the
  #     single-post deletion with its owner, instructor, or admin check);
  #   * the status branch of `Collaboration.update_post/2`, used by the moderation handlers.
  # `Collaboration.soft_delete_post/1`, which had no caller, was removed.

  import Ecto.Query, only: [from: 2]

  alias Oli.Accounts.User
  alias Oli.Auditing
  alias Oli.Auditing.Changes
  alias Oli.Auditing.Context
  alias Oli.Auditing.EventCatalog.Fields
  alias Oli.Delivery.Sections
  alias Oli.Delivery.Sections.Section
  alias Oli.Publishing.DeliveryResolver
  alias Oli.Repo
  alias Oli.Resources.Collaboration.Post
  alias Oli.Resources.ResourceType

  require Logger

  # The IDs of the replies deleted with a post are recorded so that the deletion of any post can
  # be traced to its event; 1,000 IDs keep the details well under their 16 KiB cap, so a very
  # large thread can still be deleted (its event is then marked `reply_ids_truncated`).
  @max_reply_ids 1_000

  def delete(%Context{} = context, %Section{} = section, post_id, opts) do
    cascade = Keyword.get(opts, :cascade, true)

    transaction(fn ->
      with {:ok, post} <- lock_post(section, post_id),
           :ok <- authorize(post, section, Keyword.get(opts, :authorize)),
           {post_changed, reply_ids} <- lock_targets(post, cascade),
           count <- mark_deleted(post_changed, post, reply_ids),
           :ok <- record_deletion(context, section, post, cascade, count, reply_ids, opts) do
        {:ok, count}
      end
    end)
  end

  def moderate(%Context{} = context, %Section{} = section, post_id, status) do
    transaction(fn ->
      with {:ok, post} <- lock_post(section, post_id),
           :ok <- not_deleted(post),
           {:ok, updated} <- set_status(post, status),
           :ok <- record_moderation(context, section, post, updated) do
        {:ok, updated}
      end
    end)
  end

  # The post with `post_id` in `section`, locked
  defp lock_post(section, post_id) do
    from(p in Post,
      where: p.id == ^post_id and p.section_id == ^section.id,
      lock: "FOR NO KEY UPDATE"
    )
    |> Repo.one()
    |> case do
      nil -> {:error, :not_found}
      post -> {:ok, post}
    end
  end

  defp authorize(_post, _section, nil), do: :ok

  defp authorize(%Post{user_id: user_id}, _section, %User{id: user_id}), do: :ok

  defp authorize(post, section, %User{} = user) do
    user = Repo.preload(user, [:platform_roles])

    case Sections.is_instructor?(user, section.slug) || Sections.is_admin?(user, section.slug) do
      true ->
        :ok

      false ->
        Logger.warning(
          "Unauthorized delete attempt for post #{post.id} by #{user.id} in section #{section.slug}"
        )

        {:error, :unauthorized}
    end
  end

  defp not_deleted(%Post{status: :deleted}), do: {:error, :not_found}
  defp not_deleted(%Post{}), do: :ok

  # Whether the post itself changes, and the IDs of its replies (and, for a root post, the
  # rest of its thread) that are not deleted yet, locked in ID order. Only replies of the post's
  # section are deleted, since the event is scoped to it. A single-post deletion changes no reply.
  defp lock_targets(post, false), do: {post.status != :deleted, []}

  defp lock_targets(post, true) do
    reply_ids =
      from(p in Post,
        where:
          (p.parent_post_id == ^post.id or p.thread_root_id == ^post.id) and p.id != ^post.id and
            p.section_id == ^post.section_id and p.status != :deleted,
        order_by: p.id,
        lock: "FOR NO KEY UPDATE",
        select: p.id
      )
      |> Repo.all()

    {post.status != :deleted, reply_ids}
  end

  # The raw write: marks the post (when it is not deleted yet) and `reply_ids` deleted
  defp mark_deleted(post_changed, post, reply_ids) do
    ids =
      case post_changed do
        true -> [post.id | reply_ids]
        false -> reply_ids
      end

    case ids do
      [] ->
        0

      ids ->
        {count, _} =
          from(p in Post, where: p.id in ^ids)
          |> Repo.update_all(set: [status: :deleted])

        count
    end
  end

  # The raw write of a moderation status
  defp set_status(post, status) do
    post
    |> Ecto.Changeset.change(status: status)
    |> Repo.update()
  end

  defp record_deletion(_context, _section, _post, _cascade, 0, _reply_ids, _opts), do: :ok

  defp record_deletion(context, section, post, cascade, _count, reply_ids, opts) do
    kind =
      case cascade and root?(post) do
        true -> :thread
        false -> :post
      end

    details =
      %{
        "post_kind" => post_kind(section, post),
        "cascade_count" => length(reply_ids),
        "reply_ids" => Enum.take(reply_ids, @max_reply_ids)
      }
      |> maybe_put("reply_ids_truncated", length(reply_ids) > @max_reply_ids || nil)
      |> maybe_put("moderation", Keyword.get(opts, :moderation))

    record(context, %{
      event_type: :"#{kind}_deleted",
      entity: {kind, post.id, %{}},
      scope: scope(section, post),
      affected: affected(post),
      event_key: "#{kind}:#{post.id}:deleted",
      details: details
    })
  end

  defp record_moderation(_context, _section, %Post{status: status}, %Post{status: status}),
    do: :ok

  defp record_moderation(context, section, post, updated) do
    record(context, %{
      event_type: :post_moderated,
      entity: {:post, post.id, %{}},
      scope: scope(section, post),
      affected: affected(post),
      event_key: "post:#{post.id}:moderated",
      details: %{"post_kind" => post_kind(section, post)},
      changes: Changes.diff(%{status: post.status}, %{status: updated.status}, Fields.post())
    })
  end

  defp record(context, proposal) do
    proposal = Map.reject(proposal, fn {_key, value} -> is_nil(value) end)

    with {:ok, changeset} <- Auditing.build(context, proposal),
         {:ok, _event} <- Auditing.insert(changeset) do
      :ok
    end
  end

  defp root?(%Post{parent_post_id: nil, thread_root_id: nil}), do: true
  defp root?(%Post{}), do: false

  defp scope(section, post) do
    %{
      section_id: section.id,
      project_id: section.base_project_id,
      institution_id: section.institution_id,
      resource_id: post.resource_id
    }
    |> Map.reject(fn {_column, value} -> not is_integer(value) end)
  end

  defp affected(%Post{user_id: user_id}) when is_integer(user_id), do: {:user, user_id}
  defp affected(%Post{}), do: nil

  # A post on a page of the section is a note, whether it is anchored to the page content or
  # not; any other post (the course discussion board on the root container, or a directed
  # discussion activity) is a discussion.
  defp post_kind(%Section{slug: slug}, %Post{resource_id: resource_id}) do
    page_type_id = ResourceType.id_for_page()

    case DeliveryResolver.from_resource_id(slug, resource_id) do
      %{resource_type_id: ^page_type_id} -> "note"
      _other -> "discussion"
    end
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, true), do: Map.put(map, key, true)
  defp maybe_put(map, key, value), do: Map.put(map, key, to_string(value))

  # Runs `fun` (returning `{:ok, result}` or `{:error, reason}`) in a transaction that rolls
  # back on error; a caller's transaction is `:nested_transaction`.
  defp transaction(fun) do
    case Repo.in_transaction?() do
      true ->
        {:error, :nested_transaction}

      false ->
        Repo.transaction(fn ->
          case fun.() do
            {:ok, result} -> result
            {:error, reason} -> Repo.rollback(reason)
          end
        end)
    end
  end
end
