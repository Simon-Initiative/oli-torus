defmodule Oli.Delivery.Transfer do
  @moduledoc """
  The Transfer context.
  """

  import Ecto.Query, warn: false

  alias Oli.Delivery.AuthorizationPolicy
  alias Oli.Delivery.Sections
  alias Oli.Delivery.Sections.{Section, SectionsProjectsPublications}
  alias Oli.Repo

  @doc """
  Get the course sections to which a student's data can be transferred.
  """

  def get_sections_to_transfer_data(source_section) do
    sections = compatible_sections(source_section)
    instructors = Sections.instructors_by_section(Enum.map(sections, & &1.id))

    Enum.map(sections, fn section ->
      Map.put(section, :instructors, Map.get(instructors, section.id, []))
    end)
  end

  defp compatible_sections(source_section) do
    data =
      Repo.all(
        from(
          section in Section,
          join: spp in SectionsProjectsPublications,
          on: spp.section_id == section.id,
          ## condition 1: sections must have the same base_project_id (taken from the sections table)
          where:
            section.base_project_id == ^source_section.base_project_id and
              section.status == :active,
          select: {spp, spp.section_id, section},
          order_by: [asc: section.title]
        )
      )

    {spps, section_mapper} =
      data
      |> Enum.reduce({[], %{}}, fn {spp, section_id, section}, {spps, section_mapper} = _acc ->
        {[spp | spps], Map.put(section_mapper, section_id, section)}
      end)

    {sources_spp, targets_spp} =
      Enum.split_with(spps, fn spp -> spp.section_id == source_section.id end)

    source = Enum.into(sources_spp, %{}, fn spp -> {spp.project_id, spp.publication_id} end)

    targets_spp
    |> Enum.group_by(& &1.section_id)
    |> Enum.into(%{}, fn {section_id, sppublications} ->
      {section_id,
       Enum.into(sppublications, %{}, fn spp -> {spp.project_id, spp.publication_id} end)}
    end)
    |> Enum.filter(fn {_section_id, section_candidate_data} ->
      with true <-
             project_match?(source, section_candidate_data),
           true <-
             valid_publication_ids?(source, section_candidate_data) do
        true
      end
    end)
    |> Enum.map(fn {target_section_id, _target_section_data} ->
      section_mapper[target_section_id]
    end)
    |> Enum.sort_by(fn section -> section.id end)
  end

  defp project_match?(source, target) do
    ## condition 2: The source and target sections must have the same list of project_ids from the sections_projects_publications table

    Map.keys(source) |> Enum.sort() == Map.keys(target) |> Enum.sort()
  end

  defp valid_publication_ids?(source, target) do
    ## condition 3: For each project_id in the source SPP table, the publications must be contained in the target (but the target cannot have any before that)

    Enum.reduce_while(source, 0, fn {project_id, publication_id}, acc ->
      case publication_id <= target[project_id] do
        true -> {:cont, acc}
        false -> {:halt, 1}
      end
    end) == 0
  end

  @doc """
  Whether a student's data in `source_section` may be transferred to `target_section`: a
  different section that `get_sections_to_transfer_data/1` would list for `source_section`.
  """
  @spec transfer_target?(%Section{}, %Section{}) :: boolean()
  def transfer_target?(%Section{id: id}, %Section{id: id}), do: false

  def transfer_target?(%Section{} = source_section, %Section{} = target_section) do
    with true <- source_section.base_project_id == target_section.base_project_id,
         source = publications(source_section.id),
         target = publications(target_section.id),
         true <- target != %{},
         true <- project_match?(source, target) do
      valid_publication_ids?(source, target)
    end
  end

  @doc "Checks current transfer privileges and both active learners before the audited transfer."
  def transfer_enrollment(actor, source, student_id, target, recipient_id) do
    with :ok <- AuthorizationPolicy.authorize_current(actor, :transfer_enrollment, source),
         %{} <- Sections.learner_enrollment(source.id, student_id, :enrolled),
         %{} <- Sections.learner_enrollment(target.id, recipient_id, :enrolled) do
      Oli.Delivery.Attempts.Audited.transfer_enrollment(
        Oli.Auditing.Context.for_actor(actor, source: :ui),
        source,
        student_id,
        target,
        recipient_id
      )
      |> case do
        {:error, :not_found} -> {:error, :forbidden}
        result -> result
      end
    else
      _ -> {:error, :forbidden}
    end
  end

  defp publications(section_id) do
    from(spp in SectionsProjectsPublications,
      where: spp.section_id == ^section_id,
      select: {spp.project_id, spp.publication_id}
    )
    |> Repo.all()
    |> Map.new()
  end
end
