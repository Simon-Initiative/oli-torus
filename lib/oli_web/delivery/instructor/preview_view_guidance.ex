defmodule OliWeb.Delivery.Instructor.PreviewViewGuidance do
  @moduledoc """
  First-use guidance for the Instructor View / Student Preview selector.

  The guidance shows in Instructor View until the current user dismisses it. The dismissal is a
  preference of that user (the preview user when an admin previews a section), so it applies
  across courses, sessions and devices.
  """

  use OliWeb, :verified_routes

  alias Oli.Accounts
  alias Oli.Accounts.User
  alias Oli.Auditing.Context

  @preference :preview_view_guidance_dismissed

  @doc """
  Returns the path that dismisses the guidance, or `nil` when it must not be shown, for the given
  preview view (`:instructor`, `:student` or `nil`) and socket or conn assigns. Template previews
  never show it.

  The preference is read by user id because the loaded user may predate the dismissal.
  """
  @spec dismiss_path(atom(), map()) :: String.t() | nil
  def dismiss_path(_preview_view, %{template_preview_mode: true}), do: nil

  def dismiss_path(:instructor, %{current_user: %User{id: user_id}, section: %{slug: slug}}) do
    case Accounts.get_user_preference(user_id, @preference, false) do
      true -> nil
      false -> ~p"/sections/#{slug}/instructor/view_guidance/dismiss"
    end
  end

  def dismiss_path(_preview_view, _assigns), do: nil

  @doc """
  Persists the dismissal of the guidance for the user.
  """
  @spec dismiss(%User{}) :: {:ok, %User{}} | {:error, term()}
  def dismiss(%User{} = user) do
    user
    |> Context.for_actor(source: :ui)
    |> Accounts.Audited.update_preferences(user, %{@preference => true})
  end
end
