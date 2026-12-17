defmodule Oli.Scenarios.Directives.DiscussionModerationHandler do
  @moduledoc """
  Applies instructor moderation to named discussion posts.
  """

  alias Oli.Auditing.Context
  alias Oli.Repo
  alias Oli.Delivery.AuthorizationPolicy
  alias Oli.Resources.Collaboration
  alias Oli.Scenarios.DirectiveTypes.{DiscussionModerationDirective, ExecutionState}
  alias Oli.Scenarios.Engine

  def handle(
        %DiscussionModerationDirective{
          post: post_name,
          instructor: instructor_name,
          action: action
        },
        %ExecutionState{} = state
      ) do
    with {:ok, instructor} <- fetch_user(state, instructor_name),
         {:ok, post} <- fetch_post(state, post_name),
         :ok <- authorize_moderation(instructor, post),
         {:ok, updated_post} <- moderate(instructor, post, action) do
      {:ok, Engine.put_discussion_post(state, post_name, updated_post)}
    else
      {:error, reason} ->
        {:error, "Failed to moderate discussion post: #{inspect(reason)}"}
    end
  end

  defp fetch_user(state, name) do
    case Engine.get_user(state, name) do
      nil -> {:error, "User '#{name}' not found"}
      user -> {:ok, user}
    end
  end

  defp authorize_moderation(instructor, post) do
    post = Repo.preload(post, :section)

    if post.section && AuthorizationPolicy.access(instructor, :moderate_discussions, post.section) do
      :ok
    else
      {:error, "User '#{instructor.email}' is not authorized to moderate this discussion post"}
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

  defp moderate(instructor, post, :approve) do
    Collaboration.Audited.moderate_post(
      audit_context(instructor),
      Repo.preload(post, :section).section,
      post.id,
      :approved
    )
  end

  defp moderate(instructor, post, :reject) do
    case Collaboration.Audited.delete_post(
           audit_context(instructor),
           Repo.preload(post, :section).section,
           post.id,
           moderation: :rejected
         ) do
      {:ok, count} when count > 0 ->
        {:ok, Collaboration.get_post_by(%{id: post.id}) |> Repo.preload(:user)}

      other ->
        {:error, other}
    end
  end

  defp audit_context(instructor), do: Context.for_actor(instructor, source: :scenario)
end
