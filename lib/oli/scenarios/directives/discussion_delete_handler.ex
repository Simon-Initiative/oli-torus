defmodule Oli.Scenarios.Directives.DiscussionDeleteHandler do
  @moduledoc """
  Deletes named discussion posts through the collaboration authorization path.
  """

  alias Oli.Delivery.AuthorizationPolicy
  alias Oli.Auditing.Context
  alias Oli.Repo
  alias Oli.Resources.Collaboration
  alias Oli.Scenarios.DirectiveTypes.{DiscussionDeleteDirective, ExecutionState}
  alias Oli.Scenarios.Engine

  def handle(
        %DiscussionDeleteDirective{post: post_name, actor: actor_name},
        %ExecutionState{} = state
      ) do
    with {:ok, actor} <- fetch_user(state, actor_name),
         {:ok, post} <- fetch_post(state, post_name),
         :ok <- authorize_delete(actor, post),
         {:ok, count} when count > 0 <-
           Collaboration.Audited.delete_post(
             Context.for_actor(actor, source: :scenario),
             Repo.preload(post, :section).section,
             post.id,
             cascade: false,
             authorize: actor
           ),
         updated_post <- Collaboration.get_post_by(%{id: post.id}) |> Repo.preload(:user) do
      {:ok, Engine.put_discussion_post(state, post_name, updated_post)}
    else
      {:error, reason} ->
        {:error, "Failed to delete discussion post: #{inspect(reason)}"}

      other ->
        {:error, "Failed to delete discussion post: #{inspect(other)}"}
    end
  end

  defp fetch_user(state, name) do
    case Engine.get_user(state, name) do
      nil -> {:error, "User '#{name}' not found"}
      user -> {:ok, user}
    end
  end

  defp authorize_delete(actor, post) do
    post = Repo.preload(post, :section)

    cond do
      post.user_id == actor.id ->
        :ok

      post.section && AuthorizationPolicy.access(actor, :moderate_discussions, post.section) ->
        :ok

      true ->
        {:error, "User '#{actor.email}' is not authorized to delete this discussion post"}
    end
  end

  defp fetch_post(state, name) do
    case Engine.get_discussion_post(state, name) do
      nil ->
        {:error, "Discussion post '#{name}' not found"}

      post ->
        {:ok, Collaboration.get_post_by(%{id: post.id}) || post}
    end
  end
end
