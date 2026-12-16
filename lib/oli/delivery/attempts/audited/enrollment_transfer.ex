defmodule Oli.Delivery.Attempts.Audited.EnrollmentTransfer do
  @moduledoc false
  # Transfer of a learner's enrollment data to another enrollment for
  # `Oli.Delivery.Attempts.Audited`. Moved here from `Oli.Delivery.Transfer.transfer_enrollment/4`
  # with the writers only it used: `Core.delete_resource_accesses_by_section_and_user/2`,
  # `Core.update_resource_accesses_by_section_and_user/4`, and
  # `Paywall.update_payments_for_enrollment/3`. The target section must be one the source
  # section may transfer to, as the admin view lists them; a section of another project, or
  # the source enrollment itself, is `:not_found`.

  import Ecto.Query, only: [from: 2]

  alias Oli.Accounts.User
  alias Oli.Auditing.Context
  alias Oli.Delivery.Attempts.Audited.Support
  alias Oli.Delivery.Attempts.Core.ResourceAccess
  alias Oli.Delivery.Paywall
  alias Oli.Delivery.Paywall.Payment
  alias Oli.Delivery.Sections
  alias Oli.Delivery.Sections.{Enrollment, Section}
  alias Oli.Delivery.Transfer
  alias Oli.Repo

  def transfer(
        %Context{} = context,
        %Section{} = source_section,
        source_user_id,
        %Section{} = target_section,
        target_user_id
      ) do
    case Transfer.transfer_target?(source_section, target_section) do
      false ->
        {:error, :not_found}

      true ->
        Support.transaction(fn ->
          with {:ok, source, target} <-
                 lock_enrollments(
                   {source_section.id, source_user_id},
                   {target_section.id, target_user_id}
                 ),
               {:ok, _} <- Sections.update_enrollment(target, %{state: source.state}),
               {:ok, payment_moved} <- maybe_move_payments(source, target),
               {deleted, _} = delete_accesses(target),
               {moved, _} = move_accesses(source, target),
               :ok <-
                 record(context, source_section, target_section, source, target, %{
                   "moved_count" => moved,
                   "deleted_count" => deleted,
                   "payment_moved" => payment_moved
                 }) do
            {:ok, target}
          end
        end)
    end
  end

  # The two enrollments, locked in ID order before their payments are read, as code redemption
  # locks an enrollment, and without blocking foreign-key checks on them. As before the move to
  # this facade, both must be enrolled in an active section.
  defp lock_enrollments({source_section_id, source_user_id}, {target_section_id, target_user_id}) do
    from(e in Enrollment,
      join: s in Section,
      on: s.id == e.section_id,
      where:
        (e.section_id == ^source_section_id and e.user_id == ^source_user_id) or
          (e.section_id == ^target_section_id and e.user_id == ^target_user_id),
      where: e.status == :enrolled and s.status == :active,
      order_by: e.id,
      lock: "FOR NO KEY UPDATE OF e0"
    )
    |> Repo.all()
    |> Enum.split_with(&(&1.section_id == source_section_id))
    |> case do
      {[source], [target]} -> {:ok, source, target}
      _ -> {:error, :not_found}
    end
  end

  # The source's payments move when the source has paid and the target has not
  defp maybe_move_payments(source, target) do
    case Paywall.has_paid?(source) and not Paywall.has_paid?(target) do
      true ->
        from(p in Payment, where: p.enrollment_id == ^source.id)
        |> Repo.update_all(set: [enrollment_id: target.id, section_id: target.section_id])

        {:ok, true}

      false ->
        {:ok, false}
    end
  end

  # Deleting an access deletes its attempts with it
  defp delete_accesses(%Enrollment{section_id: section_id, user_id: user_id}) do
    from(access in ResourceAccess,
      where: access.section_id == ^section_id and access.user_id == ^user_id
    )
    |> Repo.delete_all()
  end

  defp move_accesses(source, target) do
    from(access in ResourceAccess,
      where: access.section_id == ^source.section_id and access.user_id == ^source.user_id
    )
    |> Repo.update_all(set: [section_id: target.section_id, user_id: target.user_id])
  end

  defp record(context, source_section, target_section, source, target, details) do
    Support.record(context, %{
      event_type: :enrollment_transferred,
      entity: {:enrollment, target.id, %{}},
      scope: Support.scope(target_section, nil),
      affected: {:user, target.user_id},
      event_key: "enrollment:#{target.id}:enrollment_transferred:#{source.id}",
      refs: [
        %{role: :source, type: :user, id: source.user_id, label: user_name(source.user_id)},
        %{role: :source, type: :section, id: source_section.id, label: source_section.title}
      ],
      details: details
    })
  end

  defp user_name(user_id),
    do: Repo.one(from(u in User, where: u.id == ^user_id, select: u.name))
end
