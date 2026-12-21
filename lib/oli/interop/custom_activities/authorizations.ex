defmodule Oli.Interop.CustomActivities.Authorizations do
  import XmlBuilder

  def setup(%{
        context: context
      }) do
    element(
      :authorizations,
      %{
        grade_responses: context.can_instruct,
        instruct_material: context.can_instruct,
        view_material: "true",
        view_responses: "true"
      }
    )
  end
end
