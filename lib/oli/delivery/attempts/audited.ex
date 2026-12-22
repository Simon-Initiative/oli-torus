defmodule Oli.Delivery.Attempts.Audited do
  @moduledoc """
  Application boundary for audited instructor and admin interventions in a learner's records:
  deleting an assessment attempt, overriding a page score, manually scoring an activity,
  resolving a stale manual scoring item, submitting a learner's open attempt on their behalf,
  merging a learner's progress from another of their accounts, and transferring a learner's
  enrollment data to another enrollment.

  Each command locks the records it changes, which must belong to the section, learner, and
  resource it receives (otherwise `:not_found`), writes the change, and records its events in
  one transaction, so a change is never committed without its events and a failed change,
  including a failed roll-up, records nothing. The learner is the affected user of every
  event. A score override records `learner_score_overridden` with the score and `out_of`
  before and after; manual scoring records one `manual_scoring_applied` per scored part
  attempt; a stale attempt resolution records `stale_attempt_resolved` and a submission on the
  learner's behalf records `attempt_submitted_for_learner`, both with the resource score and
  the attempt state before and after; an attempt deletion records `resource_attempt_deleted`; a
  progress merge records one `learner_progress_merged` with what happened to each page; an
  enrollment transfer records one `enrollment_transferred` with the progress moved and deleted.
  A score override that changes nothing and a merge that moves nothing record nothing.
  Learner responses and payment data are never recorded.

  Commands do not authorize the actor: callers keep their existing authorization, and the
  system admin check of the attempt deletion, which lived in the moved function, still runs
  inside the command against the context's actor. The writes moved into private modules
  under this namespace; the Boundary compiler rejects references to those modules from
  outside the facade. It does not detect writes through other public functions or the Repo;
  the caller inventory covers those.
  """

  # This configuration is what makes CI fail when code outside this facade references its
  # private modules.
  # Keep the boundary top-level and never export internal modules. Outgoing checks are off
  # because this boundary calls into Oli, which depends on it; incoming checks stay on.
  use Boundary, top_level?: true, exports: [], check: [out: false]

  alias Oli.Auditing.Context

  alias Oli.Delivery.Attempts.Audited.{
    AttemptDeletion,
    EnrollmentTransfer,
    ProgressMerge,
    Scoring
  }

  alias Oli.Delivery.Attempts.Core.ResourceAccess
  alias Oli.Delivery.Sections.{Enrollment, Section}

  @type command_error ::
          :invalid_request
          | :not_found
          | :not_latest
          | :not_pending
          | :unauthorized
          | :nested_transaction
          | Ecto.Changeset.t()
          | Oli.Auditing.Error.t()
          | term()

  @typedoc "A learner's attempt at a resource: the learner, the resource, and the attempt GUID."
  @type attempt_target :: %{
          user_id: pos_integer(),
          resource_id: pos_integer(),
          attempt_guid: String.t()
        }

  @doc """
  Deletes the latest assessment attempt `target` of a learner in `section`, with its activity
  and part attempts, recomputes the resource score with `scoring_strategy_id` (or the page's
  strategy when `nil`), and records `resource_attempt_deleted`. The context's actor must be a
  system admin (otherwise `:unauthorized`); an attempt that is not the learner's latest
  returns `:not_latest`.
  """
  @spec delete_attempt(Context.t(), %Section{}, attempt_target(), pos_integer() | nil) ::
          {:ok, %ResourceAccess{}} | {:error, command_error()}
  def delete_attempt(context, section, target, scoring_strategy_id \\ nil)

  def delete_attempt(%Context{} = context, %Section{} = section, target, scoring_strategy_id)
      when (is_integer(scoring_strategy_id) or is_nil(scoring_strategy_id)) and
             is_map(target) do
    case valid_target?(target) do
      true -> AttemptDeletion.delete(context, section, target, scoring_strategy_id)
      false -> {:error, :invalid_request}
    end
  end

  def delete_attempt(_context, _section, _target, _scoring_strategy_id),
    do: {:error, :invalid_request}

  @doc """
  Sets the score and `out_of` of the resource access of `user_id` for `resource_id` in
  `section` from `attrs` (other keys are ignored) and records `learner_score_overridden`. After
  the commit, enqueues the learner's certificate qualification check when the section needs
  one.
  """
  @spec override_score(Context.t(), %Section{}, pos_integer(), pos_integer(), map()) ::
          {:ok, %ResourceAccess{}} | {:error, command_error()}
  def override_score(%Context{} = context, %Section{} = section, user_id, resource_id, attrs)
      when is_integer(user_id) and is_integer(resource_id) and is_map(attrs),
      do: Scoring.override_score(context, section, user_id, resource_id, attrs)

  def override_score(_context, _section, _user_id, _resource_id, _attrs),
    do: {:error, :invalid_request}

  @doc """
  Applies the instructor's scores and feedback in `score_feedbacks` (by part attempt GUID) to
  the submitted activity `attempt` of `section`, rolls the scores up, finalizes the page
  attempt when this was its last activity awaiting scoring (inserting the grade passback job
  when the section sends grades), and records one `manual_scoring_applied` per scored part
  attempt. An attempt that no longer awaits scoring returns `:not_pending`. Returns the
  scored part attempt GUIDs.

  `attempt` is a row of `Oli.Delivery.Attempts.ManualGrading.fetch_submitted_attempt/2`.
  """
  @spec apply_manual_scoring(Context.t(), %Section{}, map(), map()) ::
          {:ok, [String.t()]} | {:error, command_error()}
  def apply_manual_scoring(%Context{} = context, %Section{} = section, attempt, score_feedbacks)
      when is_map(attempt) and is_map(score_feedbacks),
      do: Scoring.apply_manual_scoring(context, section, attempt, score_feedbacks)

  def apply_manual_scoring(_context, _section, _attempt, _score_feedbacks),
    do: {:error, :invalid_request}

  @doc """
  Repairs the stale manual scoring item `attempt` of `section`, whose part attempts were
  already evaluated, by rolling it up and finalizing its page attempt, and records
  `stale_attempt_resolved`. Returns the learner's resource access.

  `attempt` is a row of `Oli.Delivery.Attempts.ManualGrading.fetch_submitted_attempt/2`.
  """
  @spec resolve_stale_attempt(Context.t(), %Section{}, map()) ::
          {:ok, %ResourceAccess{}} | {:error, command_error()}
  def resolve_stale_attempt(%Context{} = context, %Section{} = section, attempt)
      when is_map(attempt),
      do: Scoring.resolve_stale_attempt(context, section, attempt)

  def resolve_stale_attempt(_context, _section, _attempt), do: {:error, :invalid_request}

  @doc """
  Submits the open page attempt `target` of a learner in `section` on the learner's behalf,
  as an instructor does from the learner's progress page, and records
  `attempt_submitted_for_learner`. Returns the finalization summary.
  """
  @spec submit_attempt_for_learner(Context.t(), %Section{}, attempt_target(), String.t()) ::
          {:ok, term()} | {:error, command_error()}
  def submit_attempt_for_learner(
        %Context{} = context,
        %Section{} = section,
        target,
        datashop_session_id
      )
      when is_map(target) and is_binary(datashop_session_id) do
    case valid_target?(target) do
      true -> Scoring.submit_attempt_for_learner(context, section, target, datashop_session_id)
      false -> {:error, :invalid_request}
    end
  end

  def submit_attempt_for_learner(_context, _section, _target, _datashop_session_id),
    do: {:error, :invalid_request}

  @doc """
  Merges into the enrollment `target_enrollment_id`, a learner's true account, the progress
  the learner made in the same section with the account of `source_enrollment_id`, as
  `Oli.Delivery.Attempts.ProgressMergePlan` plans it under locks, and records
  `learner_progress_merged`. Returns the number of pages changed; a merge that changes no page
  records nothing. Enrollments that do not exist or belong to different sections are
  `:not_found`.
  """
  @spec merge_progress(Context.t(), pos_integer(), pos_integer()) ::
          {:ok, non_neg_integer()} | {:error, command_error()}
  def merge_progress(%Context{} = context, target_enrollment_id, source_enrollment_id)
      when is_integer(target_enrollment_id) and is_integer(source_enrollment_id) and
             target_enrollment_id != source_enrollment_id,
      do: ProgressMerge.merge(context, target_enrollment_id, source_enrollment_id)

  def merge_progress(_context, _target_enrollment_id, _source_enrollment_id),
    do: {:error, :invalid_request}

  @doc """
  Transfers the enrollment data of `source_user_id` in `source_section` to the enrollment of
  `target_user_id` in `target_section`: copies the enrollment state, moves the payments when
  the source has paid and the target has not, deletes the target's progress, moves the
  source's progress, and records `enrollment_transferred`. `target_section` must be one
  `Oli.Delivery.Transfer.get_sections_to_transfer_data/1` lists for `source_section`, and both
  learners must be enrolled; otherwise `:not_found`. Returns the target enrollment.
  """
  @spec transfer_enrollment(Context.t(), %Section{}, pos_integer(), %Section{}, pos_integer()) ::
          {:ok, %Enrollment{}} | {:error, command_error()}
  def transfer_enrollment(
        %Context{} = context,
        %Section{} = source_section,
        source_user_id,
        %Section{} = target_section,
        target_user_id
      )
      when is_integer(source_user_id) and is_integer(target_user_id),
      do:
        EnrollmentTransfer.transfer(
          context,
          source_section,
          source_user_id,
          target_section,
          target_user_id
        )

  def transfer_enrollment(_context, _source, _source_user_id, _target, _target_user_id),
    do: {:error, :invalid_request}

  defp valid_target?(%{user_id: user_id, resource_id: resource_id, attempt_guid: guid}),
    do: is_integer(user_id) and is_integer(resource_id) and is_binary(guid)

  defp valid_target?(_target), do: false
end
