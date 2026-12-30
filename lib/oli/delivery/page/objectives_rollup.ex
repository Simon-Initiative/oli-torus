defmodule Oli.Delivery.Page.ObjectivesRollup do
  @doc "Returns the sorted, unique titles of the objectives and sub-objectives attached to the page."
  def rollup_objectives(page_revision, _, resolver, context_slug) do
    case page_revision.objectives["attached"] do
      [_ | _] = ids ->
        context_slug
        |> resolver.from_resource_id(Enum.uniq(ids))
        |> Enum.flat_map(fn
          %{deleted: false, title: title} -> [title]
          _ -> []
        end)
        |> Enum.uniq()
        |> Enum.sort()

      _ ->
        []
    end
  end
end
