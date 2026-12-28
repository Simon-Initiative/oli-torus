defmodule OliWeb.Delivery.LearningObjectives.SubObjectivesTableModel do
  use Phoenix.Component

  alias OliWeb.Common.Table.{ColumnSpec, SortableTableModel}
  alias OliWeb.Common.Utils
  alias OliWeb.Delivery.LearningObjectives.Proficiency
  alias OliWeb.Icons

  @doc "Builds the sub-objective table with optional model-supported confidence labels keyed by resource ID."
  def new(
        sub_objectives,
        parent_unique_id \\ nil,
        text_search \\ nil,
        confidence_supported? \\ false,
        sub_objective_confidences \\ %{}
      ) do
    column_specs = [
      %ColumnSpec{
        name: :sub_objective,
        label: "Sub-objective",
        render_fn: &custom_render/3,
        sortable: true,
        th_class: "w-1/2"
      },
      %ColumnSpec{
        name: :student_proficiency,
        label: "Student Proficiency",
        render_fn: &custom_render/3,
        sortable: true
      },
      %ColumnSpec{
        name: :proficiency_distribution,
        label: "Proficiency Distribution",
        render_fn: &custom_render/3,
        sortable: false
      },
      %ColumnSpec{
        name: :related_activities,
        label: "Linked Activities",
        render_fn: &custom_render/3,
        sortable: false
      }
    ]

    column_specs =
      case confidence_supported? do
        true ->
          List.insert_at(column_specs, 2, %ColumnSpec{
            name: :confidence,
            label: "Confidence",
            render_fn: &custom_render/3,
            sortable: false
          })

        false ->
          column_specs
      end

    SortableTableModel.new(
      rows: sub_objectives,
      column_specs: column_specs,
      event_suffix: "",
      id_field: ["subobj", :id, parent_unique_id],
      data: %{
        parent_unique_id: parent_unique_id,
        text_search: text_search,
        sub_objective_confidences: sub_objective_confidences
      }
    )
  end

  # SUB-OBJECTIVE NAME
  defp custom_render(assigns, sub_objective, %ColumnSpec{name: :sub_objective}) do
    assigns =
      Map.merge(assigns, %{
        title: sub_objective.title,
        text_search: assigns.model.data[:text_search]
      })

    ~H"""
    <span>
      {Phoenix.HTML.raw(Utils.highlight_search_term(@title, @text_search, class: "search-highlight"))}
    </span>
    """
  end

  # STUDENT PROFICIENCY CHIP
  defp custom_render(assigns, sub_objective, %ColumnSpec{name: :student_proficiency}) do
    student_proficiency = sub_objective.student_proficiency || "Not enough data"

    assigns = Map.put(assigns, :student_proficiency, student_proficiency)

    ~H"""
    <Proficiency.chip label={@student_proficiency} />
    """
  end

  # CONFIDENCE
  defp custom_render(assigns, sub_objective, %ColumnSpec{name: :confidence}) do
    confidence = Map.get(assigns.model.data.sub_objective_confidences, sub_objective.id)
    assigns = Map.put(assigns, :confidence, confidence)

    ~H"""
    <div :if={@confidence} class="flex items-center gap-1.5 text-Text-text-high">
      <Icons.confidence_bars level={@confidence} />
      <span>{@confidence}</span>
    </div>
    <span :if={is_nil(@confidence)}>-</span>
    """
  end

  # PROFICIENCY DISTRIBUTION CHART
  defp custom_render(assigns, sub_objective, %ColumnSpec{name: :proficiency_distribution}) do
    proficiency_distribution =
      sub_objective.proficiency_distribution ||
        %{
          "Not enough data" => 0,
          "Low" => 0,
          "Medium" => 0,
          "High" => 0
        }

    assigns =
      assigns
      |> Map.put(:sub_objective_id, sub_objective.id)
      |> Map.put(:proficiency_distribution, proficiency_distribution)
      |> Map.put(
        :tooltip_id,
        "proficiency-distribution-tooltip-#{build_chart_id(sub_objective.id, assigns.parent_unique_id)}"
      )

    ~H"""
    <Proficiency.distribution_chart_with_tooltip
      id={@tooltip_id}
      distribution={@proficiency_distribution}
    >
      {render_proficiency_chart(
        @sub_objective_id,
        @proficiency_distribution,
        @parent_unique_id
      )}
    </Proficiency.distribution_chart_with_tooltip>
    """
  end

  # RELATED ACTIVITIES COUNT
  defp custom_render(assigns, sub_objective, %ColumnSpec{name: :related_activities}) do
    activities_count = sub_objective.activities_count || 0

    assigns = Map.put(assigns, :activities_count, activities_count)

    ~H"""
    <span class="text-Text-text-high">{@activities_count}</span>
    """
  end

  # RENDER PROFICIENCY CHART (same as main table but for sub-objectives)
  defp render_proficiency_chart(sub_objective_id, data, parent_unique_id) do
    # Order labels correctly and calculate positions manually
    counts = Enum.map(Proficiency.labels(), fn label -> Map.get(data, label, 0) end)
    total = Enum.sum(counts)

    data_with_positions =
      if total == 0 do
        []
      else
        {result, _} =
          Enum.reduce(Proficiency.labels(), {[], 0}, fn label, {acc, cumulative_start} ->
            count = Map.get(data, label, 0)

            if count > 0 do
              item = %{
                proficiency: label,
                count: count,
                start: cumulative_start,
                end: cumulative_start + count
              }

              {[item | acc], cumulative_start + count}
            else
              {acc, cumulative_start}
            end
          end)

        Enum.reverse(result)
      end

    spec = %{
      height: 12,
      mark: %{type: "bar", binSpacing: 2},
      data: %{values: data_with_positions},
      encoding: %{
        x: %{field: "start", type: "quantitative", bin: "binned", scale: %{nice: false}},
        x2: %{field: "end"},
        color: %{
          field: "proficiency",
          type: "nominal",
          scale: %{
            domain: ["Not enough data", "Low", "Medium", "High"],
            range: Proficiency.colors(:light)
          }
        }
      },
      config: %{
        axis: %{
          domain: false,
          ticks: false,
          labels: false,
          title: false
        },
        legend: %{disable: true},
        background: nil
      }
    }

    OliWeb.Common.React.component(
      %{is_liveview: true},
      "Components.VegaLiteRenderer",
      %{
        spec: spec,
        dark_mode_colors: %{
          light: Proficiency.colors(:light),
          dark: Proficiency.colors(:dark)
        },
        transparent_background: true
      },
      id: build_chart_id(sub_objective_id, parent_unique_id)
    )
  end

  # BUILD UNIQUE CHART ID
  defp build_chart_id(sub_objective_id, parent_unique_id) do
    case parent_unique_id do
      nil -> "proficiency-chart-sub-objective-#{sub_objective_id}"
      parent_id -> "proficiency-chart-sub-objective-#{sub_objective_id}-#{parent_id}"
    end
  end
end
