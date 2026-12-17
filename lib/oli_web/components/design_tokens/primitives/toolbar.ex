defmodule OliWeb.Components.DesignTokens.Primitives.Toolbar do
  @moduledoc """
  Shared, token-governed toolbar box for HEEx and LiveView surfaces.

  The bordered, shadowed box that sits above a table and holds its search field
  and the filters beside it. The primitive owns the box's border, background,
  shadow and inner spacing; callers own its content and its width, so pass
  `class` to size it for the layout (for example `w-full sm:w-auto`).
  """

  use Phoenix.Component

  alias OliWeb.Components.DesignTokens.Primitives.SearchBar

  @type catalog_example :: %{
          label: String.t(),
          assigns: map()
        }

  @type catalog_section :: %{
          title: String.t(),
          examples: [catalog_example()]
        }

  @type catalog_entry :: %{
          name: String.t(),
          description: String.t(),
          figma_url: String.t(),
          sections: [catalog_section()]
        }

  @doc """
  Metadata consumed by `/dev/design_tokens`.
  """
  @spec catalog() :: catalog_entry()
  def catalog do
    %{
      name: "Toolbar",
      description: "Shared toolbar box that holds a table's search field and filters.",
      figma_url: "https://www.figma.com/design/6woKDEStD1bh70MJHqxNVw/Payments?node-id=144-6007",
      sections: [
        %{
          title: "Toolbar/Search",
          examples: [
            %{
              label: "With a search field",
              assigns: %{id: "toolbar-search"}
            }
          ]
        }
      ]
    }
  end

  @doc """
  Renders a representative Toolbar, holding a Search Bar, for the design-tokens catalog.
  """
  def preview(assigns) do
    assigns =
      assigns
      |> Map.new()
      |> Map.put_new(:id, "toolbar-preview")

    ~H"""
    <.toolbar id={@id} class="w-full">
      <SearchBar.search_bar aria_label="Search example" placeholder="Search" class="w-full" />
    </.toolbar>
    """
  end

  attr :id, :string, default: nil
  attr :class, :any, default: nil
  slot :inner_block, required: true

  @doc """
  Renders the shared Toolbar around its content.
  """
  def toolbar(assigns) do
    ~H"""
    <div
      id={@id}
      class={[
        "flex border border-Border-border-default bg-Background-bg-secondary px-[5px] pt-[7px] pb-2 shadow-[0px_2px_6.099999904632568px_0px_rgba(0,0,0,0.10)]",
        @class
      ]}
    >
      {render_slot(@inner_block)}
    </div>
    """
  end
end
