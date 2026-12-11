defmodule Oli.Rendering.Survey.Html do
  @moduledoc """
  Implements the Html writer for content survey rendering
  """

  alias Oli.Rendering.Context
  alias Oli.Rendering.Elements
  alias Oli.Rendering.Error
  alias OliWeb.Components.Delivery.PreviewLimitation

  @behaviour Oli.Rendering.Survey

  def survey(
        %Context{
          submitted_surveys: submitted_surveys,
          resettable_surveys: resettable_surveys,
          mode: mode
        } = context,
        next,
        %{"id" => id}
      ) do
    {:safe, survey_controls} =
      OliWeb.Common.React.component(
        context,
        "Components.SurveyControls",
        %{
          id: id,
          isSubmitted: submitted_surveys[id],
          canReset: resettable_surveys[id]
        },
        id: "survey-controls-#{id}"
      )

    [
      ~s|<div id="#{id}" class="survey">|,
      survey_label(mode, id),
      ~s|<div class="survey-content">|,
      next.(),
      "</div>\n",
      survey_controls,
      "</div>\n"
    ]
  end

  defp survey_label(:author_preview, id) do
    [
      ~s|<div class="survey-label flex items-center !pr-2"><span class="flex-1">Survey</span>|,
      PreviewLimitation.info_html(
        "preview-limitation-survey-#{id}",
        "Survey",
        "After submitting this survey in page preview, you cannot reset it here."
      ),
      "</div>"
    ]
  end

  defp survey_label(_mode, _id), do: ~s|<div class="survey-label">Survey</div>|

  def elements(%Context{} = context, elements) do
    Elements.render(context, elements, Elements.Html)
  end

  def error(%Context{} = context, element, error) do
    Error.render(context, element, error, Error.Html)
  end
end
