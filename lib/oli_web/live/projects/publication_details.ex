defmodule OliWeb.Projects.PublicationDetails do
  use OliWeb, :live_component

  alias OliWeb.Common.Utils
  alias OliWeb.Common.{PagedTable, Utils}
  alias OliWeb.Components.DesignTokens.Primitives.Button
  alias OliWeb.Icons
  alias OliWeb.Projects.PublishChangesTableModel
  alias Phoenix.LiveView.JS

  @custom_params %{
    "limit" => 10,
    "offset" => 0,
    "sort_by" => "title",
    "sort_order" => :asc
  }

  def update(
        %{publication_changes: publication_changes} = assigns,
        socket
      ) do
    params = @custom_params

    {total_count, rows} = apply_filters(publication_changes, params)

    {:ok, table_model} = PublishChangesTableModel.new(publication_changes)

    table_model =
      Map.merge(table_model, %{
        rows: rows,
        sort_order: params["sort_order"],
        sort_by_spec:
          Enum.find(table_model.column_specs, fn col_spec ->
            col_spec.name == params["sort_by"]
          end)
      })

    {:ok,
     assign(socket,
       active_publication_changes: assigns.active_publication_changes,
       ctx: assigns.ctx,
       has_changes: assigns.has_changes,
       latest_published_publication: assigns.latest_published_publication,
       params: params,
       project: assigns.project,
       publication_changes: publication_changes,
       table_model: table_model,
       total_count: total_count
     )}
  end

  attr(:active_publication_changes, :any, required: true)
  attr(:ctx, :map, required: true)
  attr(:has_changes, :boolean, required: true)
  attr(:latest_published_publication, :any, required: true)
  attr(:project, :map, required: true)
  attr(:limit, :integer, default: 10)
  attr(:offset, :integer, default: 0)

  def render(assigns) do
    ~H"""
    <div>
      <div class="flex flex-col gap-1 text-base font-normal leading-6 text-Text-text-high">
        <div class="flex flex-col items-start gap-2 sm:relative sm:min-h-6 sm:pr-[220px]">
          <p class="m-0">Publish your project to give instructors access to the latest changes.</p>
          <button
            type="button"
            class="inline-flex items-center gap-2 whitespace-nowrap rounded-md border border-Text-text-link bg-transparent px-3 py-2 text-base font-normal leading-6 text-Text-text-link transition hover:bg-Fill-Buttons-fill-tertiary-hover focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-Fill-Buttons-fill-primary sm:absolute sm:right-0 sm:top-1/2 sm:-translate-y-1/2"
            phx-click="display_lti_connect_modal"
          >
            <i class="fa-solid fa-link text-sm" aria-hidden="true"></i> Connect with LTI 1.3
          </button>
        </div>
        <div class="mb-3 flex flex-col gap-3">
          <%= case @latest_published_publication do %>
            <% %{edition: current_edition, major: current_major, minor: current_minor} -> %>
              <div class="flex flex-wrap items-center gap-3">
                <span
                  id="latest-publication-version"
                  class="inline-flex items-center rounded bg-Fill-Accent-fill-accent-muted px-2 py-1 text-base font-normal leading-6 text-Text-text-high"
                >
                  Latest Publication: {Utils.render_version(
                    current_edition,
                    current_major,
                    current_minor
                  )}
                </span>
                <%!-- The tab is opened from script inside the click so that Exit Preview can close it later. --%>
                <Button.button
                  id="preview-published-course"
                  variant={:secondary}
                  size={:sm}
                  class="!bg-transparent hover:!bg-Fill-Buttons-fill-tertiary-hover"
                  phx-click={
                    JS.dispatch("phx:template-preview-open",
                      detail: %{
                        url: ~p"/workspaces/course_author/#{@project.slug}/full_course_preview"
                      }
                    )
                  }
                >
                  Preview published course<span class="sr-only"> (opens in a new tab)</span>
                  <:icon_right>
                    <span aria-hidden="true" class="inline-flex">
                      <Icons.chevron_right class="-rotate-90 h-4 w-4 stroke-current" />
                    </span>
                  </:icon_right>
                </Button.button>
              </div>
            <% _ -> %>
          <% end %>

          <%= case {@has_changes, @active_publication_changes} do %>
            <% {true, nil} -> %>
              <p id="publication-status" class="m-0 font-bold">
                This project has not been published yet
              </p>
            <% {false, _} -> %>
              <p id="publication-status" class="m-0">
                Last published <strong><%= Utils.render_date(@latest_published_publication, :published, @ctx) %></strong>.
                There are <strong>no changes</strong> since last publish.
              </p>
            <% {true, changes} -> %>
              <p id="publication-status" class="m-0">
                Last published <strong><%= Utils.render_date(@latest_published_publication, :published, @ctx) %></strong>.
                There {if change_count(changes) == 1, do: "is", else: "are"}
                <strong>{change_count(changes)}</strong>
                pending {if change_count(changes) == 1, do: "change", else: "changes"} since last publish:
              </p>
          <% end %>
        </div>
      </div>
      <div id="publish-changes-table">
        <PagedTable.render
          additional_table_class="publish_changes_table"
          allow_selection={false}
          limit={@params["limit"]}
          offset={@params["offset"]}
          page_change={JS.push("paged_table_page_change", target: @myself)}
          render_top_info={false}
          show_bottom_paging={false}
          sort={JS.push("paged_table_sort", target: @myself)}
          table_model={@table_model}
          total_count={@total_count}
        />
      </div>
    </div>
    """
  end

  defp do_update(socket, params) do
    {_total_count, rows} = apply_filters(socket.assigns.publication_changes, params)

    {:ok, table_model} = PublishChangesTableModel.new(socket.assigns.publication_changes)

    table_model =
      Map.merge(table_model, %{
        rows: rows,
        sort_order: params["sort_order"],
        sort_by_spec:
          Enum.find(table_model.column_specs, fn col_spec ->
            col_spec.name == params["sort_by"]
          end)
      })

    {:noreply,
     assign(socket,
       table_model: table_model,
       params: params
     )}
  end

  def handle_event("paged_table_sort", %{"sort_by" => sort_by} = _params, socket) do
    do_update(socket, update_params(socket.assigns.params, %{"sort_by" => sort_by}))
  end

  def handle_event("paged_table_page_change", %{"limit" => limit, "offset" => offset}, socket) do
    do_update(
      socket,
      update_params(socket.assigns.params, %{
        "limit" => String.to_integer(limit),
        "offset" => String.to_integer(offset)
      })
    )
  end

  defp apply_filters(changes, params) do
    changes =
      changes
      |> sort_by(params["sort_by"], params["sort_order"])

    {length(changes),
     changes
     |> Enum.drop(params["offset"])
     |> Enum.take(params["limit"])}
  end

  defp sort_by(changes, sort_by, sort_order) do
    case sort_by do
      "title" ->
        Enum.sort_by(changes, fn change -> change.title end, sort_order)

      "type" ->
        Enum.sort_by(changes, fn change -> change.type end, sort_order)

      "is_structural" ->
        Enum.sort_by(changes, fn change -> change.is_structural end, sort_order)
    end
  end

  defp update_params(
         %{"sort_by" => current_sort_by, "sort_order" => current_sort_order} = params,
         %{
           "sort_by" => new_sort_by
         }
       )
       when current_sort_by == new_sort_by do
    toggled_sort_order = if current_sort_order == :asc, do: :desc, else: :asc

    update_params(params, %{"sort_order" => toggled_sort_order})
  end

  defp update_params(params, new_param) do
    Map.merge(params, new_param)
  end

  defp change_count(changes),
    do:
      changes
      |> Map.values()
      |> Enum.count()
end
