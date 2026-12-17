defmodule OliWeb.ProductsLiveTest do
  use ExUnit.Case, async: true
  use OliWeb.ConnCase

  import Phoenix.LiveViewTest
  import Oli.Factory
  import Mox

  alias Oli.Delivery.{Paywall, Sections}
  alias Oli.Delivery.Sections.Blueprint
  alias OliWeb.Router.Helpers, as: Routes
  alias Oli.Seeder, as: DbSeeder
  alias Oli.Utils.Seeder

  @live_view_all_products Routes.live_path(OliWeb.Endpoint, OliWeb.Products.ProductsView)

  defp live_view_products_route(project_slug) do
    Routes.live_path(OliWeb.Endpoint, OliWeb.Products.ProductsView, project_slug)
  end

  defp live_view_details_route(product_slug) do
    Routes.live_path(OliWeb.Endpoint, OliWeb.Products.DetailsView, product_slug)
  end

  defp create_product(_conn) do
    product =
      insert(:section, type: :blueprint, requires_payment: true, amount: Money.new(10, "USD"))

    [product: product]
  end

  defp create_product_with_units(_conn) do
    hierarchy = DbSeeder.base_project_with_larger_hierarchy()

    {:ok, publication} =
      Oli.TestHelpers.publish_project_fixture(
        hierarchy.project,
        "create template with units",
        hierarchy.author.id
      )

    {:ok, product} =
      Sections.create_section(%{
        type: :blueprint,
        title: "Template with units",
        registration_open: true,
        context_id: UUID.uuid4(),
        base_project_id: hierarchy.project.id,
        institution_id: hierarchy.institution.id,
        publisher_id: hierarchy.project.publisher_id
      })

    {:ok, product} = Sections.create_section_resources(product, publication)

    [product: product, hierarchy: hierarchy]
  end

  defp create_product_with_payment_codes(_conn) do
    product =
      insert(:section, type: :blueprint, requires_payment: true, amount: Money.new(10, "USD"))

    stub_real_current_time()
    {:ok, _codes} = Paywall.create_payment_codes(product.slug, 20)

    [product: product]
  end

  defp create_products_with_and_without_updates(admin) do
    project = insert(:project, authors: [admin])
    container_resource = insert(:resource)

    container_revision =
      insert(:revision, %{
        resource: container_resource,
        resource_type_id: Oli.Resources.ResourceType.id_for_container(),
        content: %{},
        slug: "root_container",
        title: "Root Container"
      })

    insert(:project_resource, %{project_id: project.id, resource_id: container_resource.id})

    publication =
      insert(:publication, %{
        project: project,
        published: nil,
        root_resource_id: container_resource.id
      })

    insert(:published_resource, %{
      publication: publication,
      resource: container_resource,
      revision: container_revision,
      author: admin
    })

    {:ok, _initial_publication} =
      Oli.TestHelpers.publish_project_fixture(project, "initial publication", admin.id)

    {:ok, product_with_updates} =
      Blueprint.create_blueprint(project.slug, "Updated Template", nil)

    {:ok, _follow_up_publication} =
      Oli.TestHelpers.publish_project_fixture(project, "follow-up publication", admin.id)

    {:ok, product_without_updates} =
      Blueprint.create_blueprint(project.slug, "Current Template", nil)

    %{
      product_with_updates: product_with_updates,
      product_without_updates: product_without_updates
    }
  end

  describe "product overview content settings" do
    setup [:admin_conn, :create_product]

    test "save event updates curriculum numbering visibility", %{
      conn: conn,
      product: product,
      admin: admin
    } do
      {:ok, view, _html} = live(conn, live_view_details_route(product.slug))

      assert view
             |> element("#section_display_curriculum_item_numbering")
             |> render() =~ "checked"

      view
      |> element("form[phx-change='save']")
      |> render_change(%{
        "section" => %{"display_curriculum_item_numbering" => "false"}
      })

      updated_section = Sections.get_section!(product.id)
      refute updated_section.display_curriculum_item_numbering

      event =
        assert_audited(:product_settings_changed,
          section_id: product.id,
          actor: admin,
          source: :ui
        )

      assert event.changes["display_curriculum_item_numbering"]["after"] == false

      refute view
             |> element("#section_display_curriculum_item_numbering")
             |> render() =~ "checked"
    end

    test "saving the content options keeps the welcome title", %{conn: conn, product: product} do
      welcome_title = %{"type" => "p", "children" => [%{"text" => "Welcome!"}]}
      {:ok, product} = put_section_fields(product, %{welcome_title: welcome_title})

      {:ok, view, _html} = live(conn, live_view_details_route(product.slug))

      view
      |> element("form[phx-change='save']")
      |> render_change(%{"section" => %{"display_curriculum_item_numbering" => "false"}})

      assert Sections.get_section!(product.id).welcome_title == welcome_title

      event = assert_audited(:product_settings_changed, section_id: product.id)
      assert Map.keys(event.changes) == ["display_curriculum_item_numbering"]
    end

    test "save ignores fields the template forms do not render", %{conn: conn, product: product} do
      {:ok, view, _html} = live(conn, live_view_details_route(product.slug))

      view
      |> element("form[phx-change='save']")
      |> render_change(%{
        "section" => %{
          "display_curriculum_item_numbering" => "false",
          "grade_passback_enabled" => "true",
          "context_id" => "pushed-context",
          "assistant_enabled" => "true"
        }
      })

      updated_section = Sections.get_section!(product.id)
      refute updated_section.display_curriculum_item_numbering

      assert {updated_section.grade_passback_enabled, updated_section.context_id,
              updated_section.assistant_enabled} ==
               {product.grade_passback_enabled, product.context_id, product.assistant_enabled}
    end

    test "save event updates apply_major_updates", %{conn: conn, product: product, admin: admin} do
      {:ok, view, _html} = live(conn, live_view_details_route(product.slug))

      refute view
             |> element("#section_apply_major_updates")
             |> render() =~ "checked"

      view
      |> element("form[phx-change='save']")
      |> render_change(%{
        "section" => %{"apply_major_updates" => "true"}
      })

      updated_section = Sections.get_section!(product.id)
      assert updated_section.apply_major_updates

      event =
        assert_audited(:publication_update_policy_changed,
          section_id: product.id,
          actor: admin,
          source: :ui
        )

      assert {event.entity_type, event.changes["apply_major_updates"]["after"]} ==
               {:product, true}

      assert audit_events(:product_settings_changed, section_id: product.id) == []

      assert view
             |> element("#section_display_curriculum_item_numbering")
             |> render() =~ "checked"
    end
  end

  describe "product overview unnumbered units settings" do
    setup [:admin_conn, :create_product_with_units]

    test "save event updates unnumbered_unit_ids", %{
      conn: conn,
      product: product,
      hierarchy: hierarchy
    } do
      {:ok, view, _html} = live(conn, live_view_details_route(product.slug))

      assert render(view) =~ "Unit 1"
      assert render(view) =~ "Unit 2"

      view
      |> element("form[phx-change='save']")
      |> render_change(%{
        "section" => %{
          "display_curriculum_item_numbering" => "true",
          "unnumbered_unit_ids" => [Integer.to_string(hierarchy.unit1_resource.id)]
        }
      })

      updated_section = Sections.get_section!(product.id)
      assert updated_section.unnumbered_unit_ids == [hierarchy.unit1_resource.id]
    end

    test "save event clears unnumbered_unit_ids when the last selection is removed", %{
      conn: conn,
      product: product,
      hierarchy: hierarchy
    } do
      {:ok, product} =
        put_section_fields(product, %{unnumbered_unit_ids: [hierarchy.unit1_resource.id]})

      {:ok, view, _html} = live(conn, live_view_details_route(product.slug))

      assert render(view) =~ "Unit 1"

      view
      |> element("form[phx-change='save']")
      |> render_change(%{
        "section" => %{
          "display_curriculum_item_numbering" => "true",
          "unnumbered_unit_ids" => [""]
        }
      })

      updated_section = Sections.get_section!(product.id)
      assert updated_section.unnumbered_unit_ids == []
    end
  end

  describe "browse all products" do
    setup [:admin_conn, :create_product]

    test "shows all products list", %{conn: conn, product: product} do
      [{_, product_2} | _] = create_product(conn)

      {:ok, view, _html} = live(conn, @live_view_all_products)

      assert render(view) =~ "Browse Course Section Templates"
      assert render(view) =~ "Include Archived Templates"

      assert has_element?(view, "a", product.title)
      assert has_element?(view, "a", product_2.title)
    end

    test "shows update indicator only for templates with available updates", %{
      conn: conn,
      admin: admin
    } do
      %{
        product_with_updates: product_with_updates,
        product_without_updates: product_without_updates
      } =
        create_products_with_and_without_updates(admin)

      {:ok, view, _html} = live(conn, @live_view_all_products)

      assert has_element?(view, "#template-update-indicator-#{product_with_updates.id}")
      refute has_element?(view, "#template-update-indicator-#{product_without_updates.id}")
    end

    test "does not show update indicator for archived templates", %{
      conn: conn,
      admin: admin
    } do
      %{product_with_updates: archived_product} = create_products_with_and_without_updates(admin)

      put_section_fields!(archived_product, %{status: :archived})

      {:ok, view, _html} = live(conn, @live_view_all_products)

      view
      |> element("input[phx-click='include_archived']")
      |> render_click()

      refute has_element?(view, "#template-update-indicator-#{archived_product.id}")
    end

    test "search product by title", %{conn: conn, product: product} do
      [{_, product_2} | _] = create_product(conn)

      {:ok, view, _html} = live(conn, @live_view_all_products)

      assert has_element?(view, "a", product.title)
      assert has_element?(view, "a", product_2.title)

      view
      |> element("form[phx-change=\"text_search_change\"]")
      |> render_change(%{product_name: product.title})

      assert has_element?(view, "a", product.title)
      refute has_element?(view, "a", product_2.title)

      view
      |> element("form[phx-change='text_search_change']")
      |> render_change(%{product_name: ""})

      assert has_element?(view, "a", product.title)
      assert has_element?(view, "a", product_2.title)
    end

    test "search product by base project title", %{conn: conn, product: product} do
      [{_, product_2} | _] = create_product(conn)

      {:ok, view, _html} = live(conn, @live_view_all_products)

      assert has_element?(view, "a", product.base_project.title)
      assert has_element?(view, "a", product_2.base_project.title)

      view
      |> element("form[phx-change=\"text_search_change\"]")
      |> render_change(%{product_name: product_2.base_project.title})

      refute has_element?(view, "a", product.base_project.title)
      assert has_element?(view, "a", product_2.base_project.title)

      view
      |> element("form[phx-change='text_search_change']")
      |> render_change(%{product_name: ""})

      assert has_element?(view, "a", product.base_project.title)
      assert has_element?(view, "a", product_2.base_project.title)
    end

    @tag :flaky
    test "search product by amount", %{conn: conn, product: product} do
      [{_, product_2} | _] = create_product(conn)

      {:ok, product_2} =
        put_section_fields(product_2, %{
          amount: Money.new(250, "USD")
        })

      {:ok, view, _html} = live(conn, @live_view_all_products)

      assert has_element?(view, "a", product.title)
      assert has_element?(view, "a", product_2.title)

      view
      |> element("form[phx-change=\"text_search_change\"]")
      |> render_change(%{product_name: "250"})

      wait_while(fn -> has_element?(view, "a", product.title) end)

      refute has_element?(view, "a", product.title)
      assert has_element?(view, "a", product_2.title)

      view
      |> element("form[phx-change='text_search_change']")
      |> render_change(%{product_name: ""})

      assert has_element?(view, "a", product.title)
      assert has_element?(view, "a", product_2.title)
    end

    test "search enforces minimum characters and highlights matches", %{
      conn: conn,
      product: product
    } do
      [{_, other_product} | _] = create_product(conn)

      {:ok, view, _html} = live(conn, @live_view_all_products)

      view
      |> element("form[phx-change=\"text_search_change\"]")
      |> render_change(%{product_name: "pr"})

      assert has_element?(view, "a", product.title)
      assert has_element?(view, "a", other_product.title)
      refute has_element?(view, "span.search-highlight")

      view
      |> element("form[phx-change=\"text_search_change\"]")
      |> render_change(%{product_name: other_product.slug})

      wait_while(fn -> has_element?(view, "a", product.title) end)

      assert has_element?(view, "a", other_product.title)
      assert has_element?(view, "span.search-highlight")

      view
      |> element("form[phx-change=\"text_search_change\"]")
      |> render_change(%{product_name: ""})

      assert has_element?(view, "a", product.title)
      assert has_element?(view, "a", other_product.title)
      refute has_element?(view, "span.search-highlight")
    end

    @tag :flaky
    @tag :skip
    test "applies sorting by creation date", %{conn: conn, product: product} do
      product_2 =
        insert(:section,
          type: :blueprint,
          requires_payment: true,
          amount: Money.new(10, "USD"),
          inserted_at: yesterday(product.inserted_at)
        )

      {:ok, view, _html} = live(conn, @live_view_all_products)

      view
      |> element("th[phx-click='paged_table_sort'][phx-value-sort_by='inserted_at']")
      |> render_click()

      assert view
             |> element("tr:first-child > td:first-child")
             |> render() =~ product_2.title

      assert view
             |> element("tr:last-child > td:first-child")
             |> render() =~ product.title

      view
      |> element("th[phx-click='paged_table_sort'][phx-value-sort_by='inserted_at']")
      |> render_click()

      assert view
             |> element("tr:first-child > td:first-child")
             |> render() =~ product.title

      assert view
             |> element("tr:last-child > td:first-child")
             |> render() =~ product_2.title
    end

    test "include archived products", %{conn: conn, product: product} do
      product_2 =
        insert(:section,
          type: :blueprint,
          requires_payment: true,
          amount: Money.new(10, "USD"),
          inserted_at: yesterday(),
          status: :archived
        )

      {:ok, view, _html} = live(conn, @live_view_all_products)

      assert has_element?(view, "a", product.base_project.title)
      refute has_element?(view, "a", product_2.base_project.title)

      view
      |> element("input[phx-click='include_archived']")
      |> render_click()

      assert has_element?(view, "a", product.base_project.title)
      assert has_element?(view, "a", product_2.base_project.title)
    end

    test "applies paging", %{conn: conn} do
      first_p = insert(:section, title: "First Product", inserted_at: yesterday())
      last_p = insert(:section, title: "Last Product", inserted_at: tomorrow())

      insert_list(21, :section, inserted_at: DateTime.now!("Etc/UTC"))

      {:ok, view, _html} = live(conn, @live_view_all_products)

      assert has_element?(view, "##{last_p.id}")
      refute has_element?(view, "##{first_p.id}")

      view
      |> element("#footer_paging button[phx-click='paged_table_page_change']", "2")
      |> render_click()

      refute has_element?(view, "##{last_p.id}")
      assert has_element?(view, "##{first_p.id}")
    end
  end

  describe "user cannot access when is not logged in" do
    setup [:create_product]

    test "redirects to new session when accessing the product detail view", %{
      conn: conn,
      product: product
    } do
      product_slug = product.slug

      redirect_path =
        "/authors/log_in"

      {:error, {:redirect, %{to: ^redirect_path}}} =
        live(conn, live_view_details_route(product_slug))
    end
  end

  describe "user cannot access when is logged in as an author but is not a system admin" do
    setup [:author_conn, :create_product]

    test "redirects to new session when accessing the section overview view", %{
      conn: conn,
      product: product
    } do
      conn = get(conn, live_view_details_route(product.slug))

      redirect_path = "/unauthorized"
      assert redirected_to(conn, 302) =~ redirect_path
    end
  end

  describe "user requests the products page of a project that does not exist" do
    setup [:author_conn]

    test "redirects to the course author workspace saying the project does not exist", %{
      conn: conn
    } do
      conn = get(conn, live_view_products_route("no-such-project"))

      assert redirected_to(conn, 302) == "/workspaces/course_author"
      assert Phoenix.Flash.get(conn.assigns.flash, :info) == "That project does not exist"
    end
  end

  describe "details live view" do
    setup [:admin_conn, :create_product]

    test "returns 404 when product not exists", %{conn: conn} do
      conn = get(conn, live_view_details_route("not_exists"))

      redirect_path = "/not_found"
      assert redirected_to(conn, 302) =~ redirect_path
    end

    test "loads product data correctly", %{conn: conn, product: product} do
      {:ok, view, _html} = live(conn, live_view_details_route(product.slug))

      assert render(view) =~ "Details"
      assert render(view) =~ "The template title and description"
      assert has_element?(view, "input[value=\"#{product.title}\"]")

      # Paywall settings are now in their own section with a support team link
      assert has_element?(view, "h4", "Paywall Settings")
      assert render(view) =~ "contact our support team"
    end
  end

  describe "product overview image upload" do
    setup [:admin_conn, :create_product]

    test "displays the uploaded gallery when a current image exists", %{conn: conn} do
      product =
        insert(:section, type: :blueprint, cover_image: "https://example.com/some-image-url.png")

      {:ok, view, _html} = live(conn, live_view_details_route(product.slug))

      assert has_element?(view, "#img-preview-gallery")

      assert has_element?(
               view,
               "#selected-image-preview #current-product-img[src='https://example.com/some-image-url.png']"
             )

      assert has_element?(view, "#image-preview-thumbnail-my-course")
      assert has_element?(view, "#image-preview-thumbnail-course-picker")
      assert has_element?(view, "#image-preview-thumbnail-student-welcome")

      assert render(view) =~
               "background-image: url(&#39;https://example.com/some-image-url.png&#39;);"
    end

    test "renders no preview gallery when there is no current image", %{
      conn: conn,
      product: product
    } do
      {:ok, view, _html} = live(conn, live_view_details_route(product.slug))

      refute has_element?(view, "#img-preview-gallery")
      refute has_element?(view, "#current-product-img")
    end

    test "submit button is disabled if no file has been uploaded", %{conn: conn, product: product} do
      {:ok, view, _html} = live(conn, live_view_details_route(product.slug))

      assert view
             |> element("#img-upload-form button[type=\"submit\"]")
             |> render() =~ "disabled"
    end

    test "file is uploaded", %{conn: conn, product: product, admin: admin} do
      Oli.Test.MockAws
      |> expect(:request, 1, fn %ExAws.Operation.S3{} ->
        {:ok, %{status_code: 200}}
      end)

      {:ok, view, _html} = live(conn, live_view_details_route(product.slug))

      path = "assets/static/images/course_default.png"

      image =
        file_input(view, "#img-upload-form", :cover_image, [
          %{
            last_modified: 1_594_171_879_000,
            name: "myfile.jpeg",
            content: File.read!(path),
            type: "image/jpeg"
          }
        ])

      assert render_upload(image, "myfile.jpeg") =~ "100%"

      # submit button is enabled if a file has been uploaded
      refute view
             |> element("#img-upload-form button[type=\"submit\"]")
             |> render() =~ "disabled"

      # submitting displays new gallery
      assert view
             |> element("#img-upload-form")
             |> render_submit(%{})

      assert has_element?(view, "#img-preview-gallery")
      assert has_element?(view, "#selected-image-preview #current-product-img")

      event =
        assert_audited(:product_settings_changed,
          section_id: product.id,
          actor: admin,
          source: :ui
        )

      assert Map.keys(event.changes) == ["cover_image"]
    end

    test "canceling an upload restores previous rendered image", %{conn: conn} do
      current_image = "https://example.com/some-image-url.png"
      product = insert(:section, type: :blueprint, cover_image: current_image)

      {:ok, view, _html} = live(conn, live_view_details_route(product.slug))

      path = "assets/static/images/course_default.png"

      image =
        file_input(view, "#img-upload-form", :cover_image, [
          %{
            last_modified: 1_594_171_879_000,
            name: "myfile.jpeg",
            content: File.read!(path),
            type: "image/jpeg"
          }
        ])

      assert render_upload(image, "myfile.jpeg") =~ "100%"

      assert view
             |> has_element?("#img-upload-form div[role='progressbar']")

      view
      |> element("button[phx-click='cancel_upload']")
      |> render_click()

      assert has_element?(
               view,
               "#selected-image-preview #current-product-img[src='#{current_image}']"
             )

      assert render(view) =~ "background-image: url(&#39;#{current_image}&#39;);"
    end

    test "opens the image preview modal from the admin product details page", %{conn: conn} do
      product =
        insert(:section, type: :blueprint, cover_image: "https://example.com/some-image-url.png")

      {:ok, view, _html} = live(conn, live_view_details_route(product.slug))

      render_click(element(view, "#image-preview-thumbnail-course-picker"))

      assert has_element?(view, "#image-preview-modal.block")
      assert has_element?(view, "#image-preview-modal", "Instructor Course Builder")
    end
  end

  describe "user cannot create product until after project is published" do
    setup [:author_conn]

    test "redirects to new session when accessing the section overview view", %{
      conn: conn,
      author: author
    } do
      seeds =
        Seeder.Project.create_sample_project(%{}, author,
          project_tag: :project,
          publication_tag: :publication
        )

      %{project: project, publication: publication} = seeds

      {:ok, view, _html} = live(conn, live_view_products_route(project.slug))

      assert render(view) =~ "Templates cannot be created until project is published"

      Seeder.Project.ensure_published(seeds, publication)

      {:ok, view, _html} = live(conn, live_view_products_route(project.slug))

      assert has_element?(view, "#button-new-template", "New Template")

      view
      |> element("#button-new-template")
      |> render_click()

      assert render(view) =~ "Create Template"
      assert render(view) =~ "This can be changed later"
      assert has_element?(view, "button[type='submit']", "Create")

      view
      |> form("form[phx-submit='create']",
        create_product_form: %{"product_title" => "Authored product"}
      )
      |> render_submit()

      product = Oli.Delivery.Sections.get_section_by_slug("authored_product")

      assert_audited(:product_created,
        section_id: product.id,
        project_id: project.id,
        actor: author,
        source: :ui
      )
    end
  end

  describe "product overview - transfer payment codes" do
    setup [:admin_conn, :create_product_with_payment_codes]

    test "shows transfer payment codes button if product has payment codes and project has this option enabled",
         %{conn: conn, product: product} do
      allow_transfer_payment_codes(product.base_project)

      {:ok, view, _html} = live(conn, ~p"/authoring/products/#{product.slug}")

      assert view
             |> element("button[phx-click='show_products_to_transfer']")
             |> render() =~ "Transfer Payment Codes"

      assert has_element?(view, "div", "Allow transfer of payment codes to another template.")
    end

    test "does not show transfer payment codes button if project has this option disabled", %{
      conn: conn,
      product: product
    } do
      {:ok, view, _html} = live(conn, ~p"/authoring/products/#{product.slug}")

      refute has_element?(view, "button", "Transfer Payment Codes")

      refute has_element?(view, "div", "Allow transfer of payment codes to another template.")
    end

    test "does not show transfer payment codes button if product has no payment codes", %{
      conn: conn
    } do
      product =
        insert(:section, type: :blueprint, requires_payment: true, amount: Money.new(10, "USD"))

      allow_transfer_payment_codes(product.base_project)

      {:ok, view, _html} = live(conn, ~p"/authoring/products/#{product.slug}")

      refute has_element?(view, "button", "Transfer Payment Codes")

      refute has_element?(view, "div", "Allow transfer of payment codes to another template.")
    end

    test "shows a modal to select another product to transfer payment codes when clicking on transfer payment codes button",
         %{conn: conn, product: product} do
      product_2 =
        insert(:section,
          type: :blueprint,
          requires_payment: true,
          amount: Money.new(10, "USD"),
          base_project: product.base_project,
          base_project_id: product.base_project_id
        )

      allow_transfer_payment_codes(product.base_project)

      {:ok, view, _html} = live(conn, ~p"/authoring/products/#{product.slug}")

      view
      |> element("button[phx-click='show_products_to_transfer']")
      |> render_click()

      assert has_element?(view, "h5", "Transfer Payment Codes")

      assert has_element?(
               view,
               "h6",
               "Select a template to transfer payment codes from this template."
             )

      assert has_element?(view, ".torus-select option", product_2.title)
    end

    test "shows a message when there are no products available to transfer payment codes", %{
      conn: conn,
      product: product
    } do
      allow_transfer_payment_codes(product.base_project)

      {:ok, view, _html} = live(conn, ~p"/authoring/products/#{product.slug}")

      view
      |> element("button[phx-click='show_products_to_transfer']")
      |> render_click()

      assert has_element?(
               view,
               "h6",
               "There are no templates available to transfer payment codes."
             )
    end

    test "transfers payment codes to another product", %{
      conn: conn,
      admin: admin,
      product: product
    } do
      product_2 =
        insert(:section,
          type: :blueprint,
          requires_payment: true,
          amount: Money.new(10, "USD"),
          base_project: product.base_project,
          base_project_id: product.base_project_id
        )

      allow_transfer_payment_codes(product.base_project)

      {:ok, view, _html} = live(conn, ~p"/authoring/products/#{product.slug}")

      view
      |> element("button[phx-click='show_products_to_transfer']")
      |> render_click()

      view
      |> element("form[phx-submit='submit_transfer_payment_codes']")
      |> render_submit(%{
        "product_id" => product_2.id
      })

      refute Paywall.has_payment_codes?(product.id)
      assert Paywall.has_payment_codes?(product_2.id)

      flash =
        assert_redirected(
          view,
          ~p"/authoring/products/#{product.slug}"
        )

      assert flash["info"] == "Payment codes transferred successfully"

      event =
        assert_audited(:payment_codes_transferred,
          section_id: product.id,
          actor: admin,
          source: :ui
        )

      assert event.details == %{"transferred_count" => 20, "transferred_batch_count" => 1}
    end

    test "does not transfer payment codes to a product of another project", %{
      conn: conn,
      product: product
    } do
      foreign = insert(:section, type: :blueprint)
      allow_transfer_payment_codes(product.base_project)

      {:ok, view, _html} = live(conn, ~p"/authoring/products/#{product.slug}")

      assert render_hook(view, "submit_transfer_payment_codes", %{
               "product_id" => "#{foreign.id}"
             }) =~ "Could not transfer payment codes"

      assert Paywall.has_payment_codes?(product.id)
      refute Paywall.has_payment_codes?(foreign.id)
      assert audit_events(:payment_codes_transferred) == []
    end

    test "refuses a transfer submitted after the project stopped allowing transfers, and moves nothing",
         %{conn: conn, product: product} do
      product_2 =
        insert(:section,
          type: :blueprint,
          requires_payment: true,
          amount: Money.new(10, "USD"),
          base_project: product.base_project,
          base_project_id: product.base_project_id
        )

      allow_transfer_payment_codes(product.base_project)

      {:ok, view, _html} = live(conn, ~p"/authoring/products/#{product.slug}")

      view
      |> element("button[phx-click='show_products_to_transfer']")
      |> render_click()

      Oli.Authoring.Course.get_project!(product.base_project_id)
      |> Oli.TestHelpers.update_project_fixture(%{allow_transfer_payment_codes: false})

      view
      |> element("form[phx-submit='submit_transfer_payment_codes']")
      |> render_submit(%{"product_id" => product_2.id})

      assert Paywall.has_payment_codes?(product.id)
      refute Paywall.has_payment_codes?(product_2.id)
      assert render(view) =~ "Payment code transfers are disabled for this project."
    end

    test "shows an error when the transfer is confirmed without a destination", %{
      conn: conn,
      product: product
    } do
      allow_transfer_payment_codes(product.base_project)

      {:ok, view, _html} = live(conn, ~p"/authoring/products/#{product.slug}")

      view
      |> element("button[phx-click='show_products_to_transfer']")
      |> render_click()

      view
      |> element("form[phx-submit='submit_transfer_payment_codes']")
      |> render_submit(%{})

      assert Paywall.has_payment_codes?(product.id)
      assert render(view) =~ "Could not transfer payment codes"
    end

    test "shows an error when the transfer names a destination id out of range", %{
      conn: conn,
      product: product
    } do
      allow_transfer_payment_codes(product.base_project)

      {:ok, view, _html} = live(conn, ~p"/authoring/products/#{product.slug}")

      render_hook(view, "submit_transfer_payment_codes", %{"product_id" => "9223372036854775808"})

      assert Paywall.has_payment_codes?(product.id)
      assert render(view) =~ "Could not transfer payment codes"
    end
  end

  defp allow_transfer_payment_codes(project) do
    Oli.TestHelpers.update_project_fixture(project, %{
      allow_transfer_payment_codes: true
    })
  end

  describe "products with tags" do
    setup [:admin_conn, :create_product]

    test "displays product tags in table", %{conn: conn, admin: admin, product: product} do
      # Create and associate tags with the product
      {:ok, biology_tag} = Oli.Tags.create_tag(%{name: "Biology"})
      {:ok, chemistry_tag} = Oli.Tags.create_tag(%{name: "Chemistry"})
      {:ok, _} = Oli.Tags.associate_tag_with_section(product, biology_tag, actor: admin)
      {:ok, _} = Oli.Tags.associate_tag_with_section(product, chemistry_tag, actor: admin)

      {:ok, view, _html} = live(conn, @live_view_all_products)

      # Check that tags are displayed in the product row
      product_row = view |> element("##{product.id}") |> render()
      assert product_row =~ "Biology"
      assert product_row =~ "Chemistry"
    end

    test "displays empty tags column when product has no tags", %{conn: conn, product: product} do
      {:ok, view, _html} = live(conn, @live_view_all_products)

      # Should not show any tag pills for this product
      product_row = view |> element("##{product.id}") |> render()
      # tag pill background color
      refute product_row =~ "bg-[#f7def8]"
    end

    test "tags component is rendered in table cell", %{conn: conn} do
      {:ok, view, _html} = live(conn, @live_view_all_products)

      # Check that the TagsComponent is rendered
      assert has_element?(view, "div[phx-hook='TagsComponent']")
    end

    test "tags work specifically with blueprint sections (products)", %{
      conn: conn,
      admin: admin,
      product: product
    } do
      # Ensure this is a blueprint section
      assert product.type == :blueprint

      {:ok, product_tag} = Oli.Tags.create_tag(%{name: "ProductTag"})
      {:ok, _} = Oli.Tags.associate_tag_with_section(product, product_tag, actor: admin)

      {:ok, view, _html} = live(conn, @live_view_all_products)

      # Should display the tag
      product_row = view |> element("##{product.id}") |> render()
      assert product_row =~ "ProductTag"
    end
  end
end
