defmodule OliWeb.Projects.ReviewCards do
  @moduledoc """
  Automated Review and Full Course Preview cards, shared by the workspace and the legacy
  Review pages.

  The Review page that renders the cards must handle the `"review"` event.
  """
  use OliWeb, :html

  alias Oli.Authoring.Course.Project
  alias Oli.Publishing
  alias Oli.Publishing.Publications.Publication
  alias OliWeb.Common.Utils
  alias OliWeb.Components.DesignTokens.Primitives.Button
  alias OliWeb.Icons

  @type publication_state :: %{version: String.t(), draft_changes: non_neg_integer()}

  @doc """
  Returns the latest published version of the project and the number of draft changes it does
  not include, or `nil` when the project was never published.

  `working_publication` is the project's current working publication, which holds the draft.
  """
  @spec publication_state(%Project{}, %Publication{}) :: publication_state() | nil
  def publication_state(%Project{slug: slug}, working_publication) do
    case Publishing.get_latest_published_publication_by_slug(slug) do
      nil ->
        nil

      latest ->
        %{
          version: Utils.render_version(latest.edition, latest.major, latest.minor),
          draft_changes: Publishing.count_publication_changes(latest, working_publication)
        }
    end
  end

  attr :project, :map, required: true

  attr :publication, :map,
    required: true,
    doc: "the result of `publication_state/2`, `nil` when the project was never published"

  attr :publish_path, :string, required: true

  @doc """
  Renders both cards side by side, stacked on narrow viewports.
  """
  def render(assigns) do
    ~H"""
    <div class="grid gap-3.5 lg:grid-cols-[3fr_5fr]">
      <.card id="automated-review" title="Automated Review">
        <p class="m-0 text-base font-medium leading-6 text-Text-text-high">
          Run an automated review before publishing to check for broken links and other common issues that may be present in your course.
        </p>
        <div class="mt-auto pt-6">
          <Button.button
            id="button-publish"
            variant={:primary}
            size={:sm}
            class={primary_class()}
            phx-click="review"
            phx-disable-with="Reviewing..."
          >
            Run review
          </Button.button>
        </div>
      </.card>

      <.card id="full-course-preview" title="Full Course Preview">
        <span
          id="full-course-preview-status"
          class={[
            "mb-2.5 inline-flex w-fit items-center rounded-full py-1 pl-3 pr-4 text-sm font-semibold leading-4",
            if(@publication,
              do: "bg-Fill-Accent-fill-accent-teal text-Text-text-accent-teal",
              else: "bg-Fill-Accent-fill-accent-muted text-Text-text-high dark:!bg-white/20"
            )
          ]}
        >
          {if @publication, do: "Published #{@publication.version}", else: "Publish to unlock"}
        </span>
        <p class="m-0 text-base font-medium leading-6 text-Text-text-high">
          Explore the course as a student in the latest published version of your project.
        </p>
        <.preview_details
          project={@project}
          publication={@publication}
          publish_path={@publish_path}
        />
      </.card>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :title, :string, required: true
  slot :inner_block, required: true

  defp card(assigns) do
    ~H"""
    <section
      id={@id}
      aria-labelledby={"#{@id}-title"}
      class="flex flex-col rounded-xl border border-Border-border-subtle bg-Surface-surface-secondary p-4 shadow-[0px_2px_10px_0px_rgba(0,50,99,0.05)]"
    >
      <h3
        id={"#{@id}-title"}
        class="m-0 px-1 pb-2 text-lg font-semibold leading-6 text-Text-text-high"
      >
        {@title}
      </h3>
      {render_slot(@inner_block)}
    </section>
    """
  end

  attr :project, :map, required: true
  attr :publication, :map, required: true
  attr :publish_path, :string, required: true

  defp preview_details(%{publication: nil} = assigns) do
    ~H"""
    <p class="m-0 mt-1.5 text-base font-normal leading-6 text-Text-text-low">
      Publish your project to enable full course preview. Individual pages can be previewed before publishing.
    </p>
    <div class="mt-auto pt-6">
      <.go_to_publish path={@publish_path} />
    </div>
    """
  end

  defp preview_details(assigns) do
    ~H"""
    <p
      :if={@publication.draft_changes > 0}
      id="full-course-preview-draft-changes"
      class="m-0 mt-2.5 flex items-center gap-2 rounded-lg bg-Fill-Accent-fill-accent-orange p-3 text-sm font-bold leading-4 text-Text-text-accent-orange"
    >
      <span aria-hidden="true" class="inline-flex">
        <Icons.warning_16 class="size-4 shrink-0 stroke-current" />
      </span>
      {draft_changes_text(@publication.draft_changes)}
    </p>
    <div class={[
      "mt-auto flex flex-col gap-[18px]",
      if(@publication.draft_changes > 0, do: "pt-3", else: "pt-10")
    ]}>
      <p class="m-0 text-sm font-normal leading-4 text-Text-text-high">
        Uses published {@publication.version}. Draft edits do not appear here.
      </p>
      <div class="flex flex-wrap gap-2">
        <.go_to_publish :if={@publication.draft_changes > 0} path={@publish_path} />
        <%!-- The tab is opened from script inside the click so that Exit Preview can close it later. --%>
        <Button.button
          id="open-full-course-preview"
          variant={:primary}
          size={:sm}
          class={"#{primary_class()} !pr-4"}
          phx-click={
            JS.dispatch("phx:template-preview-open",
              detail: %{url: ~p"/workspaces/course_author/#{@project.slug}/full_course_preview"}
            )
          }
        >
          Open full course preview<span class="sr-only"> (opens in a new tab)</span>
          <:icon_right>
            <span aria-hidden="true" class="inline-flex">
              <Icons.chevron_right class="-rotate-90 h-4 w-4 stroke-current" />
            </span>
          </:icon_right>
        </Button.button>
      </div>
    </div>
    """
  end

  attr :path, :string, required: true

  defp go_to_publish(assigns) do
    ~H"""
    <Button.button
      id="go-to-publish"
      variant={:secondary}
      size={:sm}
      class="!bg-transparent hover:!bg-Fill-Buttons-fill-tertiary-hover hover:!no-underline dark:focus-visible:!outline-white"
      navigate={@path}
    >
      Go to Publish
    </Button.button>
    """
  end

  # Figma uses fill-primary, while the Button primitive defaults to fill-primary-bold. The
  # default focus ring has too little contrast on the dark card.
  defp primary_class,
    do:
      "!bg-Fill-Buttons-fill-primary hover:!bg-Fill-Buttons-fill-primary-hover dark:focus-visible:!outline-white"

  defp draft_changes_text(1), do: "1 draft change is not included."
  defp draft_changes_text(count), do: "#{count} draft changes are not included."
end
