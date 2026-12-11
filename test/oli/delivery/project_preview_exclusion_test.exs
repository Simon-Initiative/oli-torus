defmodule Oli.Delivery.ProjectPreviewExclusionTest do
  @moduledoc """
  A project's Full Course Preview section must stay out of ordinary section listings and
  selectors, while an ordinary section of the same project is still listed.
  """
  use Oli.DataCase

  import Oli.Factory

  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Delivery.ProjectPreview
  alias Oli.Delivery.Sections
  alias Oli.Delivery.Sections.{Browse, BrowseOptions}
  alias Oli.Delivery.Transfer
  alias Oli.Experiments
  alias Oli.Experiments.Scope
  alias Oli.Publishing
  alias Oli.Repo.{Paging, Sorting}
  alias Oli.Seeder
  alias OliWeb.Admin.CourseSectionVersions.Queries, as: CourseSectionVersions

  setup do
    %{project: project, author: author, institution: institution} =
      map = Seeder.base_project_with_resource2()

    {:ok, publication} = Publishing.publish_project(project, "initial", author.id)
    {:ok, {:created, preview}} = ProjectPreview.bring_up_to_date(project.id, :ensure)

    {:ok, ordinary} =
      Sections.create_section(%{
        title: "Ordinary",
        registration_open: true,
        open_and_free: true,
        context_id: UUID.uuid4(),
        institution_id: institution.id,
        base_project_id: project.id,
        start_date: DateTime.add(DateTime.utc_now(), -1, :day),
        end_date: DateTime.add(DateTime.utc_now(), 30, :day)
      })

    {:ok, ordinary} = Sections.create_section_resources(ordinary, publication)

    Map.merge(map, %{preview: preview, ordinary: ordinary})
  end

  test "sections containing the project's resources (insights selectors)", %{
    project: project,
    ordinary: ordinary
  } do
    assert ids(Sections.get_sections_containing_resources_of_given_project(project.id)) ==
             [ordinary.id]
  end

  test "transfer-enrollment targets", %{ordinary: ordinary, preview: preview} do
    refute preview.id in (ordinary |> Transfer.get_sections_to_transfer_data() |> ids())
  end

  test "experiment-eligible sections", %{project: project, author: author, ordinary: ordinary} do
    assert {:ok, sections} =
             Experiments.list_eligible_sections(%Scope{
               author_id: author.id,
               project_id: project.id
             })

    assert ids(sections) == [ordinary.id]
  end

  test "admin course section versions", %{project: project, ordinary: ordinary} do
    assert {:ok, %{sections: sections}} = CourseSectionVersions.load(project.slug)
    assert ids(sections) == [ordinary.id]
  end

  test "admin and author section browsing", %{project: project, ordinary: ordinary} do
    paging = %Paging{offset: 0, limit: 20}

    options = %BrowseOptions{
      institution_id: nil,
      blueprint_id: nil,
      project_id: nil,
      text_search: "",
      active_today: false,
      filter_status: nil,
      filter_type: nil
    }

    browsed = Browse.browse_sections(paging, %Sorting{direction: :asc, field: :title}, options)
    refute Enum.any?(browsed, &(&1.type == :preview))

    project_sections =
      Browse.browse_project_sections(project.id, paging, %Sorting{direction: :asc, field: :title})

    assert ids(project_sections) == [ordinary.id]
  end

  test "open and free catalog and 'my courses'", %{preview: preview, ordinary: ordinary} do
    refute preview.id in ids(Sections.list_open_and_free_sections())
    assert ordinary.id in ids(Sections.list_open_and_free_sections())

    user = insert(:user)
    learner = ContextRoles.get_role(:context_learner)
    Sections.enroll(user.id, preview.id, [learner])
    Sections.enroll(user.id, ordinary.id, [learner])

    my_courses = Sections.get_open_and_free_active_sections_by_roles(user.id, [learner])
    assert ids(my_courses) == [ordinary.id]
  end

  defp ids(sections), do: sections |> Enum.map(& &1.id) |> Enum.sort()
end
