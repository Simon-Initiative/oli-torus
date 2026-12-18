defmodule Oli.Interop.CustomActivities.Registration do
  import XmlBuilder

  def setup(%{
        context: context
      }) do
    element(
      :registration,
      %{
        date_created: DateTime.to_unix(context.enrollment.inserted_at),
        guid: context.enrollment.id,
        role: context.can_instruct,
        section_guid: context.section.slug,
        status: "valid",
        user_guid: context.user.email
      }
    )
  end
end
