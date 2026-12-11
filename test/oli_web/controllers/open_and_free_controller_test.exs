defmodule OliWeb.OpenAndFreeControllerTest do
  use OliWeb.ConnCase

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

      assert Sections.get_section_by_slug(section_slug).learning_model_version == :lkt_aoa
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

  describe "preview sections" do
    setup [:instructor_conn]

    setup do
      %{preview: Oli.Factory.insert(:section, type: :preview)}
    end

    test "show, edit and update treat a project's preview section as not found", %{
      conn: conn,
      preview: preview
    } do
      assert_error_sent :not_found, fn -> get(conn, ~p"/sections/independent/#{preview.id}") end

      assert_error_sent :not_found, fn ->
        get(conn, ~p"/sections/independent/#{preview.id}/edit")
      end

      assert_error_sent :not_found, fn ->
        put(conn, ~p"/sections/independent/#{preview.id}",
          section: %{start_date: "", end_date: "", registration_open: "true"}
        )
      end

      assert Repo.get!(Sections.Section, preview.id).registration_open ==
               preview.registration_open
    end
  end
end
