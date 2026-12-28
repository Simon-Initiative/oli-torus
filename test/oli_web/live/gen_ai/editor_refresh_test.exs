defmodule OliWeb.GenAI.EditorRefreshTest do
  use OliWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Oli.GenAI.Completions.RegisteredModel
  alias Oli.GenAI.TestProviders
  alias Oli.Repo
  alias Phoenix.LiveView.Diff

  setup [:admin_conn]

  test "provider health changes do not patch the editor inputs", %{conn: conn} do
    {:ok, provider} =
      TestProviders.create(%{
        name: "Editor refresh provider",
        adapter: :open_ai,
        base_url: "https://provider.example",
        api_key: "stored-private-key"
      })

    {:ok, view, html} = live(conn, "/admin/gen_ai/providers")
    refute html =~ "stored-private-key"
    render_click(view, "select", %{"id" => to_string(provider.id)})
    socket = editing_socket(view)

    health = %{
      administrative_enabled: true,
      monitoring_enabled: true,
      observed: :unavailable,
      health_check_model_id: nil,
      last_check: nil,
      last_success: nil,
      next_check: nil,
      consecutive_failures: 3,
      consecutive_successes: 0,
      failure_category: :http_error
    }

    diagnostics = %{health: %{error: nil, providers: %{provider.id => health}}}
    diff = render_diff(socket, diagnostics: diagnostics)

    assert diff =~ "Unavailable"
    refute diff =~ "provider["
  end

  test "routing health changes do not patch the service config editor inputs", %{conn: conn} do
    {:ok, provider} = TestProviders.create(%{name: "Editor refresh provider", adapter: :null})

    model =
      Repo.insert!(%RegisteredModel{
        name: "Editor refresh model",
        provider_id: provider.id,
        model: "null"
      })

    {:ok, config} =
      Oli.GenAI.Audited.create(Oli.TestHelpers.audit_context(), :service_config, %{
        name: "Editor refresh config",
        primary_model_id: model.id
      })

    {:ok, view, _html} = live(conn, "/admin/gen_ai/service_configs")
    render_click(view, "select", %{"id" => to_string(config.id)})
    socket = editing_socket(view)

    row = %{
      tier: :primary,
      model: model.name,
      status: "Unavailable",
      transport: "Local",
      occupancy: nil
    }

    diff = render_diff(socket, health: [row])

    assert diff =~ "Unavailable"
    refute diff =~ "service_config["
  end

  defp editing_socket(view) do
    view |> element("form#toggle_editing") |> render_change(%{"toggle_editing" => "on"})
    :sys.get_state(view.pid).socket
  end

  # LiveViewTest renders merged HTML. Inspect the incremental diff to catch input
  # patches that would replace values held only in the browser.
  defp render_diff(socket, changed_assigns) do
    {_, fingerprints, components} =
      Diff.render(
        socket,
        socket.view.render(socket.assigns),
        Diff.new_fingerprints(),
        Diff.new_components()
      )

    updated = Phoenix.Component.assign(socket, changed_assigns)

    {diff, _, _} =
      Diff.render(updated, updated.view.render(updated.assigns), fingerprints, components)

    Jason.encode!(diff)
  end
end
