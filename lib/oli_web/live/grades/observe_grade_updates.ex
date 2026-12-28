defmodule OliWeb.Grades.ObserveGradeUpdatesView do
  use OliWeb, :live_view

  alias OliWeb.Common.{Breadcrumb, PagedTable}
  alias Oli.Accounts.SyntheticUsers
  alias Oli.Delivery.Attempts.Core
  alias OliWeb.Router.Helpers, as: Routes
  alias OliWeb.Sections.Mount
  alias Oli.Delivery.Attempts.PageLifecycle.Broadcaster
  alias OliWeb.Grades.ObserveTableModel

  @retain_count 15

  @spec set_breadcrumbs(:admin | :user, atom | %{:slug => any, optional(any) => any}) :: [...]
  def set_breadcrumbs(type, section) do
    type
    |> OliWeb.Sections.OverviewView.set_breadcrumbs(section)
    |> breadcrumb(section)
  end

  def breadcrumb(previous, section) do
    previous ++
      [
        Breadcrumb.new(%{
          full_title: "Observe Grade Updates",
          link: Routes.live_path(OliWeb.Endpoint, __MODULE__, section.slug)
        })
      ]
  end

  def mount(%{"section_slug" => section_slug}, _session, socket) do
    case Mount.for(section_slug, socket) do
      {:error, e} ->
        Mount.handle_error(socket, {:error, e})

      {type, _, section} ->
        Broadcaster.subscribe_to_lms_grade_update(section.id)

        {:ok,
         assign(socket,
           breadcrumbs: set_breadcrumbs(type, section),
           table_model: ObserveTableModel.new([]),
           updates: [],
           section: section,
           limit: @retain_count,
           offset: 0,
           total_count: 0
         )}
    end
  end

  def render(assigns) do
    ~H"""
    <div class="container mx-auto">
      <PagedTable.render
        filter=""
        table_model={@table_model}
        total_count={@total_count}
        offset={@offset}
        limit={@limit}
      />
    </div>
    """
  end

  def handle_info({:lms_grade_update_result, payload}, socket) do
    resource_access = Core.get_resource_access(payload.resource_access_id)

    case SyntheticUsers.synthetic?(resource_access.user) do
      true -> {:noreply, socket}
      false -> {:noreply, add_update(socket, payload, resource_access)}
    end
  end

  defp add_update(socket, payload, resource_access) do
    %Oli.Delivery.Attempts.PageLifecycle.GradeUpdatePayload{
      job: %{attempt: attempt},
      status: status,
      details: details
    } = payload

    # Maintain a FIFO queue of the most recent status changes of grade update jobs

    {_, updates} =
      [
        %{
          status: status,
          details: details,
          attempt: attempt,
          user: resource_access.user.email,
          title:
            Oli.Publishing.DeliveryResolver.from_resource_id(
              resource_access.section.slug,
              resource_access.resource_id
            ).title
        }
        | socket.assigns.updates
      ]
      |> List.pop_at(@retain_count)

    {:ok, table_model} = ObserveTableModel.new(updates)

    assign(socket,
      updates: updates,
      table_model: table_model,
      total_count: Enum.count(updates)
    )
  end
end
