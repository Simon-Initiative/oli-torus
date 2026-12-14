defmodule Oli.Scenarios.Directives.PageCollabConfigHandler do
  @moduledoc """
  Configures Notes collaboration spaces for every page in a scenario section.
  """

  alias Oli.Accounts.Author
  alias Oli.Auditing.Context
  alias Oli.Resources.Collaboration.CollabSpaceConfig
  alias Oli.Scenarios.DirectiveTypes.{ExecutionState, PageCollabConfigDirective}
  alias Oli.Scenarios.Engine

  def handle(
        %PageCollabConfigDirective{} = directive,
        %ExecutionState{} = state
      ) do
    with {:ok, section} <- fetch_section(state, directive.section),
         {:ok, config} <- build_config(directive) do
      notes =
        case directive.enabled do
          false -> :disabled
          _ -> config
        end

      {:ok, _count} =
        Oli.Delivery.Sections.Audited.set_section_notes(
          audit_context(state),
          section,
          notes
        )

      {:ok, state}
    else
      {:error, reason} -> {:error, "Failed to configure page collaboration: #{reason}"}
    end
  end

  # Notes settings record a person; the scenario's author acts when there is one.
  defp audit_context(%{current_author: %Author{} = author}),
    do: Context.for_actor(author, source: :scenario)

  defp audit_context(_state), do: Context.for_system(:playwright_setup, source: :scenario)

  defp fetch_section(state, name) do
    case Engine.get_section(state, name) do
      nil -> {:error, "Section '#{name}' not found"}
      section -> {:ok, section}
    end
  end

  defp build_config(directive) do
    with {:ok, participation_min_replies} <-
           integer_or_default(directive.participation_min_replies, "participation_min_replies"),
         {:ok, participation_min_posts} <-
           integer_or_default(directive.participation_min_posts, "participation_min_posts") do
      {:ok,
       %CollabSpaceConfig{
         status: if(directive.enabled == false, do: :disabled, else: :enabled),
         threaded: directive.threaded != false,
         auto_accept: directive.auto_accept != false,
         show_full_history: directive.show_full_history != false,
         anonymous_posting: directive.anonymous_posting == true,
         participation_min_replies: participation_min_replies,
         participation_min_posts: participation_min_posts
       }}
    end
  end

  defp integer_or_default(nil, _field), do: {:ok, 0}

  defp integer_or_default(value, field) when is_integer(value),
    do: validate_non_negative_integer(value, field)

  defp integer_or_default(value, field) when is_binary(value) do
    case Integer.parse(value) do
      {integer, ""} -> validate_non_negative_integer(integer, field)
      _ -> {:error, "#{field} must be an integer, got: #{inspect(value)}"}
    end
  end

  defp integer_or_default(value, field),
    do: {:error, "#{field} must be an integer, got: #{inspect(value)}"}

  defp validate_non_negative_integer(value, _field) when value >= 0, do: {:ok, value}

  defp validate_non_negative_integer(value, field),
    do: {:error, "#{field} must be greater than or equal to zero, got: #{inspect(value)}"}
end
