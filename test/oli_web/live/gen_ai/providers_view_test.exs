# Acceptance coverage: AC-001, AC-018.
defmodule OliWeb.GenAI.ProvidersViewTest do
  use OliWeb.ConnCase
  import ExUnit.CaptureLog
  import Phoenix.LiveViewTest
  alias Oli.GenAI
  alias Oli.GenAI.{Provider, TestProviders}
  alias Oli.Repo
  @route "/admin/gen_ai/providers"

  describe "Provider administration (AC-001, AC-018)" do
    setup [:admin_conn]

    test "saves credentials without echoing stored or submitted keys", %{conn: conn, admin: admin} do
      {:ok, provider} =
        TestProviders.create(%{
          name: "Secret Provider",
          adapter: :open_ai,
          base_url: "https://provider.example",
          api_key: "stored-private-key"
        })

      {:ok, view, html} = live(conn, @route)
      refute html =~ "stored-private-key"
      render_click(view, "select", %{"id" => to_string(provider.id)})
      view |> element("form#toggle_editing") |> render_change(%{"toggle_editing" => "on"})

      html =
        view
        |> form("#provider-form",
          provider: %{
            name: "Renamed Provider",
            base_url: "https://provider.example",
            api_key: "rotated-private-key",
            organization_key: "private-org",
            failure_threshold: "4",
            enabled: "true"
          }
        )
        |> render_submit()

      refute html =~ "rotated-private-key"
      refute html =~ "private-org"
      updated = Enum.find(GenAI.providers(), &(&1.id == provider.id))
      assert updated.api_key == "rotated-private-key" and updated.failure_threshold == 4

      audit =
        assert_audited(:ai_service_settings_changed,
          actor: admin,
          source: :ui,
          event_key: "ai_service:provider:#{provider.id}:updated"
        )

      assert audit.changes["api_key"] == Oli.Auditing.Changes.secret_record()
      assert audit.changes["organization_key"] == Oli.Auditing.Changes.secret_record()

      view |> element("form#toggle_editing") |> render_change(%{"toggle_editing" => "on"})

      view
      |> form("#provider-form",
        provider: %{name: "Retained key", api_key: "", organization_key: ""}
      )
      |> render_submit()

      assert Enum.find(GenAI.providers(), &(&1.id == provider.id)).api_key ==
               "rotated-private-key"
    end

    test "masks the stored key in a re-rendered URL after the key is rotated", %{conn: conn} do
      {:ok, provider} =
        TestProviders.create(%{
          name: "Rotating Provider",
          adapter: :open_ai,
          base_url: "https://provider.example",
          api_key: "stored-private-key"
        })

      {:ok, view, _} = live(conn, @route)
      render_click(view, "select", %{"id" => to_string(provider.id)})
      view |> element("form#toggle_editing") |> render_change(%{"toggle_editing" => "on"})

      html =
        view
        |> form("#provider-form",
          provider: %{
            name: "",
            base_url: "https://provider.example/?key=stored-private-key",
            api_key: "rotated-private-key"
          }
        )
        |> render_submit()

      refute html =~ "stored-private-key"
      refute html =~ "rotated-private-key"
    end

    test "renders disabled, unknown, stale and missing-model diagnostics accessibly", _ do
      provider = %Oli.GenAI.Provider{id: 88, name: "Display Provider"}

      base = %{
        administrative_enabled: true,
        monitoring_enabled: true,
        observed: :unknown,
        health_check_model_id: nil,
        last_check: nil,
        last_success: nil,
        next_check: nil,
        consecutive_failures: 0,
        consecutive_successes: 0,
        failure_category: nil
      }

      for {overrides, expected} <- [
            {%{}, "Unknown"},
            {%{observed: :stale}, "Stale"},
            {%{observed: :unavailable}, "Unavailable"},
            {%{monitoring_enabled: false}, "Health checks disabled"},
            {%{administrative_enabled: false}, "Administratively disabled"},
            {%{failure_category: :missing_probe_model}, "missing_probe_model"}
          ] do
        health = Map.merge(base, overrides)

        html =
          render_component(&OliWeb.GenAI.ProvidersView.render/1,
            providers: [provider],
            selected: provider,
            model_names: %{},
            editing: false,
            form_control_classes: OliWeb.GenAI.AdminComponents.form_control_classes(),
            diagnostics: %{health: %{error: nil, providers: %{88 => health}}},
            form: Phoenix.Component.to_form(Ecto.Changeset.change(provider), as: :provider)
          )

        assert html =~ expected
        assert html =~ "Selected health-check model"
        document = Floki.parse_document!(html)
        assert Floki.attribute(document, "#toggle_editing_checkbox", "type") == ["checkbox"]
        assert Floki.attribute(document, "#toggle_editing_checkbox", "checked") == []
        assert html =~ ~s(autocomplete="new-password")
        assert html =~ ~s(for="provider_api_key")
      end
    end

    test "invalid submitted secrets are never reflected and server rejects writes while locked",
         %{conn: conn} do
      {:ok, view, _} = live(conn, @route)
      assert render_click(view, "save", %{"provider" => %{}}) =~ "Enable editing first"
      view |> element("form#toggle_editing") |> render_change(%{"toggle_editing" => "on"})
      render_click(view, "new")

      html =
        view
        |> form("#provider-form",
          provider: %{
            name: "",
            adapter: "open_ai",
            base_url: "invalid",
            api_key: "invalid-private-key"
          }
        )
        |> render_submit()

      refute html =~ "invalid-private-key"
      assert html =~ "must be an HTTP"
    end

    test "creates and deletes a disabled Provider with audit attribution", %{
      conn: conn,
      admin: admin
    } do
      {:ok, view, _} = live(conn, @route)
      view |> element("form#toggle_editing") |> render_change(%{"toggle_editing" => "on"})
      render_click(view, "new")

      view
      |> form("#provider-form",
        provider: %{name: "New local Provider", adapter: "null", enabled: "false"}
      )
      |> render_submit()

      provider = Enum.find(GenAI.providers(), &(&1.name == "New local Provider"))
      refute provider.enabled
      view |> element("form#toggle_editing") |> render_change(%{"toggle_editing" => "on"})
      render_click(view, "delete")
      refute Enum.any?(GenAI.providers(), &(&1.id == provider.id))

      created =
        assert_audited(:ai_service_settings_changed,
          actor: admin,
          source: :ui,
          event_key: "ai_service:provider:#{provider.id}:created"
        )

      deleted =
        assert_audited(:ai_service_settings_changed,
          actor: admin,
          source: :ui,
          event_key: "ai_service:provider:#{provider.id}:deleted"
        )

      assert created.changes["enabled"] == %{"operation" => "set", "after" => false}
      assert deleted.changes["enabled"] == %{"operation" => "set", "before" => false}
    end

    test "reports a failed save and keeps the Provider when its audit event cannot be recorded",
         %{conn: conn} do
      {:ok, provider} = TestProviders.create(%{name: "Unaudited save", adapter: :null})

      {:ok, view, _} = live(conn, @route)
      render_click(view, "select", %{"id" => to_string(provider.id)})
      view |> element("form#toggle_editing") |> render_change(%{"toggle_editing" => "on"})
      reject_audit_inserts()

      html =
        capture_log_result(fn ->
          view
          |> form("#provider-form", provider: %{name: "Renamed without audit"})
          |> render_submit()
        end)

      assert html =~ "Provider could not be saved"
      refute html =~ "Provider saved"
      assert Repo.get!(Provider, provider.id) == provider
    end

    test "reports a failed delete and keeps the Provider when its audit event cannot be recorded",
         %{conn: conn} do
      {:ok, provider} = TestProviders.create(%{name: "Unaudited delete", adapter: :null})

      {:ok, view, _} = live(conn, @route)
      render_click(view, "select", %{"id" => to_string(provider.id)})
      view |> element("form#toggle_editing") |> render_change(%{"toggle_editing" => "on"})
      reject_audit_inserts()

      html = capture_log_result(fn -> render_click(view, "delete") end)

      assert html =~ "Provider is still referenced or could not be deleted"
      assert Repo.get!(Provider, provider.id) == provider
    end
  end

  describe "authorization" do
    setup [:author_conn]

    test "ordinary authors cannot access any GenAI administration", %{conn: conn} do
      for route <- [@route, "/admin/gen_ai/registered_models", "/admin/gen_ai/service_configs"] do
        assert {:error, {:redirect, _}} = live(conn, route)
      end
    end
  end

  # The rejected audit insert logs an error; the log is captured and the rendered HTML returned.
  defp capture_log_result(fun) do
    {html, _log} = with_log(fun)
    html
  end
end
