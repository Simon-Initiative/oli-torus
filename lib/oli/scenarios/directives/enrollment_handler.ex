defmodule Oli.Scenarios.Directives.EnrollmentHandler do
  @moduledoc """
  Handles enrollment directives for adding users to sections.
  """

  alias Oli.Scenarios.DirectiveTypes.EnrollDirective
  alias Oli.Scenarios.Directives.AttemptSupport
  alias Oli.Scenarios.Engine
  alias Oli.Delivery.Sections
  alias Oli.Accounts
  alias Oli.Accounts.{User, Author}
  alias Oli.Auditing.Context
  alias Oli.Repo

  def handle(
        %EnrollDirective{
          user: user_name,
          section: section_name,
          role: role,
          email: email_override
        },
        state
      ) do
    try do
      # Get user from state
      email = email_override || "#{user_name}@example.com"

      user =
        Engine.get_user(state, user_name) ||
          Repo.get_by(User, email: email) ||
          case Accounts.get_author_by_email(email) do
            %Author{id: author_id} ->
              Repo.get_by(User, author_id: author_id)

            _ ->
              nil
          end ||
          raise "User '#{user_name}' not found"

      # Get section from state
      section =
        Engine.get_section(state, section_name) ||
          raise "Section '#{section_name}' not found"

      # Enroll user in section with appropriate role
      role =
        case role do
          :instructor -> :instructor
          :student -> :student
          _ -> raise "Unknown enrollment role: #{role}"
        end

      # The represented author enrolls the user, as an instructor or admin would
      case Sections.Audited.enroll_users(audit_context(state), section, [user.id], role) do
        {:ok, []} ->
          raise "Enrollment returned an empty list for section '#{section_name}' and user '#{user_name}'"

        {:ok, _non_empty} ->
          AttemptSupport.align_enrollment_time(user.id, section.id, state.scenario_time)
          {:ok, state}

        {:error, reason} ->
          raise "Enrollment failed: #{inspect(reason)}"
      end
    rescue
      e ->
        {:error, "Failed to enroll '#{user_name}' in '#{section_name}': #{Exception.message(e)}"}
    end
  end

  defp audit_context(%{current_author: %Author{} = author}),
    do: Context.for_actor(author, source: :scenario)

  defp audit_context(_state), do: Context.for_system(:playwright_setup, source: :scenario)
end
