defmodule OliWeb.OpenAndFreeControllerTest do
  use OliWeb.ConnCase

  import Oli.Factory, only: [insert: 1, insert: 2]

  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Authoring.Course.Project
  alias Oli.Delivery.Sections
  alias Oli.Repo

  @create_attrs %{
    end_date: ~U[2010-04-17 00:00:00.000000Z],
    open_and_free: true,
    registration_open: true,
    start_date: ~U[2010-04-17 00:00:00.000000Z],
    title: "some title",
    context_id: "some context_id"
  }

  @invalid_attrs %{
    end_date: nil,
    open_and_free: nil,
    registration_open: nil,
    start_date: nil,
    title: nil,
    context_id: nil
  }

  describe "create independent section" do
    setup [:create_project_with_products, :instructor_conn]

    test "show create form for product", %{
      conn: conn,
      product_1: product_1
    } do
      conn =
        get(conn, ~p"/sections/independent/new?source_id=product%3A#{product_1.id}")

      assert html_response(conn, 200) =~ "Create Section"

      assert html_response(conn, 200) =~
               "<input id=\"section_source_id\" name=\"section[source_id]\" type=\"hidden\" value=\"product:#{product_1.id}\">"

      assert html_response(conn, 200) =~ "<input type=\"text\" value=\"Product 1\""
    end

    test "create section from product redirects to instructor dashboard manage page", %{
      conn: conn,
      product_1: product_1
    } do
      conn =
        post(conn, ~p"/sections/independent",
          section:
            Enum.into(@create_attrs, %{
              product_slug: product_1.slug,
              source_id: "product:#{product_1.id}"
            })
        )

      %{section_slug: section_slug} = redirected_params(conn)

      assert redirected_to(conn) == ~p"/sections/#{section_slug}/manage?section_created=true"
      refute Phoenix.Flash.get(conn.assigns.flash, :section_created_setup)
      refute Phoenix.Flash.get(conn.assigns.flash, :info)

      assert %{open_and_free: true, lti_1p3_deployment_id: nil} =
               Sections.get_section_by_slug(section_slug)

      conn = get(recycle(conn), redirected_to(conn))
      html = html_response(conn, 200)

      assert html =~ "Section created successfully!"
      assert html =~ "Course setup recommended"
      assert html =~ "Your course section has been created and is ready for configuration."
    end

    test "create section from a Project copies its learning model", %{
      conn: conn,
      project: project
    } do
      project =
        project
        |> Project.trusted_learning_model_changeset(%{learning_model_version: :lkt_aoa})
        |> Repo.update!()

      conn =
        post(conn, ~p"/sections/independent",
          section:
            Enum.into(@create_attrs, %{
              project_slug: project.slug,
              source_id: "project:#{project.id}"
            })
        )

      %{section_slug: section_slug} = redirected_params(conn)

      assert %{
               open_and_free: true,
               lti_1p3_deployment_id: nil,
               learning_model_version: :lkt_aoa
             } = Sections.get_section_by_slug(section_slug)
    end

    test "renders errors when data is invalid", %{
      conn: conn,
      product_1: product_1
    } do
      conn =
        post(conn, ~p"/sections/independent",
          section:
            Enum.into(@invalid_attrs, %{
              product_slug: product_1.slug,
              source_id: "product:#{product_1.id}"
            })
        )

      assert html_response(conn, 200) =~ "Create Section"
    end
  end

  describe "manage an independent section" do
    setup [:instructor_conn]

    test "a section instructor can edit the fields on the form", %{
      conn: conn,
      instructor: instructor
    } do
      section = insert(:section, type: :enrollable, open_and_free: true, lti_1p3_deployment: nil)

      {:ok, _} =
        Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])

      assert html_response(get(conn, ~p"/sections/independent/#{section.id}/edit"), 200) =~
               "Edit Section"

      saved_conn =
        patch(conn, ~p"/sections/independent/#{section.id}",
          section: %{
            title: "Updated title",
            registration_open: false,
            start_date: "",
            end_date: "",
            lti_1p3_deployment_id: insert(:lti_deployment).id
          }
        )

      assert redirected_to(saved_conn) == ~p"/sections/independent/#{section.id}"

      assert %{
               title: "Updated title",
               registration_open: false,
               lti_1p3_deployment_id: nil
             } = Repo.reload!(section)
    end

    test "creation permission and learner enrollment do not grant edit access", %{
      conn: conn,
      instructor: instructor
    } do
      section = insert(:section, type: :enrollable, open_and_free: true, lti_1p3_deployment: nil)

      {:ok, _} =
        Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_learner)])

      assert response(get(conn, ~p"/sections/independent/#{section.id}/edit"), 404)

      assert response(
               patch(conn, ~p"/sections/independent/#{section.id}",
                 section: %{title: "Updated title", start_date: "", end_date: ""}
               ),
               404
             )

      assert Repo.reload!(section).title == section.title
    end

    test "the independent editor rejects a deployment-bound section marked open and free", %{
      conn: conn,
      instructor: instructor
    } do
      section = insert(:section, type: :enrollable, open_and_free: true)

      {:ok, _} =
        Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])

      assert response(
               patch(conn, ~p"/sections/independent/#{section.id}",
                 section: %{title: "Updated title", start_date: "", end_date: ""}
               ),
               404
             )

      assert Repo.reload!(section).title == section.title
    end
  end
end
