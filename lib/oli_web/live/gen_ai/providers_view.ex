defmodule OliWeb.GenAI.ProvidersView do
  use OliWeb, :live_view
  on_mount OliWeb.GenAI.AdminMount
  alias Oli.Auditing.Context
  alias Oli.GenAI
  alias Oli.GenAI.{Audited, Diagnostics, Provider}
  alias OliWeb.GenAI.AdminComponents
  alias OliWeb.Common.Breadcrumb

  @doc "Loads Provider administration with write-only credential fields."
  def mount(_, _, socket) do
    providers = GenAI.providers()
    provider = List.first(providers) || %Provider{}

    socket =
      assign(socket,
        providers: providers,
        model_names: Map.new(GenAI.registered_models(), &{&1.id, &1.name}),
        selected: %{provider | api_key: nil, organization_key: nil},
        editing: false,
        form_control_classes: AdminComponents.form_control_classes(),
        diagnostics: Diagnostics.snapshot(),
        breadcrumbs: [
          Breadcrumb.new(%{link: ~p"/admin/gen_ai/providers", full_title: "GenAI Providers"})
        ]
      )
      |> form(Ecto.Changeset.change(provider))

    case connected?(socket) do
      true -> Process.send_after(self(), :refresh, 5_000)
      false -> :ok
    end

    {:ok, socket}
  end

  @doc "Renders connection configuration separately from independently observed health."
  def render(assigns) do
    ~H"""
    <div class="flex flex-col">
      <h1 class="text-xl font-semibold">GenAI Providers</h1>
      <AdminComponents.editing_toggle editing={@editing} />
      <nav class="flex flex-wrap items-center gap-3" aria-label="GenAI administration">
        <.link navigate={~p"/admin/gen_ai/registered_models"}>Registered models</.link>
        <.link navigate={~p"/admin/gen_ai/service_configs"}>Service configurations</.link>
      </nav>
      <div class="flex flex-col gap-4 lg:flex-row">
        <div class="flex w-full flex-col lg:w-1/2">
          <p :if={@providers == []}>No Providers yet. Enable editing to create a Provider.</p>
          <ul aria-label="Providers" role="list" class="divide-y divide-gray-100">
            <li :for={provider <- @providers}>
              <button
                type="button"
                phx-click="select"
                phx-value-id={provider.id}
                aria-pressed={to_string(@selected.id == provider.id)}
                class={AdminComponents.list_item_classes(@selected.id == provider.id)}
              >
                <div class="flex min-w-0 flex-col gap-x-4">
                  <h3 class="text-base font-semibold leading-6 text-gray-900 dark:text-white">
                    {provider.name}
                  </h3>
                  <div class="text-xs text-gray-800 dark:text-gray-100">
                    Adapter: <span class="font-mono">{provider.adapter}</span>
                  </div>
                </div>
                <div class="hidden shrink-0 text-xs text-gray-500 dark:text-gray-400 sm:flex sm:items-start">
                  {Diagnostics.status(@diagnostics.health.providers[provider.id])}
                </div>
              </button>
            </li>
          </ul>
          <div class="mt-3">
            <button type="button" phx-click="new" disabled={!@editing} class="btn btn-primary btn-sm">
              + New Provider
            </button>
          </div>
        </div>
        <div class="w-full p-4 lg:w-1/2">
          <.form for={@form} id="provider-form" phx-submit="save">
            <.input
              field={@form[:name]}
              label="Provider name"
              class={@form_control_classes}
              disabled={!@editing}
            />
            <.input
              class={@form_control_classes}
              field={@form[:adapter]}
              type="select"
              label="Transport adapter"
              options={[
                {"OpenAI HTTP/1.1", :open_ai},
                {"Claude (transport deferred)", :claude},
                {"Local null", :null}
              ]}
              disabled={!@editing or not is_nil(@selected.id)}
            />
            <.input
              class="h-4 w-4 rounded border-gray-300 text-blue-600 focus:ring-blue-500 dark:border-gray-600 dark:bg-gray-700"
              field={@form[:enabled]}
              type="checkbox"
              label="Administratively enabled"
              disabled={!@editing}
            />
            <.input
              field={@form[:base_url]}
              label="Base URL or endpoint template"
              class={@form_control_classes}
              disabled={!@editing}
            />
            <p :if={@selected.adapter == :claude} class="text-sm" role="status">
              Claude managed transport is not supported. Select an OpenAI-compatible Provider for inference.
            </p>
            <p id="credential-help" class="text-sm">
              Credentials are write-only. Leave blank to retain existing keys.
            </p>
            <.input
              class={@form_control_classes}
              field={@form[:api_key]}
              type="password"
              value=""
              autocomplete="new-password"
              label="API key"
              aria-describedby="credential-help"
              disabled={!@editing}
            />
            <.input
              class={@form_control_classes}
              field={@form[:organization_key]}
              type="password"
              value=""
              autocomplete="new-password"
              label="Organization key"
              aria-describedby="credential-help"
              disabled={!@editing}
            />
            <label class="flex items-center gap-2 text-sm">
              <input
                type="checkbox"
                class="h-4 w-4 rounded border-gray-300 text-blue-600 focus:ring-blue-500 dark:border-gray-600 dark:bg-gray-700"
                name="provider[clear_organization_key]"
                value="true"
                disabled={!@editing}
              /> Clear stored organization key
            </label>
            <p class="text-sm">
              Endpoint templates may use :model, :api_key and :secondary_api_key placeholders.
            </p>
            <p class="text-sm">
              Blank probe settings inherit runtime defaults. Durations are milliseconds.
            </p>
            <.input
              :for={
                {field, label} <- [
                  probe_interval_ms: "Regular / recovery interval (ms)",
                  probe_failure_interval_ms: "Suspected failure interval (ms)",
                  probe_deadline_ms: "Probe deadline (ms)",
                  failure_threshold: "Failures to mark unavailable",
                  recovery_threshold: "Successes to recover"
                ]
              }
              class={@form_control_classes}
              field={@form[field]}
              type="number"
              min="1"
              label={label}
              disabled={!@editing}
            />
            <section aria-label="Selected Provider health" class="mt-4 rounded border p-3">
              <h2 class="font-semibold">Provider Health</h2>
              <p class="text-sm">
                Availability comes only from independent probes. Status and capacity are local to this node.
              </p>
              <p :if={@diagnostics.health.error} role="status">
                Runtime: {@diagnostics.health.error}
              </p>
              <%= case @diagnostics.health.providers[@selected.id] do %>
                <% nil -> %>
                  <p>Unknown: no monitor snapshot</p>
                <% health -> %>
                  <dl class="grid grid-cols-2 gap-2">
                    <dt>Administrative state</dt>
                    <dd>
                      {case health.administrative_enabled do
                        true -> "Enabled"
                        false -> "Disabled"
                      end}
                    </dd>
                    <dt>Observed availability</dt>
                    <dd>{Diagnostics.status(health)}</dd>
                    <dt>Selected health-check model ID</dt>
                    <dd>
                      {Map.get(@model_names, health.health_check_model_id, "Missing model")} (ID {health.health_check_model_id ||
                        "none"})
                    </dd>
                    <dt>Last check</dt>
                    <dd>{time(health.last_check)}</dd>
                    <dt>Last success</dt>
                    <dd>{time(health.last_success)}</dd>
                    <dt>Next check</dt>
                    <dd>{time(health.next_check)}</dd>
                    <dt>Consecutive failures / successes</dt>
                    <dd>{health.consecutive_failures} / {health.consecutive_successes}</dd>
                    <dt>Diagnostic category</dt>
                    <dd>{health.failure_category || "None"}</dd>
                  </dl>
              <% end %>
            </section>
            <div class="flex justify-between">
              <.button disabled={!@editing} class="mt-3 btn btn-primary" phx-disable-with="Saving…">
                Save Provider
              </.button>
              <button
                type="button"
                phx-click="delete"
                disabled={!@editing or is_nil(@selected.id)}
                data-confirm="Delete this unreferenced Provider?"
                class="mt-3 btn btn-danger"
              >
                Delete Provider
              </button>
            </div>
          </.form>
        </div>
      </div>
    </div>
    """
  end

  def handle_event("toggle_editing", _, socket),
    do: {:noreply, assign(socket, editing: !socket.assigns.editing)}

  def handle_event(event, _, %{assigns: %{editing: false}} = socket)
      when event in ["save", "delete", "new"],
      do: {:noreply, put_flash(socket, :error, "Enable editing first")}

  def handle_event("new", _, socket),
    do:
      {:noreply,
       socket |> assign(selected: %Provider{}) |> form(Ecto.Changeset.change(%Provider{}))}

  def handle_event("select", %{"id" => id}, socket) do
    case Enum.find(GenAI.providers(), &(to_string(&1.id) == id)) do
      nil ->
        {:noreply, put_flash(socket, :error, "Provider not found")}

      provider ->
        {:noreply,
         socket
         |> assign(selected: %{provider | api_key: nil, organization_key: nil})
         |> form(Ecto.Changeset.change(provider))}
    end
  end

  def handle_event("save", %{"provider" => params}, socket) do
    params =
      Map.take(
        params,
        ~w(name adapter enabled base_url api_key organization_key clear_organization_key probe_interval_ms probe_failure_interval_ms probe_deadline_ms failure_threshold recovery_threshold)
      )

    params =
      case socket.assigns.selected.id do
        nil ->
          params

        _ ->
          params
          |> Map.reject(fn {k, v} -> k in ["api_key", "organization_key"] and v == "" end)
          |> Map.delete("adapter")
      end

    params =
      case params["clear_organization_key"] do
        "true" -> Map.put(params, "organization_key", nil)
        _ -> params
      end

    context = audit_context(socket)

    result =
      case socket.assigns.selected.id do
        nil -> Audited.create(context, :provider, params)
        id -> Audited.update(context, :provider, id, params)
      end

    case result do
      {:ok, provider} ->
        {:noreply,
         socket
         |> assign(
           providers: GenAI.providers(),
           selected: %{provider | api_key: nil, organization_key: nil},
           editing: false
         )
         |> form(Ecto.Changeset.change(provider))
         |> put_flash(:info, "Provider saved")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, form(socket, changeset)}

      _ ->
        {:noreply, put_flash(socket, :error, "Provider could not be saved")}
    end
  end

  def handle_event("delete", _, %{assigns: %{selected: %Provider{id: nil}}} = socket),
    do: {:noreply, put_flash(socket, :error, "Select a saved Provider first")}

  def handle_event("delete", _, socket) do
    case Audited.delete(audit_context(socket), :provider, socket.assigns.selected.id) do
      {:ok, _} ->
        {:noreply,
         socket
         |> assign(providers: GenAI.providers(), selected: %Provider{}, editing: false)
         |> form(Ecto.Changeset.change(%Provider{}))}

      _ ->
        {:noreply,
         put_flash(socket, :error, "Provider is still referenced or could not be deleted")}
    end
  end

  def handle_info(:refresh, socket) do
    Process.send_after(self(), :refresh, 5_000)

    {:noreply,
     assign(socket,
       diagnostics: Diagnostics.snapshot(),
       providers: GenAI.providers(),
       model_names: Map.new(GenAI.registered_models(), &{&1.id, &1.name})
     )}
  end

  defp audit_context(socket), do: Context.for_actor(socket.assigns.current_author, source: :ui)

  defp time(nil), do: "None"
  defp time(value), do: to_string(value)

  defp form(socket, cs) do
    # Never return stored or just-submitted credentials in LiveView diffs or form params.
    keys = [
      Ecto.Changeset.get_field(cs, :api_key),
      Ecto.Changeset.get_field(cs, :organization_key)
    ]

    stored_keys = [cs.data.api_key, cs.data.organization_key]

    data = %{
      cs.data
      | api_key: nil,
        organization_key: nil,
        base_url: Provider.safe_url(cs.data.base_url, keys, stored_keys)
    }

    changes = Map.drop(cs.changes, [:api_key, :organization_key])

    changes =
      case changes[:base_url] do
        nil -> changes
        url -> Map.put(changes, :base_url, Provider.safe_url(url, keys, stored_keys))
      end

    params = Map.drop(cs.params || %{}, ["api_key", "organization_key"])

    params =
      case params["base_url"] do
        nil -> params
        url -> Map.put(params, "base_url", Provider.safe_url(url, keys, stored_keys))
      end

    cs = %{cs | data: data, changes: changes, params: params}
    assign(socket, form: to_form(cs, as: :provider))
  end
end
