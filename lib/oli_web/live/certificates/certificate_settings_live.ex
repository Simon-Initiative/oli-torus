defmodule OliWeb.Certificates.CertificatesSettingsLive do
  use OliWeb, :live_view

  alias Oli.Accounts
  alias Oli.Auditing.Context
  alias Oli.Delivery.Certificates
  alias Oli.Delivery.Sections.Audited, as: SectionsAudited
  alias Oli.Delivery.Sections.Section
  alias Oli.Repo.Paging
  alias Oli.Repo.Sorting
  alias Oli.Publishing.DeliveryResolver
  alias OliWeb.Certificates.CertificatesIssuedTableModel
  alias OliWeb.Certificates.Components.CertificatesIssuedTab
  alias OliWeb.Certificates.Components.DesignTab
  alias OliWeb.Certificates.Components.ThresholdsTab
  alias OliWeb.Common.Breadcrumb
  alias OliWeb.Common.Params
  alias OliWeb.Sections.Mount

  on_mount {OliWeb.AuthorAuth, :mount_current_author}
  on_mount {OliWeb.UserAuth, :mount_current_user}
  on_mount OliWeb.LiveSessionPlugs.SetCtx
  on_mount OliWeb.LiveSessionPlugs.SetRouteName
  on_mount OliWeb.LiveSessionPlugs.SetUri

  def mount(params, _session, socket) do
    slug = params["product_id"] || params["section_slug"]
    socket = assigns_for(socket, :page)

    case Mount.for(slug, socket) do
      {:error, e} ->
        Mount.handle_error(socket, {:error, e})

      {_, actor, section} ->
        certificate = Certificates.get_certificate_by(%{section_id: section.id})

        {:ok,
         socket
         |> assign(actor: actor)
         |> assign(section: section)
         |> assign(section_changeset: Section.changeset(section))
         |> assign(toggle_version: 0)
         |> assign(certificate: certificate)}
    end
  end

  def handle_params(params, url, socket) do
    %{host: host, path: path} = URI.parse(url)

    route_info = Phoenix.Router.route_info(OliWeb.Router, "GET", path, host)

    %{section: section, ctx: ctx} = socket.assigns
    params = decode_params(params)

    socket =
      socket
      |> assign(params: params)
      |> assign(active_tab: params["active_tab"])
      |> assign(read_only: read_only?(route_info[:access], socket.assigns.current_author))
      |> assign(graded_pages: [])
      |> assign(table_model: CertificatesIssuedTableModel.new(ctx, [], section.slug))
      |> assigns_for(:breadcrumbs)

    case connected?(socket) do
      true -> assigns_for(socket, :tabs)
      false -> socket
    end
    |> noreply_wrapper()
  end

  defp assigns_for(socket, :breadcrumbs) do
    %{assigns: %{route_name: route_name, section: section}} = socket

    case route_name do
      :workspaces ->
        project = socket.assigns.project
        socket |> assign(breadcrumbs: breadcrumbs(:workspaces, project.slug, section))

      :delivery ->
        socket |> assign(breadcrumbs: breadcrumbs(:delivery, nil, section))

      :authoring ->
        socket |> assign(breadcrumbs: breadcrumbs(:authoring, nil, section))
    end
  end

  defp assigns_for(socket, :page) do
    case socket.assigns[:project] do
      # authoring
      nil ->
        socket

      # workspaces - assigns needed to display the left-bottom side menu
      project ->
        socket
        |> assign(resource_slug: project.slug)
        |> assign(resource_title: project.title)
        |> assign(active_view: :products)
    end
    |> assign(title: "Manage Certificate Settings")
    |> assign(current_path: "/")
  end

  defp assigns_for(socket, :thresholds) do
    section_slug = socket.assigns.section.slug

    socket
    |> assign(graded_pages: section_graded_pages(section_slug))
  end

  defp assigns_for(socket, :design) do
    certificate =
      socket.assigns.certificate ||
        Certificates.get_certificate_by(%{section_id: socket.assigns.section.id})

    socket
    |> assign(certificate: certificate)
  end

  defp assigns_for(socket, :credentials_issued) do
    params = socket.assigns.params
    params = CertificatesIssuedTab.decode_params(params)

    paging = %Paging{limit: params["limit"], offset: params["offset"]}
    sorting = %Sorting{direction: params["direction"], field: params["sort_by"]}
    text_search = params["text_search"]

    granted_certificates =
      Certificates.browse_granted_certificates(
        paging,
        sorting,
        text_search,
        socket.assigns.section
      )

    table_model = socket.assigns[:table_model]
    table_model = %{table_model | rows: granted_certificates, sort_order: params["direction"]}

    socket
    |> assign(table_model: table_model)
    |> assign(params: params)
  end

  defp assigns_for(socket, :tabs) do
    uri = socket.assigns[:uri]
    socket = assign(socket, current_path: extract_path(uri))

    active_tab = socket.assigns.params["active_tab"]

    case active_tab do
      :thresholds -> assigns_for(socket, :thresholds)
      :design -> assigns_for(socket, :design)
      :credentials_issued -> assigns_for(socket, :credentials_issued)
    end
  end

  def render(assigns) do
    ~H"""
    <div class="container mx-auto mt-10 mb-20">
      <div class="w-full flex-col justify-start items-start gap-[30px] inline-flex mb-5">
        <div role="title" class="self-stretch text-2xl font-normal">
          Certificate Settings
        </div>
        <%!-- A new id after a failed save replaces the form, so it shows the saved value --%>
        <.form
          :if={!@read_only}
          id={"certificate_toggle_form_#{@toggle_version}"}
          for={@section_changeset}
          phx-change="toggle_certificate"
          class="self-stretch justify-start items-center gap-3 inline-flex"
        >
          <input
            type="checkbox"
            class="form-check-input w-5 h-5 p-0.5"
            id="enable_certificates_checkbox"
            name="certificate_enabled"
            checked={Ecto.Changeset.get_field(@section_changeset, :certificate_enabled)}
          />
          <div class="grow shrink basis-0 text-base font-medium">
            Enable certificate capabilities for this {if @route_name == :delivery,
              do: "section",
              else: "template"}
          </div>
        </.form>
        <.tabs
          active_tab={@active_tab}
          current_path={@current_path}
          certificate_enabled={@section.certificate_enabled}
        />
      </div>

      <div :if={@section.certificate_enabled}>
        {render_tab(assigns)}
      </div>
    </div>
    """
  end

  defp render_tab(%{params: %{"active_tab" => :credentials_issued}} = assigns) do
    ~H"""
    <.live_component
      module={CertificatesIssuedTab}
      id="certificates_issued_component"
      params={@params}
      section_id={@section.id}
      section_slug={@section.slug}
      table_model={@table_model}
      ctx={@ctx}
      route_name={@route_name}
      project={if @route_name == :workspaces, do: @project, else: nil}
      read_only={@read_only}
    />
    """
  end

  defp render_tab(%{params: %{"active_tab" => :design}} = assigns) do
    ~H"""
    <.live_component
      module={DesignTab}
      id="design_component"
      actor={@actor}
      section={@section}
      certificate={@certificate}
      active_tab={@active_tab}
      read_only={@read_only}
    />
    """
  end

  defp render_tab(assigns) do
    ~H"""
    <.live_component
      module={ThresholdsTab}
      id="thresholds_component"
      actor={@actor}
      section={@section}
      certificate={@certificate}
      active_tab={@active_tab}
      graded_pages={@graded_pages}
      read_only={@read_only}
    />
    """
  end

  defp tabs(assigns) do
    ~H"""
    <div :if={@certificate_enabled} id="certificate_settings_tabs" class="flex mt-7 mb-3 gap-20">
      <div class="justify-start">
        <.tab_link
          is_tab_active={@active_tab == :thresholds}
          current_path={@current_path}
          active_tab={:thresholds}
        >
          Thresholds
        </.tab_link>
      </div>
      <div class="justify-center items-center inline-flex">
        <.tab_link
          is_tab_active={@active_tab == :design}
          current_path={@current_path}
          active_tab={:design}
        >
          Design
        </.tab_link>
      </div>
      <div class="justify-end items-center inline-flex">
        <.tab_link
          is_tab_active={@active_tab == :credentials_issued}
          current_path={@current_path}
          active_tab={:credentials_issued}
        >
          Credentials Issued
        </.tab_link>
      </div>
    </div>
    """
  end

  slot :inner_block, required: true
  attr :current_path, :string
  attr :is_tab_active, :boolean
  attr :active_tab, :atom

  defp tab_link(assigns) do
    ~H"""
    <.link
      class={[
        "text-base font-bold hover:text-[#0165da] dark:hover:text-[#0165da]",
        if(@is_tab_active,
          do: "underline text-[#0165da]",
          else: "text-black dark:text-white no-underline hover:no-underline"
        )
      ]}
      patch={@current_path <> "?active_tab=#{@active_tab}"}
    >
      {render_slot(@inner_block)}
    </.link>
    """
  end

  def handle_event("toggle_certificate", params, socket) do
    certificate_enabled = params["certificate_enabled"] == "on"

    case SectionsAudited.set_certificate_enabled(
           audit_context(socket),
           socket.assigns.section,
           certificate_enabled
         ) do
      {:ok, section} ->
        {:noreply,
         assign(socket, section: section, section_changeset: Section.changeset(section))}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, section_changeset: changeset)}

      {:error, _reason} ->
        {:noreply,
         socket
         |> update(:toggle_version, &(&1 + 1))
         |> put_flash(:error, "Could not update the certificate settings.")}
    end
  end

  defp audit_context(socket), do: Context.for_actor(socket.assigns.actor, source: :ui)

  defp read_only?(:read_only, author), do: !Accounts.is_admin?(author)
  defp read_only?(_, _author), do: false

  def handle_info({:certificate_updated, certificate}, socket) do
    {:noreply, assign(socket, certificate: certificate)}
  end

  def handle_info({:put_flash, [type, message]}, socket) do
    {:noreply,
     socket
     |> clear_flash()
     |> put_flash(type, message)}
  end

  defp breadcrumbs(:delivery, _project_slug, section) do
    [
      Breadcrumb.new(%{
        full_title: section.title,
        link: ~p"/sections/#{section.slug}/manage"
      }),
      Breadcrumb.new(%{full_title: "Manage Certificate Settings"})
    ]
  end

  defp breadcrumbs(:authoring, _project_slug, section) do
    [
      Breadcrumb.new(%{
        full_title: "Manage Section",
        link: ~p"/authoring/products/#{section.slug}"
      }),
      Breadcrumb.new(%{full_title: "Manage Certificate Settings"})
    ]
  end

  defp breadcrumbs(:workspaces, project_slug, section) do
    [
      Breadcrumb.new(%{
        full_title: "Template Overview",
        link: ~p"/workspaces/course_author/#{project_slug}/products/#{section.slug}"
      }),
      Breadcrumb.new(%{full_title: "Manage Certificate Settings"})
    ]
  end

  defp decode_params(params) do
    active_tabs = [:thresholds, :design, :credentials_issued]
    active_tab = Params.get_atom_param(params, "active_tab", active_tabs, :thresholds)

    Map.put(params, "active_tab", active_tab)
  end

  defp section_graded_pages(section_slug) do
    section_slug
    |> DeliveryResolver.graded_pages_revisions_and_section_resources()
    |> Enum.map(&(&1 |> elem(0) |> Map.take([:resource_id, :title])))
  end

  defp extract_path(uri) do
    uri
    |> URI.parse()
    |> Map.get(:path)
  end
end
