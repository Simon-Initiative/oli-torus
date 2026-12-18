defmodule Oli.Delivery.Attempts.ReviewPolicy do
  @moduledoc """
  Shared policy for deciding whether a user can review a finalized page attempt.
  """

  alias Oli.Delivery.Attempts.PageLifecycle
  alias Oli.Delivery.Page.PageContext

  @doc "Checks attempt ownership, staff access, and the page's submission review setting."
  def allowed?(attempt_guid, actor, section, %PageContext{} = page_context) do
    allowed?(PageLifecycle.attempt_access(attempt_guid, actor, section), page_context)
  end

  @doc "Applies page settings to the access decision made before loading the review context."
  def allowed?(:staff, _), do: true
  def allowed?(:owner, page_context), do: review_submission_allowed?(page_context)
  def allowed?(_, _), do: false

  def review_submission_allowed?(%PageContext{effective_settings: effective_settings}),
    do: review_submission_allowed?(effective_settings)

  def review_submission_allowed?(%{review_submission: :allow}), do: true
  def review_submission_allowed?(_), do: false
end
