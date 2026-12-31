defmodule OliWeb.Workspaces.CourseAuthor.CreateJobLive do
  use OliWeb, :live_view

  import OliWeb.Common.Params
  import OliWeb.DelegatedEvents

  alias Oli.Accounts
  alias Oli.Delivery.Sections.{Browse, BrowseOptions, Section}
  alias Oli.Analytics.Datasets
  alias Oli.Analytics.Datasets.{JobShortcuts, Settings}
  alias OliWeb.Common.{PagedTable}
  alias OliWeb.Common.Table.SortableTableModel
  alias OliWeb.Workspaces.CourseAuthor.Datasets.CreationTableModel
  alias Oli.Repo.{Paging, Sorting}
  alias OliWeb.Workspaces.CourseAuthor.Datasets.Common

  @limit 25
  @default_options %BrowseOptions{
    institution_id: nil,
    blueprint_id: nil,
    project_id: nil,
    text_search: "",
    active_today: false,
    filter_status: nil,
    filter_type: nil
  }

  @impl Phoenix.LiveView
  def mount(_params, _session, socket) do
    %{ctx: ctx, project: project, current_author: author} = socket.assigns

    options = %{@default_options | project_id: project.id}

    sections =
      Browse.browse_sections(
        %Paging{offset: 0, limit: @limit},
        %Sorting{direction: :asc, field: :title},
        options
      )

    total_count = determine_total(sections)
    {:ok, table_model} = CreationTableModel.new(ctx, sections)

    is_admin? = Accounts.at_least_content_admin?(author)
    has_active_job? = Datasets.has_active_job?(author.id, project.id)
    can_create_job? = is_admin? or not has_active_job?

    {:ok,
     assign(socket,
       all_disabled: not Settings.enabled?(),
       max_selected: Datasets.author_section_limit(),
       author: author,
       job_type: :datashop,
       shortcut: JobShortcuts.get(:datashop),
       can_create_job?: can_create_job?,
       required_survey_ids: [],
       is_admin?: is_admin?,
       sections: sections,
       table_model: table_model,
       options: options,
       project: project,
       total_count: total_count,
       anonymize: true,
       section_ids: [],
       emails: [],
       emails_valid?: true,
       waiting: false,
       limit: @limit
     )}
  end

  @impl Phoenix.LiveView
  def handle_params(params, _, socket) do
    table_model = SortableTableModel.update_from_params(socket.assigns.table_model, params)
    offset = get_int_param(params, "offset", 0)

    %{project: project} = socket.assigns

    options = %BrowseOptions{
      text_search: "",
      active_today: get_boolean_param(params, "active_today", false),
      filter_status:
        get_atom_param(params, "filter_status", Ecto.Enum.values(Section, :status), nil),
      filter_type: nil,
      institution_id: nil,
      blueprint_id: nil,
      project_id: project.id
    }

    sections =
      Browse.browse_sections(
        %Paging{offset: offset, limit: @limit},
        %Sorting{direction: table_model.sort_order, field: table_model.sort_by_spec.name},
        options
      )

    table_model = Map.put(table_model, :rows, sections)
    total_count = determine_total(sections)

    {:noreply,
     assign(socket,
       offset: offset,
       sections: sections,
       table_model: table_model,
       total_count: total_count,
       options: options
     )}
  end

  @impl Phoenix.LiveView
  def render(assigns) do
    ~H"""
    <h2 id="header_id" class="pb-2">Create Dataset Job</h2>
    <Common.age_warning />
    <div class="mb-3">
      <%= if !@can_create_job? do %>
        <div class="alert alert-warning flex flex-row justify-between" role="alert">
          <div>
            <strong>Warning:</strong> You already have an active job for this project,
            until it is completed you cannot create another job.
          </div>
        </div>
      <% end %>
      <%= if @all_disabled do %>
        <div class="alert alert-warning flex flex-row justify-between" role="alert">
          <div>
            <strong>Warning:</strong> Dataset creation is disabled.
          </div>
        </div>
      <% end %>
    </div>
    <div class="mt-5 mb-3">
      <form id="job_form" />

      <p>Select the dataset type:</p>

      <select
        phx-change="job_type"
        id="job_type"
        name="job_type"
        class="custom-select custom-select-lg mb-2"
        form="job_form"
      >
        <%= for shortcut <- JobShortcuts.all() do %>
          <option value={shortcut.value} selected={@job_type == shortcut.value}>
            {shortcut.label}
          </option>
        <% end %>
      </select>

      <small class="mb-3">
        {@shortcut.description}
      </small>

      <%= if @is_admin? do %>
        <p class="mt-5">
          Enter additional emails (besides yourself) to be notified upon job termination:
        </p>

        <input
          type="text"
          id="emails"
          name="emails"
          value={Enum.join(@emails, ",")}
          class="form-control mb-2"
          form="job_form"
          phx-hook="TextInputListener"
          placeholder="Email addresses separated by commas"
        />

        <div class="inline-flex py-2 mb-2">
          <span>Anonymize student identifiers</span>
          <.toggle_switch
            id="toggle_anonymize_switch"
            class="ml-4"
            checked={@anonymize}
            on_toggle="toggle_anonymize"
            name="toggle_anonymize"
          />
        </div>
      <% end %>

      <p class="mt-5">
        Select the dataset source course sections {if !@is_admin? do
          "(max #{@max_selected})"
        else
          ""
        end}:
      </p>

      <div class="mb-5" />

      <div class="sections-table">
        <PagedTable.render
          allow_selection={true}
          selection_change="section_selected"
          filter={@options.text_search}
          table_model={@table_model}
          total_count={@total_count}
          offset={@offset}
          limit={@limit}
        />
      </div>

      <div class="mt-5">
        <button
          phx-click="create_job"
          disabled={create_job_btn_disabled?(assigns)}
          class="btn btn-primary"
        >
          Create Job
          <%= if @waiting do %>
            <span class="spinner-border spinner-border-sm" role="status" aria-hidden="true"></span>
          <% end %>
        </button>
      </div>
    </div>
    """
  end

  defp create_job_btn_disabled?(assigns) do
    assigns.all_disabled or
      (assigns.shortcut.value == :required_survey and assigns.required_survey_ids == []) or
      assigns.waiting or
      assigns.section_ids == [] or
      !assigns.emails_valid? or
      !assigns.can_create_job?
  end

  def patch_with(socket, changes) do
    # convert param keys from atoms to strings
    changes = Enum.into(changes, %{}, fn {k, v} -> {Atom.to_string(k), v} end)
    # convert atom values to string values
    changes =
      Enum.into(changes, %{}, fn {k, v} ->
        case v do
          atom when is_atom(atom) -> {k, Atom.to_string(v)}
          _ -> {k, v}
        end
      end)

    table_model = SortableTableModel.update_from_params(socket.assigns.table_model, changes)

    offset = get_int_param(changes, "offset", 0)

    sections =
      Browse.browse_sections(
        %Paging{offset: offset, limit: @limit},
        %Sorting{direction: table_model.sort_order, field: table_model.sort_by_spec.name},
        socket.assigns.options
      )

    table_model = Map.put(table_model, :rows, sections)
    total_count = determine_total(sections)

    {:noreply,
     assign(socket,
       sections: sections,
       offset: offset,
       table_model: table_model,
       total_count: total_count
     )}
  end

  @impl true
  def handle_async(:create_job, {:ok, result}, socket) do
    case result do
      {:ok, _job} ->
        {:noreply,
         redirect(socket,
           to:
             Routes.live_path(
               socket,
               OliWeb.Workspaces.CourseAuthor.DatasetsLive,
               socket.assigns.project.slug
             )
         )}

      {:error, reason} ->
        # add error to the live view flash
        socket = put_flash(socket, :error, "Failed to create job: #{reason}")

        {:noreply, assign(socket, waiting: false)}
    end
  end

  def handle_async(:create_job, {:exit, _reason}, socket) do
    {:noreply,
     socket
     |> put_flash(:error, "Failed to create job. Please try again.")
     |> assign(waiting: false)}
  end

  @impl true
  def handle_event("toggle_anonymize", _params, socket) do
    case socket.assigns.is_admin? do
      true -> {:noreply, assign(socket, anonymize: not socket.assigns.anonymize)}
      false -> {:noreply, socket}
    end
  end

  def handle_event("create_job", _params, %{assigns: %{waiting: true}} = socket),
    do: {:noreply, socket}

  def handle_event("create_job", _params, socket) do
    %{project: project, author: author, section_ids: section_ids, shortcut: shortcut} =
      socket.assigns

    opts = [anonymize: socket.assigns.anonymize, notify_emails: socket.assigns.emails]

    {:noreply,
     socket
     |> assign(waiting: true)
     |> start_async(:create_job, fn ->
       Datasets.create_job_from_preset(shortcut.value, project.id, author.id, section_ids, opts)
     end)}
  end

  def handle_event(
        "change",
        %{"id" => "emails", "value" => emails},
        %{assigns: %{is_admin?: true}} = socket
      )
      when is_binary(emails) do
    emails = emails |> String.split(",", trim: true) |> Enum.map(&String.trim/1)
    emails_valid? = Enum.all?(emails, &Oli.Utils.validate_email/1)

    {:noreply, assign(socket, emails: emails, emails_valid?: emails_valid?)}
  end

  def handle_event("section_selected", %{"id" => id}, socket) when is_binary(id) do
    with {id, ""} <- Integer.parse(id),
         true <- Enum.any?(socket.assigns.sections, &(&1.id == id)) do
      {:noreply, toggle_section(socket, id)}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("job_type", %{"job_type" => job_type}, socket) do
    case Enum.find(JobShortcuts.all(), &(Atom.to_string(&1.value) == job_type)) do
      nil ->
        {:noreply, socket}

      shortcut ->
        {:noreply,
         assign(socket,
           job_type: shortcut.value,
           shortcut: shortcut,
           required_survey_ids: survey_ids(shortcut.value, socket.assigns.section_ids)
         )}
    end
  end

  def handle_event(event, params, socket),
    do:
      delegate_to(
        {event, params, socket, &__MODULE__.patch_with/2},
        [&PagedTable.handle_delegated/4]
      )

  defp toggle_section(socket, id) do
    # Toggle the selection
    section_ids =
      case Enum.any?(socket.assigns.section_ids, &(&1 == id)) do
        true -> Enum.reject(socket.assigns.section_ids, &(&1 == id))
        false -> [id | socket.assigns.section_ids]
      end

    # Limit the number of selected sections for non-admin users
    selection_ids =
      case socket.assigns.is_admin? do
        false -> Enum.take(section_ids, socket.assigns.max_selected)
        true -> section_ids
      end

    map_set = MapSet.new(selection_ids)

    data = Map.put(socket.assigns.table_model.data, :selected_ids, map_set)
    table_model = %{socket.assigns.table_model | data: data}

    assign(socket,
      section_ids: selection_ids,
      table_model: table_model,
      required_survey_ids: survey_ids(socket.assigns.shortcut.value, selection_ids)
    )
  end

  defp survey_ids(:required_survey, section_ids),
    do: Datasets.fetch_required_survey_ids(section_ids)

  defp survey_ids(_preset, _section_ids), do: []

  defp determine_total(projects) do
    case projects do
      [] -> 0
      [hd | _] -> hd.total_count
    end
  end
end
