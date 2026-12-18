defmodule OliWeb.Delivery.RemixSection do
  use OliWeb, :live_view
  use OliWeb.Common.Modal

  require Logger

  import OliWeb.Curriculum.Utils,
    only: [
      is_container?: 1
    ]

  alias Oli.Repo
  alias Oli.Authoring.Course.Project
  alias Oli.Resources
  alias Oli.Resources.Revision
  alias OliWeb.Router.Helpers, as: Routes

  alias Oli.Accounts.{
    User,
    Author
  }

  alias OliWeb.Delivery.Remix.{
    DropTarget,
    Entry
  }

  @max_page_limit 100
  @max_page_offset 10_000

  alias Oli.Delivery.Hierarchy
  alias Oli.Delivery.Hierarchy.HierarchyNode
  alias OliWeb.Common.Hierarchy.HierarchyPicker.TableModel, as: PagesTableModel
  alias OliWeb.Common.Hierarchy.Publications.TableModel, as: PublicationsTableModel
  alias OliWeb.Common.Breadcrumb
  alias OliWeb.Common.Table.SortableTableModel

  alias OliWeb.Delivery.Remix.{
    RemoveModal,
    AddMaterialsModal,
    HideResourceModal,
    UnsavedChangesModal
  }

  alias OliWeb.Curriculum.OptionsModalContent
  alias OliWeb.Components.Modal
  alias OliWeb.Curriculum.Container.ContainerLiveHelpers

  alias OliWeb.Common.Hierarchy.MoveModal
  alias OliWeb.Sections.Mount
  alias Oli.Delivery.Sections.Section
  alias Oli.Delivery.Remix
  alias Oli.Delivery.Remix.Telemetry, as: RemixTelemetry
  alias OliWeb.Common.Cancel
  alias Oli.Delivery.Gating

  on_mount {OliWeb.AuthorAuth, :mount_current_author}
  on_mount {OliWeb.UserAuth, :mount_current_user}
  on_mount OliWeb.LiveSessionPlugs.SetRouteName

  defp redirect_after_save(:instructor, %Section{slug: slug}),
    do: ~p"/sections/#{slug}/remix"

  defp redirect_after_save(:instructor, %Section{slug: slug}, _socket),
    do: ~p"/sections/#{slug}/manage"

  defp redirect_after_save(:product_creator, %Section{slug: slug}, socket),
    do: Routes.live_path(socket, OliWeb.Products.DetailsView, slug)

  # The account that opened the remix is the actor; `author` is the one draft containers and
  # template edits are written as.
  defp save_remix(socket, state, author) do
    Oli.Delivery.Sections.Audited.save_remix(
      Oli.Auditing.Context.for_actor(socket.assigns.actor, source: :ui),
      state,
      author
    )
  end

  defp set_breadcrumbs(type, section) do
    type
    |> OliWeb.Sections.OverviewView.set_breadcrumbs(section)
    |> breadcrumb(section)
  end

  defp set_product_breadcrumbs(section, socket) do
    route_name = socket.assigns[:route_name]
    project = socket.assigns[:project]
    overview_link = Breadcrumb.product_overview_link(section, route_name, project)

    page_link =
      case {route_name, project} do
        {:workspaces, %Project{slug: project_slug}} ->
          ~p"/workspaces/course_author/#{project_slug}/products/#{section.slug}/remix"

        _ ->
          ~p"/authoring/products/#{section.slug}/remix"
      end

    [
      Breadcrumb.new(%{full_title: "Template Overview", link: overview_link}),
      Breadcrumb.new(%{full_title: "Customize Content", link: page_link})
    ]
  end

  defp breadcrumb(previous, section) do
    previous ++
      [
        Breadcrumb.new(%{
          full_title: "Customize Content",
          link: Routes.live_path(OliWeb.Endpoint, __MODULE__, section.slug)
        })
      ]
  end

  def mount(
        %{
          "section_slug" => section_slug
        },
        _session,
        socket
      ) do
    case remix_mount_for(section_slug, socket) do
      {:error, e} ->
        Mount.handle_error(socket, {:error, e})

      {:admin, current_author, section} ->
        socket = assign(socket, actor: current_author)

        cond do
          section.open_and_free ->
            mount_as_open_and_free(socket, section)

          section.type == :blueprint ->
            mount_as_product_creator(socket, section, current_author)

          section.type == :enrollable ->
            mount_as_admin_instructor(socket, section, current_author)

          true ->
            mount_as_instructor(socket, section, current_author)
        end

      {:user, current_user, section} ->
        mount_as_instructor(assign(socket, actor: current_user), section, current_user)

      {:author, current_author, section} ->
        mount_as_product_creator(assign(socket, actor: current_author), section, current_author)
    end
  end

  defp remix_mount_for(section_slug, socket) do
    case Oli.Delivery.Sections.get_section_by_slug(section_slug) do
      %Section{type: :enrollable} = section ->
        case {socket.assigns[:current_user], socket.assigns[:current_author]} do
          {%User{hidden: true} = current_user, _current_author} ->
            if Oli.Delivery.AuthorizationPolicy.access(current_user, :remix_section, section) do
              {:user, current_user, section}
            else
              Mount.for(section_slug, socket, :remix_section)
            end

          _ ->
            Mount.for(section_slug, socket, :remix_section)
        end

      _ ->
        Mount.for(section_slug, socket, :remix_section)
    end
  end

  def mount_as_instructor(socket, section, %User{} = current_user) do
    {:ok, state} = Remix.init(section, current_user)

    init_state_from_remix(socket, state,
      breadcrumbs: set_breadcrumbs(:user, state.section),
      redirect_after_save: redirect_after_save(:instructor, state.section)
    )
  end

  def mount_as_instructor(socket, section, %Author{} = current_author) do
    {:ok, state} = Remix.init(section, current_author)

    init_state_from_remix(socket, state,
      breadcrumbs: set_breadcrumbs(:user, state.section),
      redirect_after_save: redirect_after_save(:instructor, state.section, socket)
    )
  end

  def mount_as_admin_instructor(socket, section, %Author{} = current_author) do
    case Remix.init_admin_instructor(section, current_author) do
      {:ok, state} ->
        init_state_from_remix(socket, state,
          breadcrumbs: set_breadcrumbs(:user, state.section),
          redirect_after_save: redirect_after_save(:instructor, state.section, socket)
        )

      {:error, reason} ->
        Mount.handle_error(socket, {:error, reason})
    end
  end

  def mount_as_open_and_free(
        socket,
        section
      ) do
    # only permit authoring admin level access
    {:ok, state} = Remix.init_open_and_free(section)

    init_state_from_remix(socket, state,
      breadcrumbs: set_breadcrumbs(:admin, state.section),
      redirect_after_save: redirect_after_save(:instructor, state.section)
    )
  end

  def mount_as_product_creator(
        socket,
        section,
        current_author
      ) do
    if Oli.Delivery.Sections.Blueprint.is_author_of_blueprint?(section.slug, current_author.id) or
         Oli.Delivery.AuthorizationPolicy.access(current_author, :remix_section, section) do
      {:ok, state} =
        if Oli.Delivery.AuthorizationPolicy.access(current_author, :remix_section, section) do
          Remix.init_open_and_free(section)
        else
          Remix.init(section, current_author)
        end

      init_state_from_remix(socket, state,
        redirect_after_save: redirect_after_save(:product_creator, state.section, socket)
      )
    else
      {:ok, redirect(socket, to: Routes.static_page_path(OliWeb.Endpoint, :unauthorized))}
    end
  end

  def handle_params(_params, url, %{assigns: %{section: %{type: :blueprint}}} = socket) do
    section = socket.assigns.section
    route_name = socket.assigns[:route_name]
    project = socket.assigns[:project]

    {:noreply,
     assign(socket,
       breadcrumbs: set_product_breadcrumbs(section, socket),
       return_to: current_path(url),
       redirect_after_save: product_overview_url(section, route_name, project)
     )}
  end

  def handle_params(_params, url, socket),
    do: {:noreply, assign(socket, return_to: current_path(url))}

  defp product_overview_url(section, :workspaces, %Project{slug: project_slug}),
    do: ~p"/workspaces/course_author/#{project_slug}/products/#{section.slug}"

  defp product_overview_url(section, _, _project),
    do: ~p"/authoring/products/#{section.slug}"

  defp init_state_from_remix(socket, state, opts) do
    base_project = Repo.preload(state.section, :base_project).base_project

    params = %{
      text_filter: "",
      limit: 5,
      offset: 0,
      sort_by: :title,
      sort_order: :asc
    }

    {:ok, pages_table_model} = PagesTableModel.new([])

    redirect_after_save = Keyword.fetch!(opts, :redirect_after_save)
    breadcrumbs = Keyword.get(opts, :breadcrumbs, [])
    available_sources = state.available_sources
    pinned_project_publications = state.pinned_project_publications

    {:ok, publications_table_model} =
      PublicationsTableModel.new(available_sources |> Enum.take(5))

    publications_table_model_total_count = length(available_sources)
    publications_table_model_params = params

    # Get source page resource IDs for gating conditions
    source_page_resource_ids = Gating.source_page_resource_map(state.section.id)

    {:ok,
     assign(socket,
       title: "Customize Content",
       section: state.section,
       pinned_project_publications: pinned_project_publications,
       base_project: base_project,
       project_hierarchy: %{children: []},
       previous_hierarchy: state.hierarchy,
       hierarchy: state.hierarchy,
       pages_table_model_total_count: 0,
       pages_table_model_params: params,
       pages_table_model: pages_table_model,
       active: state.hierarchy,
       dragging: nil,
       selected: nil,
       has_unsaved_changes: false,
       breadcrumbs: breadcrumbs,
       redirect_after_save: redirect_after_save,
       available_sources: available_sources,
       publications_table_model: publications_table_model,
       publications_table_model_total_count: publications_table_model_total_count,
       publications_table_model_params: publications_table_model_params,
       is_product: is_product?(socket) or state.section.type == :blueprint,
       remix_state: state,
       source_page_resource_ids: source_page_resource_ids,
       show_add_materials_modal: false,
       show_unsaved_changes_modal: false,
       unsaved_changes_reason: :navigation,
       options_modal_assigns: nil,
       pending_navigation_target: nil,
       return_to: ~p"/sections/#{state.section.slug}/remix"
     )}
  end

  # handle change of selection
  def handle_event("select", %{"uuid" => uuid}, socket) do
    %{active: active} = socket.assigns

    selected =
      Enum.find(active.children, fn node ->
        node.uuid == uuid
      end)

    {:noreply, assign(socket, :selected, selected)}
  end

  def handle_event("set_active", %{"uuid" => uuid}, socket) do
    %{remix_state: state} = socket.assigns

    {:ok, state} = Remix.select_active(state, uuid)

    {:noreply, assign(socket, active: state.active, remix_state: state)}
  end

  def handle_event("keydown", %{"key" => key, "shiftKey" => shiftKeyPressed?} = params, socket) do
    %{active: active} = socket.assigns

    focused_index =
      case params["index"] do
        nil -> nil
        stringIndex -> String.to_integer(stringIndex)
      end

    last_index = length(active.children) - 1

    case {focused_index, key, shiftKeyPressed?} do
      {nil, _, _} ->
        {:noreply, socket}

      {^last_index, "ArrowDown", _} ->
        {:noreply, socket}

      {0, "ArrowUp", _} ->
        {:noreply, socket}

      # Each drop target has a corresponding entry after it with a matching index.
      # That means that the "drop index" is the index of where you'd like to place the item AHEAD OF
      # So to reorder an item below its current position, we add +2 ->
      # +1 would mean insert it BEFORE the next item, but +2 means insert it before the item after the next item.
      # See the logic in container editor that does the adjustment based on the positions of the drop targets.
      {focused_index, "ArrowDown", true} ->
        handle_event(
          "reorder",
          %{
            "sourceIndex" => Integer.to_string(focused_index),
            "dropIndex" => Integer.to_string(focused_index + 2)
          },
          socket
        )

      {focused_index, "ArrowUp", true} ->
        handle_event(
          "reorder",
          %{
            "sourceIndex" => Integer.to_string(focused_index),
            "dropIndex" => Integer.to_string(focused_index - 1)
          },
          socket
        )

      {focused_index, "Enter", _} ->
        {:noreply, assign(socket, :selected, Enum.at(active.children, focused_index))}

      {_, _, _} ->
        {:noreply, socket}
    end
  end

  # handle reordering event
  def handle_event("reorder", %{"sourceIndex" => source_index, "dropIndex" => drop_index}, socket) do
    %{remix_state: state} = socket.assigns

    source_index = String.to_integer(source_index)
    destination_index = String.to_integer(drop_index)

    {:ok, state} = Remix.reorder(state, source_index, destination_index)

    {:noreply,
     assign(socket,
       remix_state: state,
       hierarchy: state.hierarchy,
       active: state.active,
       has_unsaved_changes: true
     )}
  end

  # handle drag events
  def handle_event("dragstart", drag_uuid, socket) do
    {:noreply, assign(socket, dragging: drag_uuid)}
  end

  def handle_event("dragend", _, socket) do
    {:noreply, assign(socket, dragging: nil)}
  end

  def handle_event("cancel", _, socket) do
    modal_assigns = %{
      title: "Cancel changes",
      id: "cancel_modal",
      ok: "ok_cancel_modal",
      cancel: "cancel_modal"
    }

    modal = fn assigns ->
      ~H"""
      <Cancel.render {@modal_assigns}>Are you sure you want to cancel?</Cancel.render>
      """
    end

    {:noreply,
     show_modal(
       socket,
       modal,
       modal_assigns: modal_assigns
     )}
  end

  def handle_event("cancel_modal", _, socket) do
    {:noreply, hide_modal(socket, modal_assigns: nil)}
  end

  def handle_event("ok_cancel_modal", _, socket) do
    %{previous_hierarchy: previous_hierarchy} = socket.assigns

    {:noreply,
     socket
     |> assign(
       hierarchy: previous_hierarchy,
       active: previous_hierarchy,
       has_unsaved_changes: false,
       remix_state: %{
         socket.assigns.remix_state
         | hierarchy: previous_hierarchy,
           active: previous_hierarchy,
           has_unsaved_changes: false
       }
     )
     |> hide_modal(modal_assigns: nil)}
  end

  # TODO(MER-4057 PR2): Use type param when container type selection modal is added
  def handle_event("create_container", %{"type" => _type}, socket) do
    if socket.assigns.is_product do
      %{remix_state: state} = socket.assigns
      title = Oli.Delivery.Remix.ContainerCreation.generate_title(state.active)
      author_id = socket.assigns[:current_author] && socket.assigns.current_author.id

      new_state = Remix.create_container(state, :container, title, author_id: author_id)
      new_node = List.last(new_state.active.children)

      {:noreply,
       socket
       |> assign(
         remix_state: new_state,
         hierarchy: new_state.hierarchy,
         active: new_state.active,
         has_unsaved_changes: new_state.has_unsaved_changes
       )
       |> open_options_modal(new_node.uuid, "Apply")}
    else
      {:noreply, socket}
    end
  end

  def handle_event("show_options_modal", %{"uuid" => uuid}, socket) do
    {:noreply, open_options_modal(socket, uuid, "Apply")}
  end

  def handle_event("restart_options_modal", _, socket) do
    {:noreply, assign(socket, options_modal_assigns: nil)}
  end

  def handle_event("validate-options", %{"revision" => revision_params}, socket) do
    case socket.assigns[:options_modal_assigns] do
      %{revision: revision} = modal_assigns ->
        revision_params = ContainerLiveHelpers.decode_revision_params(revision_params)

        changeset =
          revision
          |> Resources.change_revision(revision_params)
          |> Map.put(:action, :validate)
          |> Phoenix.Component.to_form()

        {:noreply, assign(socket, options_modal_assigns: %{modal_assigns | form: changeset})}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("save-options", %{"revision" => revision_params}, socket) do
    case socket.assigns[:options_modal_assigns] do
      %{revision: revision, revision_uuid: revision_uuid} = modal_assigns ->
        revision_params = ContainerLiveHelpers.decode_revision_params(revision_params)

        changeset =
          revision
          |> Resources.change_revision(revision_params)
          |> Map.put(:action, :validate)

        if changeset.valid? do
          case Remix.update_container_options(
                 socket.assigns.remix_state,
                 revision_uuid,
                 revision_params
               ) do
            {:ok, state} ->
              {:noreply,
               assign(socket,
                 options_modal_assigns: nil,
                 remix_state: state,
                 hierarchy: state.hierarchy,
                 active: state.active,
                 has_unsaved_changes: state.has_unsaved_changes
               )}

            {:error, _reason} ->
              {:noreply,
               put_flash(socket, :error, "Failed to apply container options. Please try again.")}
          end
        else
          {:noreply,
           assign(socket,
             options_modal_assigns: %{
               modal_assigns
               | form: Phoenix.Component.to_form(changeset)
             }
           )}
        end

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("save", _, socket) do
    %{remix_state: state} = socket.assigns
    author = socket.assigns[:current_author]

    case save_remix(socket, state, author) do
      {:ok, section} ->
        # Reload state to reflect the saved hierarchy
        {:ok, new_state} = reload_remix_state(section, socket)

        {:noreply,
         socket
         |> put_flash(:info, "Your work has been saved.")
         |> assign(
           remix_state: new_state,
           hierarchy: new_state.hierarchy,
           active: new_state.active,
           previous_hierarchy: new_state.hierarchy,
           has_unsaved_changes: false
         )}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Failed to save changes. Please try again.")}
    end
  end

  def handle_event("show_unsaved_changes_modal", %{"target" => target} = params, socket) do
    cond do
      not valid_internal_path?(target) ->
        {:noreply, socket}

      socket.assigns.has_unsaved_changes ->
        {:noreply,
         assign(socket,
           show_unsaved_changes_modal: true,
           unsaved_changes_reason: unsaved_changes_reason(params["reason"]),
           pending_navigation_target: target
         )}

      true ->
        {:noreply,
         navigate_to_pending_target(socket, target, unsaved_changes_reason(params["reason"]))}
    end
  end

  def handle_event("dismiss_unsaved_changes_modal", _, socket) do
    {:noreply,
     assign(socket,
       show_unsaved_changes_modal: false,
       unsaved_changes_reason: :navigation,
       pending_navigation_target: nil
     )}
  end

  def handle_event("unsaved_changes_save", _, socket) do
    %{remix_state: state} = socket.assigns
    author = socket.assigns[:current_author]
    target = socket.assigns.pending_navigation_target || socket.assigns.redirect_after_save
    reason = socket.assigns.unsaved_changes_reason

    case save_remix(socket, state, author) do
      {:ok, section} ->
        {:ok, new_state} = reload_remix_state(section, socket)

        {:noreply,
         socket
         |> put_flash(:info, "Your work has been saved.")
         |> assign(
           remix_state: new_state,
           hierarchy: new_state.hierarchy,
           active: new_state.active,
           previous_hierarchy: new_state.hierarchy,
           has_unsaved_changes: false,
           show_unsaved_changes_modal: false,
           unsaved_changes_reason: :navigation,
           pending_navigation_target: nil
         )
         |> navigate_to_pending_target(target, reason)}

      {:error, _reason} ->
        {:noreply,
         socket
         |> put_flash(:error, "Failed to save changes. Please try again.")
         |> assign(show_unsaved_changes_modal: false, unsaved_changes_reason: :navigation)}
    end
  end

  def handle_event("unsaved_changes_leave", _, socket) do
    target = socket.assigns.pending_navigation_target || socket.assigns.redirect_after_save
    {:noreply, navigate_to_pending_target(socket, target, socket.assigns.unsaved_changes_reason)}
  end

  def handle_event("show_move_modal", %{"uuid" => uuid}, socket) do
    %{hierarchy: hierarchy, active: active} = socket.assigns

    node = Hierarchy.find_in_hierarchy(hierarchy, uuid)

    modal_assigns = %{
      id: "move_#{uuid}",
      node: node,
      hierarchy: hierarchy,
      from_container: active,
      active: active
    }

    modal = fn assigns ->
      ~H"""
      <MoveModal.render {@modal_assigns} />
      """
    end

    {:noreply,
     show_modal(
       socket,
       modal,
       modal_assigns: modal_assigns
     )}
  end

  # Opens the picker with authorized sources and the existing curriculum preselected.
  def handle_event("show_add_materials_modal", _, socket) do
    %{
      hierarchy: hierarchy,
      available_sources: available_sources,
      pinned_project_publications: pinned_project_publications
    } = socket.assigns

    # identify preselected materials that already exist in this section
    preselected =
      Hierarchy.flatten_hierarchy(hierarchy)
      |> Enum.map(fn %{project_id: project_id, resource_id: resource_id} = _node ->
        pub = pinned_project_publications[project_id]
        {pub.id, resource_id}
      end)

    modal_assigns = %{
      id: "add_materials_modal",
      hierarchy: nil,
      active: nil,
      selection: [],
      # Maps each checked page/container's {publication_id, resource_id} to its
      # authorized source key: "project:<publication_id>" or "product:<template_id>".
      # Identifies the exact origin for Deep Link inheritance, distinguishing
      # templates that share a publication; also resolves the source type for telemetry.
      selection_source_keys: %{},
      preselected: preselected,
      publications: available_sources,
      selected_source: nil,
      selected_publication: nil,
      active_tab: :curriculum,
      pages_table_model_total_count: socket.assigns.pages_table_model_total_count,
      pages_table_model_params: socket.assigns.pages_table_model_params,
      pages_table_model: socket.assigns.pages_table_model,
      publications_table_model: socket.assigns.publications_table_model,
      publications_table_model_total_count: socket.assigns.publications_table_model_total_count,
      publications_table_model_params: socket.assigns.publications_table_model_params,
      error_message: nil
    }

    {:noreply, assign(socket, modal_assigns: modal_assigns, show_add_materials_modal: true)}
  end

  def handle_event("AddMaterialsModal.add", _, %{assigns: %{modal_assigns: nil}} = socket) do
    {:noreply, socket}
  end

  # Transfers checked materials and their exact source keys into Remix state.
  # Derives telemetry source types from those keys instead of keeping duplicate state.
  def handle_event("AddMaterialsModal.add", _, socket) do
    %{
      remix_state: state,
      modal_assigns: %{
        selection: selection,
        selection_source_keys: selection_source_keys
      }
    } = socket.assigns

    source_types =
      selection_source_keys
      |> Map.values()
      |> Enum.uniq()
      |> Enum.map(&Remix.source_by_key(state, &1).type)
      |> Enum.uniq()

    case Remix.add_materials_from_sources(state, selection, selection_source_keys) do
      {:ok, state} ->
        RemixTelemetry.add_materials(length(selection), source_types, :ok)

        {:noreply,
         assign(socket,
           hierarchy: state.hierarchy,
           active: state.active,
           pinned_project_publications: state.pinned_project_publications,
           has_unsaved_changes: true,
           remix_state: state,
           show_add_materials_modal: false,
           modal_assigns: nil
         )}

      {:error, :shared_project_resources} ->
        RemixTelemetry.add_materials(length(selection), source_types, :shared_project_resources)

        {:noreply,
         put_add_materials_error(
           socket,
           "Materials from this course cannot be added because this source course shares resources with the base course or another course already added. Choose a different source course, then try again."
         )}

      {:error, :selected_projects_share_resources} ->
        RemixTelemetry.add_materials(
          length(selection),
          source_types,
          :selected_projects_share_resources
        )

        {:noreply,
         put_add_materials_error(
           socket,
           "Materials from these courses cannot be added together because the selected source courses share resources. Select materials from one source course at a time, then try again."
         )}

      {:error, :unavailable_publication} ->
        RemixTelemetry.add_materials(length(selection), source_types, :unavailable_publication)

        {:noreply,
         put_add_materials_error(
           socket,
           "Selected materials are no longer available. Close this dialog, reopen Add Materials, and try again."
         )}
    end
  end

  def handle_event("AddMaterialsModal.dismiss_error", _, socket) do
    {:noreply,
     assign(socket, modal_assigns: clear_add_materials_error(socket.assigns.modal_assigns))}
  end

  def handle_event("close_add_materials_modal", _, socket) do
    {:noreply, assign(socket, show_add_materials_modal: false, modal_assigns: nil)}
  end

  def handle_event("HierarchyPicker.select_publication", %{"key" => source_key}, socket) do
    %{modal_assigns: modal_assigns} = socket.assigns
    state = socket.assigns.remix_state

    with {:ok, source, hierarchy} <- Remix.source_hierarchy(source_key, state),
         {:ok, {total_count, pages}} <-
           Remix.source_pages(source_key, state, source_page_params(modal_assigns)) do
      modal_assigns =
        modal_assigns
        |> Map.merge(%{
          hierarchy: hierarchy,
          active: hierarchy,
          selected_source: source,
          selected_publication: Remix.publication_by_id(state, source.publication_id),
          pages_table_model:
            Map.put(modal_assigns.pages_table_model, :rows, transform_section_pages(pages)),
          pages_table_model_total_count: total_count,
          error_message: nil
        })
        |> Map.put(:exclude_resource_ids, preselected_resource_ids(modal_assigns.preselected))

      RemixTelemetry.source_selected(source.type)
      {:noreply, assign(socket, modal_assigns: modal_assigns)}
    else
      {:error, _} ->
        {:noreply,
         put_add_materials_error(
           socket,
           "This source is no longer available. Close this dialog, reopen Add Materials, and try again."
         )}
    end
  end

  def handle_event("HierarchyPicker.clear_publication", _, socket) do
    %{modal_assigns: modal_assigns} = socket.assigns

    modal_assigns = %{
      modal_assigns
      | hierarchy: nil,
        active: nil,
        selected_source: nil,
        selected_publication: nil,
        error_message: nil
    }

    {:noreply, assign(socket, modal_assigns: modal_assigns)}
  end

  def handle_event("HierarchyPicker.update_active", %{"uuid" => uuid}, socket) do
    %{modal_assigns: %{hierarchy: hierarchy} = modal_assigns} = socket.assigns

    active = Hierarchy.find_in_hierarchy(hierarchy, uuid)

    modal_assigns =
      modal_assigns
      |> Map.put(:active, active)
      |> Map.put(:error_message, nil)

    {:noreply, assign(socket, modal_assigns: modal_assigns)}
  end

  def handle_event(
        "HierarchyPicker.select",
        %{"uuid" => uuid},
        %{assigns: %{modal_assigns: %{active_tab: :all_pages}}} = socket
      ) do
    %{
      modal_assigns:
        %{
          selection: selection,
          pages_table_model: pages_table_model,
          selected_source: source
        } = modal_assigns
    } = socket.assigns

    item = Enum.find(pages_table_model.rows, &(&1.uuid == uuid))

    update_selection(socket, modal_assigns, selection, source, item)
  end

  def handle_event(
        "HierarchyPicker.select",
        %{"uuid" => uuid},
        socket
      ) do
    %{
      modal_assigns:
        %{
          selection: selection,
          hierarchy: hierarchy,
          selected_source: source
        } = modal_assigns
    } = socket.assigns

    item = Hierarchy.find_in_hierarchy(hierarchy, uuid)

    update_selection(socket, modal_assigns, selection, source, item)
  end

  def handle_event("HierarchyPicker.update_hierarchy_tab", %{"tab_name" => tab_name}, socket) do
    %{modal_assigns: modal_assigns} = socket.assigns

    case hierarchy_tab(tab_name) do
      {:ok, active_tab} ->
        modal_assigns =
          modal_assigns
          |> Map.put(:active_tab, active_tab)
          |> clear_add_materials_error()

        {:noreply, assign(socket, modal_assigns: modal_assigns)}

      :error ->
        {:noreply, socket}
    end
  end

  def handle_event("HierarchyPicker.pages_text_search", %{"text_search" => text_search}, socket) do
    %{modal_assigns: modal_assigns} = socket.assigns

    params =
      modal_assigns.pages_table_model_params
      |> Map.put(:text_search, text_search)
      |> Map.put(:exclude_resource_ids, modal_assigns.exclude_resource_ids)

    refresh_source_pages(socket, modal_assigns, params)
  end

  def handle_event(
        "HierarchyPicker.publications_text_search",
        %{"text_search" => text_search},
        socket
      ) do
    %{modal_assigns: modal_assigns} = socket.assigns
    publications = modal_assigns.publications

    params =
      modal_assigns.publications_table_model_params
      |> Map.put(:text_filter, text_search)

    {total_count, publications} = maybe_filter_publications(publications, params)

    modal_assigns =
      Map.merge(modal_assigns, %{
        publications_table_model_params: params,
        publications_table_model_total_count: total_count,
        publications_table_model:
          modal_assigns.publications_table_model
          |> Map.put(:rows, publications)
      })

    {:noreply, assign(socket, modal_assigns: modal_assigns)}
  end

  def handle_event("HierarchyPicker.pages_sort", %{"sort_by" => sort_by}, socket) do
    %{modal_assigns: modal_assigns} = socket.assigns

    case page_sort_by(sort_by) do
      {:ok, sort_by} ->
        pages_table_model =
          SortableTableModel.update_sort_params(modal_assigns.pages_table_model, sort_by)

        params =
          modal_assigns.pages_table_model_params
          |> Map.put(:sort_order, pages_table_model.sort_order)
          |> Map.put(:sort_by, sort_by)
          |> Map.put(:exclude_resource_ids, modal_assigns.exclude_resource_ids)

        modal_assigns = %{modal_assigns | pages_table_model: pages_table_model}

        refresh_source_pages(socket, modal_assigns, params)

      :error ->
        {:noreply, socket}
    end
  end

  def handle_event(
        "HierarchyPicker.pages_page_change",
        %{"limit" => limit, "offset" => offset},
        socket
      ) do
    %{modal_assigns: modal_assigns} = socket.assigns

    with {:ok, limit} <- parse_page_param(limit, @max_page_limit),
         {:ok, offset} <- parse_page_param(offset, @max_page_offset) do
      params =
        modal_assigns.pages_table_model_params
        |> Map.put(:limit, limit)
        |> Map.put(:offset, offset)
        |> Map.put(:exclude_resource_ids, modal_assigns.exclude_resource_ids)

      modal_assigns = %{
        modal_assigns
        | pages_table_model:
            SortableTableModel.update_from_params(modal_assigns.pages_table_model, params)
      }

      refresh_source_pages(socket, modal_assigns, params)
    else
      :error -> {:noreply, socket}
    end
  end

  def handle_event(
        "HierarchyPicker.publications_page_change",
        %{"limit" => limit, "offset" => offset},
        socket
      ) do
    %{modal_assigns: modal_assigns} = socket.assigns
    publications = modal_assigns.publications

    with {:ok, limit} <- parse_page_param(limit, @max_page_limit),
         {:ok, offset} <- parse_page_param(offset, @max_page_offset) do
      params =
        modal_assigns.publications_table_model_params
        |> Map.put(:limit, limit)
        |> Map.put(:offset, offset)

      {total_count, publications} = maybe_filter_publications(publications, params)

      modal_assigns =
        Map.merge(modal_assigns, %{
          publications_table_model_params: params,
          publications_table_model_total_count: total_count,
          publications_table_model:
            modal_assigns.publications_table_model
            |> SortableTableModel.update_from_params(params)
            |> Map.put(:rows, publications)
        })

      {:noreply, assign(socket, modal_assigns: modal_assigns)}
    else
      :error -> {:noreply, socket}
    end
  end

  def handle_event(
        "MoveModal.move_item",
        %{"uuid" => uuid, "to_uuid" => to_uuid},
        socket
      ) do
    %{remix_state: state} = socket.assigns

    {:ok, state} = Remix.move(state, uuid, to_uuid)

    {:noreply,
     socket
     |> assign(
       hierarchy: state.hierarchy,
       active: state.active,
       has_unsaved_changes: true,
       remix_state: state
     )
     |> hide_modal(modal_assigns: nil)}
  end

  def handle_event("MoveModal.cancel", _, socket) do
    {:noreply, hide_modal(socket, modal_assigns: nil)}
  end

  def handle_event("show_remove_modal", %{"uuid" => uuid}, socket) do
    %{hierarchy: hierarchy} = socket.assigns

    node = Hierarchy.find_in_hierarchy(hierarchy, uuid)

    modal_assigns = %{
      id: "remove_#{uuid}",
      node: node
    }

    modal = fn assigns ->
      ~H"""
      <RemoveModal.render {@modal_assigns} />
      """
    end

    {:noreply,
     show_modal(
       socket,
       modal,
       modal_assigns: modal_assigns
     )}
  end

  def handle_event("RemoveModal.remove", %{"uuid" => uuid}, socket) do
    %{remix_state: state} = socket.assigns

    {:ok, state} = Remix.remove(state, uuid)

    {:noreply,
     socket
     |> assign(
       hierarchy: state.hierarchy,
       active: state.active,
       has_unsaved_changes: true,
       remix_state: state
     )
     |> hide_modal(modal_assigns: nil)}
  end

  def handle_event("RemoveModal.cancel", _, socket) do
    {:noreply, hide_modal(socket, modal_assigns: nil)}
  end

  def handle_event("show_hide_resource_modal", %{"uuid" => uuid}, socket) do
    %{hierarchy: hierarchy} = socket.assigns

    node = Hierarchy.find_in_hierarchy(hierarchy, uuid)

    modal_assigns = %{
      id: "hide_#{uuid}",
      node: node
    }

    modal = fn assigns ->
      ~H"""
      <HideResourceModal.render {@modal_assigns} />
      """
    end

    {:noreply,
     show_modal(
       socket,
       modal,
       modal_assigns: modal_assigns
     )}
  end

  def handle_event("HideResourceModal.toggle", %{"uuid" => uuid}, socket) do
    %{remix_state: state} = socket.assigns

    {:ok, state} = Remix.toggle_hidden(state, uuid)

    {:noreply,
     socket
     |> assign(
       hierarchy: state.hierarchy,
       active: state.active,
       has_unsaved_changes: true,
       remix_state: state
     )
     |> hide_modal(modal_assigns: nil)}
  end

  def handle_event("HideResourceModal.cancel", _, socket) do
    {:noreply, hide_modal(socket, modal_assigns: nil)}
  end

  @impl Phoenix.LiveView
  def handle_event(event, params, socket) do
    # Catch-all for UI-only events from functional components
    # that don't need handling (like dropdown toggles)
    Logger.warning("Unhandled event in RemixSectionLive: #{inspect(event)}, #{inspect(params)}")
    {:noreply, socket}
  end

  defp maybe_filter_publications(publications, params) do
    filtered_publications =
      case params[:text_filter] do
        "" ->
          publications

        text_filter ->
          Enum.filter(
            publications,
            &(&1.title
              |> String.downcase()
              |> String.contains?(String.downcase(text_filter)))
          )
      end

    total_count = length(filtered_publications)
    publications = Enum.slice(filtered_publications, params[:offset], params[:limit])

    {total_count, publications}
  end

  defp xor(list, item) do
    if item in list do
      Enum.filter(list, fn i -> i != item end)
    else
      [item | list]
    end
  end

  ## used by add container button, disabled for now
  # defp new_container_name(%HierarchyNode{numbering: numbering} = _active) do
  #   Numbering.container_type_label(%Numbering{numbering | level: numbering.level + 1})
  # end

  defp render_breadcrumb(%{hierarchy: hierarchy, active: active} = assigns) do
    assigns = assign(assigns, :breadcrumbs, Breadcrumb.breadcrumb_trail_to(hierarchy, active))
    assigns = assign(assigns, :arrow_disabled, Enum.count(assigns.breadcrumbs) == 1)

    ~H"""
    <div class="breadcrumb custom-breadcrumb p-1 px-2">
      <button
        disabled={@arrow_disabled}
        id="curriculum-back"
        class="btn btn-sm btn-link"
        phx-click="set_active"
        phx-value-uuid={previous_uuid(@breadcrumbs)}
      >
        <i class="fas fa-arrow-left"></i>
      </button>

      <%= for {breadcrumb, index} <- Enum.with_index(@breadcrumbs) do %>
        {render_breadcrumb_item(
          assign(
            assigns,
            breadcrumb: breadcrumb,
            show_short: length(@breadcrumbs) > 3,
            is_last: length(@breadcrumbs) - 1 == index
          )
        )}
      <% end %>
    </div>
    """
  end

  defp render_breadcrumb_item(%{is_last: is_last} = assigns) do
    assigns =
      assigns
      |> assign(
        :maybe_disabled,
        if is_last do
          [disabled: true]
        else
          []
        end
      )

    ~H"""
    <button
      class="breadcrumb-item btn btn-xs btn-link pl-0 pr-8"
      {@maybe_disabled}
      phx-click="set_active"
      phx-value-uuid={@breadcrumb.slug}
    >
      {get_title(@breadcrumb, @show_short)}
    </button>
    """
  end

  defp get_title(breadcrumb, true = _show_short), do: breadcrumb.short_title
  defp get_title(breadcrumb, false = _show_short), do: breadcrumb.full_title

  defp previous_uuid(breadcrumbs) do
    previous = Enum.at(breadcrumbs, length(breadcrumbs) - 2)
    previous.slug
  end

  defp filter_items(children, dragging) do
    children
    |> Enum.with_index()
    |> Enum.filter(fn {c, _i} -> c.uuid != dragging end)
  end

  defp transform_section_pages(section_pages) do
    section_pages
    |> Enum.map(fn rev ->
      %HierarchyNode{
        uuid: UUID.uuid4(),
        resource_id: rev.resource_id,
        project_id: Map.get(rev, :project_id),
        revision: rev
      }
    end)
  end

  defp preselected_resource_ids(preselected), do: Enum.map(preselected, &elem(&1, 1))

  defp source_page_params(modal_assigns) do
    modal_assigns.pages_table_model_params
    |> Map.put(:exclude_resource_ids, preselected_resource_ids(modal_assigns.preselected))
  end

  # Toggles a material selection (a page/container checked in Add Materials) and
  # its authorized source key together. The key distinguishes templates sharing
  # a publication so later Deep Link inheritance uses the actual chosen template.
  defp update_selection(socket, modal_assigns, selection, source, item) do
    case Remix.selection_tuple(source, item) do
      {:ok, tuple} ->
        selection_source_keys =
          if tuple in selection do
            Map.delete(modal_assigns.selection_source_keys, tuple)
          else
            Map.put(modal_assigns.selection_source_keys, tuple, source.key)
          end

        modal_assigns = %{
          modal_assigns
          | selection: xor(selection, tuple),
            selection_source_keys: selection_source_keys,
            error_message: nil
        }

        {:noreply, assign(socket, modal_assigns: modal_assigns)}

      {:error, :unavailable_publication} ->
        {:noreply,
         put_add_materials_error(
           socket,
           "Selected materials are no longer available. Close this dialog, reopen Add Materials, and try again."
         )}
    end
  end

  defp refresh_source_pages(socket, modal_assigns, params) do
    case Remix.source_pages(modal_assigns.selected_source.key, socket.assigns.remix_state, params) do
      {:ok, {total_count, pages}} ->
        modal_assigns =
          Map.merge(modal_assigns, %{
            pages_table_model:
              Map.put(modal_assigns.pages_table_model, :rows, transform_section_pages(pages)),
            pages_table_model_total_count: total_count,
            pages_table_model_params: params
          })

        {:noreply, assign(socket, modal_assigns: modal_assigns)}

      {:error, :unavailable_source} ->
        {:noreply,
         put_add_materials_error(
           socket,
           "This source is no longer available. Close this dialog, reopen Add Materials, and try again."
         )}
    end
  end

  defp put_add_materials_error(socket, message) do
    assign(socket,
      modal_assigns:
        socket.assigns.modal_assigns
        |> Map.put(:error_message, message)
    )
  end

  defp clear_add_materials_error(nil), do: nil

  defp clear_add_materials_error(modal_assigns) do
    Map.put(modal_assigns, :error_message, nil)
  end

  defp hierarchy_tab("curriculum"), do: {:ok, :curriculum}
  defp hierarchy_tab("all_pages"), do: {:ok, :all_pages}
  defp hierarchy_tab(_), do: :error

  defp page_sort_by("title"), do: {:ok, :title}
  defp page_sort_by("graded"), do: {:ok, :graded}
  defp page_sort_by("updated_at"), do: {:ok, :updated_at}
  defp page_sort_by("publication_date"), do: {:ok, :publication_date}
  defp page_sort_by(_), do: :error

  defp parse_page_param(value, max) when is_binary(value) and byte_size(value) <= 5 do
    case Integer.parse(value) do
      {parsed, ""} when parsed >= 0 and parsed <= max -> {:ok, parsed}
      _ -> :error
    end
  end

  defp parse_page_param(_, _), do: :error

  defp valid_internal_path?(target) when is_binary(target) do
    uri = URI.parse(target)
    is_nil(uri.scheme) and is_nil(uri.host) and String.starts_with?(target, "/")
  end

  defp valid_internal_path?(_), do: false

  defp navigate_to_pending_target(socket, target, :instructor_view) do
    push_navigate(socket, to: target)
  end

  defp navigate_to_pending_target(socket, target, _reason) do
    redirect(socket, to: target)
  end

  defp unsaved_changes_reason("instructor_view"), do: :instructor_view
  defp unsaved_changes_reason(_reason), do: :navigation

  defp current_path(url) do
    %{path: path, query: query} = URI.parse(url)

    case query do
      nil -> path
      "" -> path
      query -> "#{path}?#{query}"
    end
  end

  defp is_product?(%{assigns: %{live_action: :product_remix}} = _socket), do: true
  defp is_product?(_), do: false

  defp container_type_label(active) do
    %Oli.Resources.Numbering{} = numbering = active.numbering
    Oli.Resources.Numbering.container_type_label(%{numbering | level: numbering.level + 1})
  end

  defp reload_remix_state(section, _socket) do
    Remix.init_open_and_free(section)
  end

  defp open_options_modal(socket, uuid, submit_label) do
    node = Hierarchy.find_in_hierarchy(socket.assigns.hierarchy, uuid)

    if editable_blueprint_container?(node) do
      revision = normalize_options_revision(node)

      options_modal_assigns = %{
        id: "options_#{uuid}",
        title: "Container Options",
        revision_uuid: uuid,
        revision: revision,
        submit_label: submit_label,
        form: revision |> Resources.change_revision() |> Phoenix.Component.to_form()
      }

      assign(socket, options_modal_assigns: options_modal_assigns)
      |> push_event("js-exec", %{
        to: "#options-modal-assigns-trigger",
        attr: "data-show_modal"
      })
    else
      socket
    end
  end

  defp editable_blueprint_container?(%HierarchyNode{revision: revision}) do
    is_container?(revision) and revision.resource_scope == :blueprint
  end

  defp editable_blueprint_container?(_), do: false

  defp normalize_options_revision(%HierarchyNode{revision: %Revision{} = revision}), do: revision

  defp normalize_options_revision(%HierarchyNode{revision: revision}) when is_map(revision) do
    struct(
      Revision,
      Map.take(revision, [
        :id,
        :author_id,
        :resource_id,
        :resource_type_id,
        :resource_scope,
        :slug,
        :title,
        :deleted,
        :intro_content,
        :intro_video,
        :poster_image
      ])
    )
  end
end
