defmodule OliWeb.Certificates.Components.DesignTabTest do
  use OliWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import LiveComponentTests
  import Oli.Factory

  alias OliWeb.Certificates.Components.DesignTab

  describe "certificate design component" do
    setup [:setup_certificate]

    test "renders design component correctly", %{
      conn: conn,
      certificate: certificate,
      section: section
    } do
      {:ok, comp, _html} =
        live_component_isolated(conn, DesignTab, %{
          id: "certificate_design_component",
          certificate: certificate,
          section: section,
          read_only: false,
          actor: insert(:author)
        })

      # Check for static text and key form elements
      assert has_element?(comp, "div", "Create and preview your certificate.")
      assert has_element?(comp, "form#certificate-settings-design-form")
      assert has_element?(comp, ".text-base.font-bold", "Course Title")
      assert has_element?(comp, ".text-base.font-bold", "Subtitle")
      assert has_element?(comp, ".text-base.font-bold", "Administrators")
      assert has_element?(comp, "button", "Save Design")
    end

    test "validates certificate design changes on input change", %{
      conn: conn,
      certificate: certificate,
      section: section
    } do
      {:ok, comp, _html} =
        live_component_isolated(conn, DesignTab, %{
          id: "certificate_design_component",
          certificate: certificate,
          section: section,
          read_only: false,
          actor: insert(:author)
        })

      # Simulate a change on the certificate form (triggers the "validate" event)
      comp
      |> element("form#certificate-settings-design-form")
      |> render_change(%{"certificate" => %{"title" => "New Course Title"}})

      # Check that the input has been updated with the new value
      assert has_element?(
               comp,
               "input[name=\"certificate[title]\"][value=\"New Course Title\"]"
             )
    end

    test "handles validation with unknown fields gracefully", %{
      conn: conn,
      certificate: certificate,
      section: section
    } do
      {:ok, comp, _html} =
        live_component_isolated(conn, DesignTab, %{
          id: "certificate_design_component",
          certificate: certificate,
          section: section,
          read_only: false,
          actor: insert(:author)
        })

      # Simulate form change with unknown fields (like _unused_* fields from Phoenix)
      comp
      |> element("form#certificate-settings-design-form")
      |> render_change(%{
        "certificate" => %{
          "title" => "Test Title",
          "description" => "Test Description",
          "_unused_admin_name1" => "",
          "_unused_admin_name2" => "",
          "_unused_description" => ""
        }
      })

      # Should not crash and should update the known fields
      assert has_element?(
               comp,
               "input[name=\"certificate[title]\"][value=\"Test Title\"]"
             )

      assert has_element?(
               comp,
               "input[name=\"certificate[description]\"][value=\"Test Description\"]"
             )
    end

    test "saves certificate with all required fields", %{
      conn: conn,
      certificate: certificate,
      section: section
    } do
      {:ok, comp, _html} =
        live_component_isolated(conn, DesignTab, %{
          id: "certificate_design_component",
          certificate: certificate,
          section: section,
          read_only: false,
          actor: insert(:author)
        })

      # Fill in the form
      comp
      |> element("form#certificate-settings-design-form")
      |> render_change(%{
        "certificate" => %{
          "title" => "Updated Course Title",
          "description" => "Updated Course Description",
          "admin_name1" => "John Doe",
          "admin_title1" => "Professor"
        }
      })

      # Submit the form
      comp
      |> element("form#certificate-settings-design-form")
      |> render_submit()

      # Should show preview after save
      assert has_element?(comp, ".fixed.inset-0.z-50", "Certificate Preview")
    end

    test "shows preview immediately after save without double click", %{
      conn: conn,
      certificate: certificate,
      section: section
    } do
      {:ok, comp, _html} =
        live_component_isolated(conn, DesignTab, %{
          id: "certificate_design_component",
          certificate: certificate,
          section: section,
          read_only: false,
          actor: insert(:author)
        })

      # Fill and submit form
      comp
      |> element("form#certificate-settings-design-form")
      |> render_change(%{
        "certificate" => %{
          "title" => "Test Course",
          "description" => "Test Description"
        }
      })

      comp
      |> element("form#certificate-settings-design-form")
      |> render_submit()

      # Preview should appear immediately
      assert has_element?(comp, ".fixed.inset-0.z-50", "Certificate Preview")
      assert has_element?(comp, "iframe")
    end
  end

  describe "certificate design component audit" do
    setup [:setup_certificate]

    test "a save records the design change with the actor", ctx do
      actor = insert(:author)

      {:ok, comp, _html} =
        live_component_isolated(ctx.conn, DesignTab, %{
          id: "certificate_design_component",
          certificate: ctx.certificate,
          section: ctx.section,
          read_only: false,
          actor: actor
        })

      comp
      |> element("form#certificate-settings-design-form")
      |> render_change(%{"certificate" => %{"admin_name1" => "Dr. Jones"}})

      comp |> element("form#certificate-settings-design-form") |> render_submit()

      event =
        assert_audited(:certificate_settings_changed,
          entity_id: "#{ctx.certificate.id}",
          actor: actor
        )

      assert event.changes == %{
               "admin_name1" => %{"operation" => "set", "before" => nil, "after" => "Dr. Jones"}
             }
    end

    test "removing a logo writes only the logo and keeps unsaved edits in the form", ctx do
      section = insert(:section)

      certificate =
        insert(:certificate,
          section: section,
          logo1: "data:image/png;base64, AAAA",
          admin_name1: "Keep me"
        )

      {:ok, comp, _html} =
        live_component_isolated(ctx.conn, DesignTab, %{
          id: "certificate_design_component",
          certificate: certificate,
          section: section,
          read_only: false,
          actor: insert(:author)
        })

      comp
      |> element("form#certificate-settings-design-form")
      |> render_change(%{"certificate" => %{"title" => "Unsaved title"}})

      comp |> element("button[phx-value-id=logo1]") |> render_click()

      stored = Oli.Repo.get!(Oli.Delivery.Sections.Certificate, certificate.id)
      assert {stored.logo1, stored.title} == {nil, certificate.title}
      assert has_element?(comp, "input[value='Unsaved title']")

      event = assert_audited(:certificate_settings_changed, entity_id: "#{certificate.id}")
      assert event.changes == %{"logo1" => Oli.Auditing.Changes.secret_record()}
    end

    test "a logo uploaded for a save that failed is saved by the next one", ctx do
      %{certificate: certificate, section: section} = ctx

      {:ok, comp, _html} =
        live_component_isolated(ctx.conn, DesignTab, %{
          id: "certificate_design_component",
          certificate: certificate,
          section: section,
          read_only: false,
          actor: insert(:author)
        })

      form = "form#certificate-settings-design-form"

      comp
      |> file_input(form, :logo, [%{name: "logo.png", content: "PNG", type: "image/png"}])
      |> render_upload("logo.png")

      comp
      |> element(form)
      |> render_change(%{"certificate" => %{"title" => String.duplicate("a", 500)}})

      comp |> element(form) |> render_submit()

      assert Oli.Repo.reload!(certificate).logo1 == nil

      comp |> element(form) |> render_change(%{"certificate" => %{"title" => "Fixed title"}})
      comp |> element(form) |> render_submit()

      stored = Oli.Repo.reload!(certificate)
      assert stored.title == "Fixed title"
      assert stored.logo1 == "data:image/png;base64, #{Base.encode64("PNG")}"
    end

    test "a logo uploaded before the certificate exists is saved once it does", ctx do
      section = insert(:section)

      {:ok, comp, _html} =
        live_component_isolated(ctx.conn, DesignTab, %{
          id: "certificate_design_component",
          certificate: nil,
          section: section,
          read_only: false,
          actor: insert(:author)
        })

      form = "form#certificate-settings-design-form"

      comp
      |> file_input(form, :logo, [%{name: "logo.png", content: "PNG", type: "image/png"}])
      |> render_upload("logo.png")

      comp |> element(form) |> render_submit()

      certificate = insert(:certificate, section: section, logo1: nil)

      LiveComponentTests.Driver.run(comp, fn socket ->
        attrs = Map.put(socket.assigns.lc_attrs, :certificate, certificate)
        {:reply, :ok, Phoenix.Component.assign(socket, lc_attrs: attrs)}
      end)

      comp |> element(form) |> render_submit()

      assert Oli.Repo.reload!(certificate).logo1 ==
               "data:image/png;base64, #{Base.encode64("PNG")}"
    end

    test "remove_logo with a field that is not a logo writes nothing", ctx do
      section = insert(:section)

      certificate =
        insert(:certificate,
          section: section,
          logo1: "data:image/png;base64, AAAA",
          admin_name1: "Keep me"
        )

      {:ok, comp, _html} =
        live_component_isolated(ctx.conn, DesignTab, %{
          id: "certificate_design_component",
          certificate: certificate,
          section: section,
          read_only: false,
          actor: insert(:author)
        })

      comp |> element("button[phx-value-id=logo1]") |> render_click(%{"id" => "admin_name1"})

      assert Oli.Repo.get!(Oli.Delivery.Sections.Certificate, certificate.id).admin_name1 ==
               "Keep me"

      assert audit_events(:certificate_settings_changed) == []
    end
  end

  describe "certificate design component read only mode" do
    setup [:setup_certificate]

    test "renders design component correctly and navigate between certificates", %{
      conn: conn,
      certificate: certificate
    } do
      {:ok, comp, _html} =
        live_component_isolated(conn, DesignTab, %{
          id: "certificate_design_component",
          certificate: certificate,
          read_only: true
        })

      # Certificate of completion is displayed by default
      assert element(comp, "iframe") |> render() =~ "Certificate of Completion"
      # The previous button is disabled
      assert has_element?(comp, "button[role=\"prev button\"][disabled]")

      # See next design preview (distinction)
      element(comp, "button[role=\"next button\"]") |> render_click()

      # Certificate with distinction is displayed
      assert element(comp, "iframe") |> render() =~ "Certificate with Distinction"
      # The next button is disabled
      assert has_element?(comp, "button[role=\"next button\"][disabled]")
    end

    test "can use carousel dots to preview different certificates", %{
      conn: conn,
      certificate: certificate
    } do
      {:ok, comp, _html} =
        live_component_isolated(conn, DesignTab, %{
          id: "certificate_design_component",
          certificate: certificate,
          read_only: true
        })

      # Certificate of completion is displayed by default
      assert element(comp, "iframe") |> render() =~ "Certificate of Completion"
      # The current dot in carousel is disabled
      assert has_element?(comp, "button[role=\"carousel prev button\"][disabled]")

      # See next design preview (distinction)
      element(comp, "button[role=\"carousel next button\"]") |> render_click()

      # Certificate with distinction is displayed
      assert element(comp, "iframe") |> render() =~ "Certificate with Distinction"
      # The next button is disabled
      assert has_element?(comp, "button[role=\"carousel next button\"][disabled]")
    end
  end

  defp setup_certificate(_context) do
    section = insert(:section)
    certificate = insert(:certificate, section: section)
    %{certificate: certificate, section: section}
  end
end
