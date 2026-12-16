defmodule Oli.Delivery.RosterSync.Reconciler do
  @moduledoc "Pure reconciliation of a complete course roster against current enrollment facts."
  alias Lti_1p3.Roles.ContextRoles

  @instructor ContextRoles.get_role(:context_instructor)
  @learner ContextRoles.get_role(:context_learner)
  # Moodle NRPS can return these course roles without their membership URI.
  @short_membership_roles %{"Instructor" => @instructor.uri, "Learner" => @learner.uri}
  @managers Enum.map([:context_instructor, :context_administrator], &ContextRoles.get_role(&1).id)
  @mentor ContextRoles.get_role(:context_mentor).id
  @outcomes ~w(new reactivated unenrolled updated unchanged)

  @doc "Returns a deterministic diff, counts and any approval safeguard for a complete snapshot."
  def plan(entries, %{uses_facilitator: enabled}, requester) do
    changes = entries |> Enum.sort_by(&{&1.subject, &1.user_id}) |> Enum.map(&compare/1)

    counts =
      Enum.reduce(Enum.filter(changes, & &1.after), Map.new(@outcomes, &{&1, 0}), fn change,
                                                                                     counts ->
        Map.update!(counts, change.outcome, &(&1 + 1))
      end)

    counts =
      Map.merge(counts, %{
        "inactive_without_enrollment" => Enum.count(changes, &is_nil(&1.after)),
        "protected_statuses" =>
          changes
          |> Enum.map(& &1.after["status"])
          |> Enum.filter(&(&1 in ~w(pending_confirmation suspended rejected)))
          |> Enum.frequencies(),
        "role_changes" =>
          Enum.count(changes, &((&1.before["roles"] || []) != (&1.after["roles"] || []))),
        "independent_preserved" =>
          Enum.count(
            changes,
            &(&1.after["owner"] == "torus" and &1.after["status"] == "enrolled" and
                &1.reason != "active")
          ),
        "unclassified" => Enum.count(changes, &(&1.after["owner"] == "unclassified")),
        "retrieved" => Enum.count(entries, & &1.member),
        "unmapped" => Enum.count(changes, & &1.unmapped?),
        "active_lms_instructors" =>
          Enum.count(entries, fn entry ->
            entry.member && entry.member.status == "active" &&
              Enum.any?(entry.member.roles, &(membership_role_uri(&1) == @instructor.uri))
          end)
      })

    managers = Enum.reject(changes, &Map.get(&1, :synthetic_user?, false))

    lost =
      Enum.filter(managers, &(manager?(&1.before, enabled) and not manager?(&1.after, enabled)))

    reason =
      cond do
        lost != [] and not Enum.any?(managers, &manager?(&1.after, enabled)) ->
          "last_manager"

        Enum.any?(lost, fn row ->
          requester["user"] == row.user_id or row.user_id in (requester["linked_user_ids"] || []) or
              (row[:author_id] != nil and
                 row[:author_id] in [requester["author"], requester["linked_author_id"]])
        end) ->
          "self_demotion"

        counts["retrieved"] == 0 and counts["unenrolled"] > 0 ->
          "empty_roster"

        true ->
          nil
      end

    %{changes: Enum.reject(changes, &(&1.outcome == "unchanged")), counts: counts, reason: reason}
  end

  defp manager?(%{"status" => "enrolled", "roles" => roles}, enabled) do
    Enum.any?(roles, &(&1 in @managers)) and not (enabled and @mentor in roles)
  end

  defp manager?(_, _), do: false

  defp compare(%{before: before, member: member} = entry) do
    reason =
      case member do
        nil -> "absent"
        %{status: status} -> status
      end

    roles =
      if member,
        do:
          member.roles
          |> Enum.map(&membership_role_uri/1)
          |> ContextRoles.get_roles_by_uris()
          |> Enum.map(& &1.id)
          |> Enum.uniq()
          |> Enum.sort(),
        else: []

    after_state = desired(before, reason, roles)

    Map.merge(entry, %{
      after: after_state,
      reason: reason,
      unmapped?: reason == "active" and roles == [],
      outcome: outcome(before, after_state)
    })
  end

  defp membership_role_uri(role), do: Map.get(@short_membership_roles, role, role)

  defp desired(nil, "active", roles),
    do: %{
      "status" => "enrolled",
      "owner" => "lms",
      "observation" => "active",
      "roles" => roles,
      "override" => false
    }

  defp desired(nil, _, _), do: nil

  defp desired(before, reason, roles) do
    observation =
      cond do
        reason == "active" ->
          "active"

        reason == "absent" and before["owner"] != "lms" and before["observation"] == "unknown" ->
          "unknown"

        true ->
          "inactive"
      end

    state = %{before | "observation" => observation}

    case {state["owner"], state["status"], observation} do
      {"lms", status, "active"} when status in ["enrolled", "unenrolled"] ->
        granted = if state["override"] or roles == [], do: state["roles"], else: roles
        %{state | "status" => "enrolled", "roles" => granted}

      {"lms", "enrolled", "inactive"} ->
        %{state | "status" => "unenrolled"}

      _ ->
        state
    end
  end

  defp outcome(same, same), do: "unchanged"
  defp outcome(nil, _), do: "new"
  defp outcome(%{"status" => "unenrolled"}, %{"status" => "enrolled"}), do: "reactivated"
  defp outcome(%{"status" => "enrolled"}, %{"status" => "unenrolled"}), do: "unenrolled"
  defp outcome(_, _), do: "updated"
end
