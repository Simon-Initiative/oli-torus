defmodule Oli.Delivery.Attempts.PageLifecycle.FinalizationContext do
  @moduledoc """
  A context for finalizing a page.

  section_slug - Slug identifier for the course section
  resource_attempt - The resource attempt to finalize
  """

  import Ecto.Query

  alias Oli.Delivery.Attempts.Core.ResourceAttempt
  alias Oli.Delivery.Settings
  alias Oli.Repo

  @enforce_keys [
    :section_slug,
    :resource_attempt,
    :datashop_session_id,
    :effective_settings
  ]

  defstruct [
    :section_slug,
    :resource_attempt,
    :datashop_session_id,
    :effective_settings
  ]

  @type t() :: %__MODULE__{
          section_slug: String.t(),
          resource_attempt: any(),
          datashop_session_id: String.t(),
          effective_settings: Oli.Delivery.Settings.Combined.t()
        }

  @doc """
  Locks the attempt for finalization in the caller's transaction.

  An instructor may be saving an extension just as the timer reaches zero.
  If the save holds the attempt lock, this query waits for it. Reading settings
  in a separate statement after the wait lets us see the committed extension
  before deciding whether to submit.
  """
  def lock(section_slug, guid, session_id) do
    query =
      from a in ResourceAttempt,
        join: access in assoc(a, :resource_access),
        join: section in assoc(access, :section),
        where: a.attempt_guid == ^guid and section.slug == ^section_slug,
        lock: fragment("FOR NO KEY UPDATE OF ?", a),
        preload: [resource_access: access]

    case Repo.one(query) do
      nil ->
        Repo.rollback({:not_found})

      attempt ->
        attempt = Repo.preload(attempt, [:revision, :activity_attempts])

        %__MODULE__{
          resource_attempt: attempt,
          section_slug: section_slug,
          datashop_session_id: session_id,
          effective_settings: Settings.get_combined_settings(attempt)
        }
    end
  end
end
