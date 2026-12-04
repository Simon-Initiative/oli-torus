defmodule OliWeb.CollaborationLive.CollabSpaceConfigView do
  alias Oli.Rendering.Group
  use OliWeb, :live_view

  alias Oli.Auditing.Context
  alias Oli.Authoring.Audited, as: AuthoringAudited
  alias Oli.Authoring.Course
  alias Oli.Delivery.Sections
  alias Oli.Delivery.Sections.Audited, as: SectionsAudited
  alias Oli.Publishing.{AuthoringResolver, DeliveryResolver}
  alias Oli.Resources
  alias Oli.Resources.Collaboration
  alias Oli.Resources.Collaboration.CollabSpaceConfig
  alias Oli.Delivery.Sections.SectionResource
  alias OliWeb.CollaborationLive.CollabSpaceView
  alias OliWeb.Common.Properties.{Group}
  alias Phoenix.PubSub
  alias OliWeb.Components.Modal
  alias Phoenix.LiveView.JS

  # The signed-in accounts, so changes are recorded as the account that made them.
  on_mount {OliWeb.UserAuth, :mount_current_user}
  on_mount {OliWeb.AuthorAuth, :mount_current_author}

  def mount(
        _params,
        %{
          "collab_space_config" => collab_space_config,
          "resource_slug" => page_slug
        } = session,
        socket
      ) do
    is_delivery = Map.get(session, "is_delivery", false)
    page_resource = Resources.get_resource_from_slug(page_slug)

    slug =
      if is_delivery, do: Map.get(session, "section_slug"), else: Map.get(session, "project_slug")

    {page_revision, changeset, parent_entity, topic} =
      if is_delivery do
        section = Sections.get_section_by_slug(slug)

        topic = CollabSpaceView.channels_topic(slug, page_resource.id)
        PubSub.subscribe(Oli.PubSub, topic)

        section_resource = Sections.get_section_resource(section.id, page_resource.id)

        {
          DeliveryResolver.from_revision_slug(slug, page_slug),
          SectionResource.changeset(section_resource, %{
            collab_space_config: from_struct(collab_space_config)
          }),
          section,
          topic
        }
      else
        page_revision = AuthoringResolver.from_revision_slug(slug, page_slug)

        {
          page_revision,
          Resources.change_revision(page_revision, %{
            collab_space_config: from_struct(collab_space_config)
          }),
          Course.get_project_by_slug(slug),
          ""
        }
      end

    {collab_space_pages_count, pages_count} =
      get_collab_space_pages_count(is_delivery, slug)

    {:ok,
     assign(socket,
       is_delivery: is_delivery,
       user_id: Map.get(session, "current_user_id"),
       collab_space_config: collab_space_config,
       collab_space_status: get_status(collab_space_config),
       form: to_form(changeset),
       page_revision: page_revision,
       page_resource: page_resource,
       parent_entity: parent_entity,
       pages_count: pages_count,
       collab_space_pages_count: collab_space_pages_count,
       topic: topic,
       is_overview_render: Map.get(session, "is_overview_render"),
       slug: slug
     )}
  end

  def render(%{is_overview_render: true} = assigns) do
    ~H"""
    <.notes_modals form={@form} />

    <Group.render
      label="Notes"
      description="Enable students to annotate content for saving and sharing within the class community."
    >
      <section>
        <div class="inline-flex py-2 mb-2 border-b dark:border-gray-700">
          <span>Enable Notes for all pages in the course</span>
          <.toggle_switch
            id="toggle_notes_switch"
            class="ml-4"
            role="collab_space_toggle_all_pages"
            checked={@collab_space_pages_count > 0}
            on_toggle={
              if @collab_space_pages_count > 0 do
                Modal.show_modal("disable_collab_space_modal")
              else
                Modal.show_modal("enable_collab_space_modal")
              end
            }
          />
        </div>
        <div role="collab_space_page_summary">
          {~s{#{if @pages_count == @collab_space_pages_count, do: "All"} #{@collab_space_pages_count} #{Gettext.ngettext(OliWeb.Gettext, "page currently has", "pages currently have", @collab_space_pages_count)}}} Notes enabled.
        </div>
      </section>
    </Group.render>
    <Group.render label="Course Discussions" description="Give students a course discussion board.">
      <section>
        <div class="inline-flex py-2 mb-2 border-b dark:border-gray-700">
          <span>Enable Course Discussions</span>
          <.toggle_switch
            id="toggle_discussions_switch"
            class="ml-4"
            checked={@collab_space_status == :enabled}
            on_toggle="toggle_discussions"
          />
        </div>

        <.form id="collab_space_config_form" class="w-full" for={@form} phx-change="save">
          <.inputs_for :let={cs} field={@form[:collab_space_config]}>
            <.input type="hidden" field={cs[:status]} />

            <.input type="hidden" field={cs[:threaded]} />
            <.input type="hidden" field={cs[:show_full_history]} />
            <.input type="hidden" field={cs[:participation_min_replies]} value={0} />
            <.input type="hidden" field={cs[:participation_min_posts]} value={0} />

            <.input
              type="checkbox"
              field={cs[:auto_accept]}
              class="disabled:bg-primary-200 disabled:hover:bg-primary-200 dark:disabled:bg-primary-800 dark:disabled:hover:bg-primary-800"
              label="Allow posts to be visible without approval"
              disabled={@collab_space_status == :disabled}
            />
            <.input
              type="checkbox"
              field={cs[:anonymous_posting]}
              class="disabled:bg-primary-200 disabled:hover:bg-primary-200 dark:disabled:bg-primary-800 dark:disabled:hover:bg-primary-800"
              label="Allow anonymous posts"
              disabled={@collab_space_status == :disabled}
            />
          </.inputs_for>
        </.form>
      </section>
    </Group.render>
    """
  end

  # page-level notes configuration
  def render(assigns) do
    ~H"""
    <.notes_modals form={@form} />

    <div class="collab-space-config border rounded-lg p-6">
      <div class="flex flex-col md:flex-row md:items-center card-body justify-between">
        <div class="flex flex-col justify-start md:flex-row md:items-center gap-2">
          <%= unless @is_overview_render do %>
            <h3 class="card-title">Notes</h3>
          <% end %>
          <div>
            <span class="bg-delivery-primary-200 badge badge-info">
              {humanize(@collab_space_status)}
            </span>
          </div>
        </div>

        <div class="mt-4 md:mt-0">
          <.action_buttons status={@collab_space_status} />
        </div>
      </div>
      <%= if  @collab_space_status == :enabled do %>
        <div class="card-footer bg-transparent flex mt-8">
          <.form id="collab_space_config_form" for={@form} phx-change="save">
            <.collab_space_form_content form={@form} id_prefix="main_" />
          </.form>
        </div>
      <% end %>
    </div>
    """
  end

  attr(:status, :atom)

  def action_buttons(%{status: :disabled} = assigns) do
    ~H"""
    <button class="torus-button primary" phx-click="enable">Enable</button>
    """
  end

  def action_buttons(%{status: :enabled} = assigns) do
    ~H"""
    <button class="torus-button outline" phx-click="archive">Archive</button>
    <button class="torus-button secondary" phx-click="disable">Disable</button>
    """
  end

  def action_buttons(assigns) do
    ~H"""
    <button class="torus-button primary border outline" phx-click="enable">Enable</button>
    <button class="torus-button secondary" phx-click="disable">Disable</button>
    """
  end

  attr :form, :map, required: true

  def notes_modals(assigns) do
    ~H"""
    <Modal.modal
      id="enable_collab_space_modal"
      class="!w-auto"
      on_confirm={
        JS.dispatch("click", to: "#enable_collab_submit_button")
        |> Modal.hide_modal("enable_collab_space_modal")
      }
    >
      Are you sure you want to <strong>enable</strong>
      Notes for all pages in the course?
      <br />The following configuration will be bulk-applied to all pages:
      <.form class="w-full" for={@form} phx-submit="enable_all_page_collab_spaces">
        <.collab_space_form_content form={@form} id_prefix="modal_" />
        <button id="enable_collab_submit_button" class="hidden" type="submit" />
      </.form>

      <:confirm>OK</:confirm>
      <:cancel>Cancel</:cancel>
    </Modal.modal>

    <Modal.modal
      id="disable_collab_space_modal"
      class="!w-auto"
      on_confirm={
        JS.push("disable_all_page_collab_spaces") |> Modal.hide_modal("disable_collab_space_modal")
      }
    >
      Are you sure you want to <strong>disable</strong>
      Notes for all pages in the course?
      <:confirm>OK</:confirm>
      <:cancel>Cancel</:cancel>
    </Modal.modal>
    """
  end

  attr :form, :map
  attr :id_prefix, :string, default: ""

  def collab_space_form_content(assigns) do
    ~H"""
    <.inputs_for :let={cs} field={@form[:collab_space_config]}>
      <.input type="hidden" field={cs[:status]} id={@id_prefix <> "status"} />

      <.input type="hidden" field={cs[:threaded]} id={@id_prefix <> "threaded"} />
      <.input type="hidden" field={cs[:show_full_history]} id={@id_prefix <> "show_full_history"} />
      <.input
        type="hidden"
        field={cs[:participation_min_replies]}
        value={0}
        id={@id_prefix <> "participation_min_replies"}
      />
      <.input
        type="hidden"
        field={cs[:participation_min_posts]}
        value={0}
        id={@id_prefix <> "participation_min_posts"}
      />

      <div class="form-check mt-1">
        <.input
          type="checkbox"
          field={cs[:auto_accept]}
          class="form-check-input"
          label="Allow posts to be visible without approval"
          id={@id_prefix <> "auto_accept"}
        />
      </div>

      <div class="form-check mt-1">
        <.input
          type="checkbox"
          field={cs[:anonymous_posting]}
          class="form-check-input"
          label="Allow anonymous posts"
          id={@id_prefix <> "anonymous_posting"}
        />
      </div>
    </.inputs_for>
    """
  end

  def handle_event("save", %{"section_resource" => %{"collab_space_config" => attrs}}, socket) do
    upsert_collab_space(socket.assigns.is_delivery, "updated", attrs, socket)
  end

  def handle_event("save", %{"revision" => %{"collab_space_config" => attrs}}, socket) do
    upsert_collab_space(socket.assigns.is_delivery, "updated", attrs, socket)
  end

  def handle_event("enable", _params, socket) do
    upsert_collab_space(
      socket.assigns.is_delivery,
      "enabled",
      Map.merge(from_struct(socket.assigns.collab_space_config), %{status: :enabled}),
      socket
    )
  end

  def handle_event("disable", _params, socket) do
    upsert_collab_space(
      socket.assigns.is_delivery,
      "disabled",
      Map.merge(from_struct(socket.assigns.collab_space_config), %{status: :disabled}),
      socket
    )
  end

  def handle_event("archive", _params, socket) do
    upsert_collab_space(
      socket.assigns.is_delivery,
      "archived",
      Map.merge(from_struct(socket.assigns.collab_space_config), %{status: :archived}),
      socket
    )
  end

  def handle_event("toggle_discussions", _params, socket) do
    case socket.assigns.collab_space_status == :enabled do
      true ->
        upsert_collab_space(
          socket.assigns.is_delivery,
          "disabled",
          Map.merge(from_struct(socket.assigns.collab_space_config), %{status: :disabled}),
          socket
        )

      false ->
        upsert_collab_space(
          socket.assigns.is_delivery,
          "enabled",
          Map.merge(from_struct(socket.assigns.collab_space_config), %{status: :enabled}),
          socket
        )
    end
  end

  def handle_event("disable_all_page_collab_spaces", _params, socket) do
    set_all_page_collab_spaces(socket, :disabled)
  end

  def handle_event(
        "enable_all_page_collab_spaces",
        %{"section_resource" => %{"collab_space_config" => collab_space_config}},
        socket
      ) do
    set_all_page_collab_spaces(socket, enabled_config(collab_space_config))
  end

  def handle_event(
        "enable_all_page_collab_spaces",
        %{"revision" => %{"collab_space_config" => collab_space_config}},
        socket
      ) do
    set_all_page_collab_spaces(socket, enabled_config(collab_space_config))
  end

  defp enabled_config(collab_space_config) do
    %CollabSpaceConfig{
      status: :enabled,
      threaded: Oli.Utils.string_to_boolean(collab_space_config["threaded"]),
      auto_accept: Oli.Utils.string_to_boolean(collab_space_config["auto_accept"]),
      show_full_history: Oli.Utils.string_to_boolean(collab_space_config["show_full_history"]),
      anonymous_posting: Oli.Utils.string_to_boolean(collab_space_config["anonymous_posting"]),
      participation_min_replies:
        String.to_integer(collab_space_config["participation_min_replies"]),
      participation_min_posts: String.to_integer(collab_space_config["participation_min_posts"])
    }
  end

  # Only the project overview renders the toggle for every page; a section turns notes on or off
  # for every page from `OliWeb.Live.Components.Sections.NotesComponent`.
  defp set_all_page_collab_spaces(%{assigns: %{is_delivery: true}} = socket, _config),
    do: {:noreply, socket}

  defp set_all_page_collab_spaces(socket, config) do
    result =
      AuthoringAudited.set_project_discussions(
        audit_context(socket),
        socket.assigns.parent_entity,
        config
      )

    case {result, config} do
      {{:ok, _count}, :disabled} ->
        {:noreply, assign(socket, collab_space_pages_count: 0)}

      {{:ok, count}, _config} ->
        {:noreply, assign(socket, collab_space_pages_count: count)}

      {{:error, _reason}, _config} ->
        {:noreply, put_flash(socket, :error, "Notes couldn't be updated.")}
    end
  end

  # Delivery pages are configured by instructors (users) or admins (authors); project pages
  # by authors. An admin is recorded as the admin author, not as the section's hidden
  # instructor that admin delivery requests sign in as, as `OliWeb.Sections.Mount` does.
  defp audit_context(socket) do
    actor =
      case {socket.assigns.is_delivery, socket.assigns[:current_author]} do
        {false, author} -> author
        {true, author} -> delivery_actor(socket.assigns[:current_user], author)
      end

    Context.for_actor(actor, source: :ui)
  end

  defp delivery_actor(user, author) do
    case Oli.Accounts.at_least_content_admin?(author) do
      true -> author
      false -> user || author
    end
  end

  # first argument is a flag that specifies whether it is delivery or not, to accordingly
  # update the revision or the section_resource configuration
  defp upsert_collab_space(true, action, attrs, socket) do
    socket = clear_flash(socket)

    case SectionsAudited.update_page_discussions(
           audit_context(socket),
           socket.assigns.parent_entity,
           socket.assigns.page_resource.id,
           attrs
         ) do
      {:ok, %{section: section, section_resource: section_resource}} ->
        socket = put_flash(socket, :info, "Notes successfully #{action}.")
        collab_space_config = section_resource.collab_space_config

        PubSub.broadcast(
          Oli.PubSub,
          socket.assigns.topic,
          {:updated_collab_space_config, collab_space_config}
        )

        {:noreply,
         assign(socket,
           form: to_form(SectionResource.changeset(section_resource, %{})),
           collab_space_status: get_status(collab_space_config),
           collab_space_config: collab_space_config,
           parent_entity: section
         )}

      {:error, _} ->
        socket = put_flash(socket, :error, "Notes couldn't be #{action}.")
        {:noreply, socket}
    end
  end

  defp upsert_collab_space(_, action, attrs, socket) do
    socket = clear_flash(socket)

    case AuthoringAudited.update_project_page_discussions(
           audit_context(socket),
           socket.assigns.parent_entity,
           socket.assigns.page_revision.slug,
           attrs,
           socket.assigns.current_author
         ) do
      {:ok, %{next_page_revision: next_page_revision}} ->
        socket = put_flash(socket, :info, "Notes successfully #{action}.")
        collab_space_config = next_page_revision.collab_space_config

        {:noreply,
         assign(socket,
           page_revision: next_page_revision,
           form: to_form(Resources.change_revision(next_page_revision)),
           collab_space_status: get_status(collab_space_config),
           collab_space_config: collab_space_config
         )}

      {:error, _} ->
        socket = put_flash(socket, :error, "Notes couldn't be #{action}.")
        {:noreply, socket}
    end
  end

  defp get_status(nil), do: :disabled
  defp get_status(%CollabSpaceConfig{status: status}), do: status

  _docp = """
  Calculates the number of pages that have collaborative spaces enabled and
  the total number of pages, for authoring and instructor Overview page.
  """

  defp get_collab_space_pages_count(false, project_slug) do
    Collaboration.count_collab_spaces_enabled_in_pages_for_project(project_slug)
  end

  defp get_collab_space_pages_count(true, section_slug) do
    Collaboration.count_collab_spaces_enabled_in_pages_for_section(section_slug)
  end

  defp from_struct(nil), do: %{}
  defp from_struct(collab_space), do: Map.from_struct(collab_space)

  def handle_info(_, socket), do: {:noreply, socket}
end
