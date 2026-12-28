defmodule Oli.Plugs.ForceRequiredSurveyTest do
  use OliWeb.ConnCase, async: true

  import Oli.Factory

  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Delivery.Sections
  alias Oli.Plugs.ForceRequiredSurvey

  setup [:section_with_survey]

  defp call(section, user, completed_surveys) do
    build_conn()
    |> init_test_session(%{"completed_section_surveys" => completed_surveys})
    |> Map.put(:path_params, %{})
    |> assign(:section, section)
    |> assign(:current_user, user)
    |> ForceRequiredSurvey.call([])
  end

  test "lets through the user who completed the survey in this browser", %{section: section} do
    user = insert(:user)

    conn = call(section, user, %{section.slug => user.id})

    refute conn.halted
  end

  test "sends a learner to the survey when another user of the browser completed it", %{
    section: section,
    survey: survey
  } do
    # For example an admin previewing the section in another tab of the same browser.
    other_user = insert(:user)
    learner = insert(:user)
    Sections.enroll(learner.id, section.id, [ContextRoles.get_role(:context_learner)])

    conn = call(section, learner, %{section.slug => other_user.id})

    assert conn.halted
    assert redirected_to(conn) =~ "/sections/#{section.slug}/page/#{survey.slug}"
  end

  test "records the user who completed the survey", %{section: section} do
    instructor = insert(:user)
    Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])

    conn = call(section, instructor, %{})

    refute conn.halted
    assert get_session(conn, "completed_section_surveys") == %{section.slug => instructor.id}
  end
end
