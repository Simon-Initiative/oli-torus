defmodule OliWeb.Components.Delivery.Layouts do
  @moduledoc """
  This module contains the layout components for the delivery UI.
  """
  use OliWeb, :html
  use OliWeb, :verified_routes

  import OliWeb.Components.Utils

  alias Phoenix.LiveView.JS
  alias OliWeb.Common.SessionContext
  alias Oli.Authoring.Course.Project
  alias Oli.Delivery.Sections.Section
  alias Oli.Delivery.Sections.SectionResourceDepot
  alias Oli.Accounts.{User, Author}
  alias Oli.Branding
  alias OliWeb.Components.Delivery.UserAccount
  alias OliWeb.Delivery.Instructor.PreviewReturn
  alias OliWeb.Components.DesignTokens.Primitives.Button
  alias OliWeb.Icons
  alias Oli.Resources.Collaboration.CollabSpaceConfig
  alias OliWeb.Delivery.Student.Utils
  alias OliWeb.Workspaces.Utils, as: WorkspaceUtils

  attr(:breadcrumbs, :list, default: [])
  attr(:socket, :map, required: true)
  slot(:inner_block)

  def breadcrumb_trail(%{breadcrumbs: breadcrumbs} = assigns) when not is_nil(breadcrumbs) do
    ~H"""
    <nav class="breadcrumb-bar flex flex-row items-center justify-between gap-3 border-gray-300 dark:border-neutral-800">
      <div class="min-w-0 flex-1">
        {live_render(@socket, OliWeb.Breadcrumb.BreadcrumbTrailWorkspaceLive,
          id: "breadcrumb-trail",
          session: %{"breadcrumbs" => @breadcrumbs}
        )}
      </div>
      <div :if={@inner_block != []} class="flex shrink-0 items-center">
        {render_slot(@inner_block)}
      </div>
    </nav>
    """
  end

  attr(:ctx, SessionContext)
  attr(:is_admin, :boolean, required: true)
  attr(:active_workspace, :atom, default: nil)
  attr(:section, Section, default: nil)
  attr(:project, Project, default: nil)
  attr(:instructor_view, :boolean)
  attr(:resource_title, :string, default: nil)
  attr(:template_preview_mode, :boolean, default: false)
  attr(:template_preview_exit_path, :string, default: nil)

  attr(:sidebar_enabled, :boolean,
    default: false,
    doc:
      "Shows a mobile menu button on small form factors to trigger the sidebar navigation menu if the sidebar is enabled. Otherwise, only show the user account menu."
  )

  attr(:sidebar_expanded, :boolean, default: true)
  attr(:include_logo, :boolean, default: false)
  attr(:instructor_preview_return, :map, default: nil)

  attr(:preview_header, :boolean,
    default: nil,
    doc:
      "Whether the preview header is rendered above this header. Defaults to `instructor_view`."
  )

  def header(assigns) do
    ~H"""
    <%!-- Keyboard focus raises the header over the preview guidance, which covers it on narrow screens. --%>
    <div
      id="header"
      class={[
        "sticky w-full py-2.5 h-14 flex flex-row gap-6 bg-delivery-header dark:bg-black border-b border-[#0F0D0F]/5 dark:border-[#0F0D0F]",
        if(preview_header?(assigns),
          do: "top-20 z-[60] [&:has(:focus-visible)]:z-[71]",
          else: "top-0 z-50"
        )
      ]}
    >
      <.link
        :if={@include_logo}
        id="header_logo_button"
        class="w-[200px] p-2 px-4 flex items-center justify-center"
        navigate={
          logo_link_path(
            @instructor_view,
            @section,
            @ctx.user,
            @sidebar_expanded,
            @is_admin,
            @instructor_preview_return
          )
        }
      >
        <.logo_img section={@section} />
      </.link>
      <div class="flex flex-row flex-1 justify-end md:justify-between">
        <div class="flex hidden md:flex items-center flex-grow-1 dark:text-[#BAB8BF] text-base font-medium font-['Roboto']">
          <.title
            resource_title={@resource_title}
            section={@section}
            project={@project}
            instructor_view={@instructor_view}
          />
        </div>
        <div class="justify-end items-center flex shrink-0">
          <div class={[
            "justify-center items-center",
            if(@sidebar_enabled, do: "hidden md:flex", else: "")
          ]}>
            <%= if @active_workspace do %>
              <UserAccount.workspace_menu
                id="workspace-user-menu"
                ctx={@ctx}
                is_admin={@is_admin}
                active_workspace={@active_workspace}
              />
            <% else %>
              <UserAccount.menu
                id="user-account-menu"
                ctx={@ctx}
                is_admin={@is_admin}
                section={@section}
                show_support_link={!@sidebar_enabled}
              />
            <% end %>
          </div>
        </div>
        <div class="flex items-center p-2">
          <button
            id="mobile-nav-open"
            class={[
              "py-1.5 px-3 rounded border border-transparent text-Text-text-low hover:text-Text-text-high hover:border-Border-border-subtle active:bg-Surface-surface-secondary focus:outline-none",
              if(@sidebar_enabled, do: "md:hidden", else: "hidden")
            ]}
            aria-label="menu"
            phx-click={
              JS.show(to: "#mobile-nav-menu", display: "flex")
              |> JS.hide(to: "#mobile-nav-open")
              |> JS.show(to: "#mobile-nav-close")
            }
          >
            <i class="fa-solid fa-bars"></i>
          </button>
          <button
            id="mobile-nav-close"
            class={[
              "hidden py-1.5 px-3 rounded border border-Border-border-subtle bg-Surface-surface-secondary text-Text-text-high focus:outline-none",
              if(@sidebar_enabled, do: "md:hidden", else: "hidden")
            ]}
            aria-label="close menu"
            phx-click={
              JS.hide(to: "#mobile-nav-menu")
              |> JS.show(to: "#mobile-nav-open")
              |> JS.hide(to: "#mobile-nav-close")
            }
          >
            <i class="fa-solid fa-xmark"></i>
          </button>
        </div>
      </div>
    </div>
    """
  end

  attr(:template_preview_mode, :boolean, default: false)
  attr(:template_preview_exit_path, :string, default: nil)
  attr(:full_course_preview_mode, :boolean, default: false)

  @doc """
  Renders the Preview Mode banner for template previews and, with `full_course_preview_mode`, for
  a project's Full Course Preview.

  The Full Course Preview variant follows the MER-6215 banner design. Its Exit Preview closes the
  tab, which the Publish and Review entry points open from script; it tracks no return URL.
  """
  def template_preview_banner(%{full_course_preview_mode: true} = assigns) do
    ~H"""
    <div
      id="full-course-preview-banner"
      class="border-b border-Border-border-subtle bg-Fill-Accent-fill-accent-blue px-4 py-5 shadow-[0_2px_10px_rgba(0,50,99,0.10)] sm:px-12"
      role="region"
      aria-labelledby="full-course-preview-label"
    >
      <div class="flex flex-col items-center gap-3 sm:grid sm:grid-cols-[1fr_auto_1fr] sm:gap-4">
        <div class="hidden sm:block" />
        <p
          id="full-course-preview-label"
          class="m-0 text-center font-['Open_Sans'] text-lg font-bold leading-6 text-Text-text-high"
        >
          Preview Mode
        </p>
        <div class="sm:justify-self-end">
          <Button.button
            id="full-course-preview-exit"
            variant={:primary}
            size={:sm}
            onclick="window.close()"
            class="!bg-Fill-Buttons-fill-primary hover:!bg-Fill-Buttons-fill-primary-hover dark:border dark:border-white/50 dark:!bg-transparent dark:!text-Text-text-white dark:hover:border-white dark:hover:!bg-white/10 dark:focus-visible:!outline-white"
          >
            Exit preview
            <:icon_right>
              <span aria-hidden="true" class="inline-flex">
                <Icons.exit class="h-4 w-4 -scale-x-100 stroke-current" />
              </span>
            </:icon_right>
          </Button.button>
        </div>
      </div>
    </div>
    """
  end

  def template_preview_banner(assigns) do
    ~H"""
    <div
      :if={@template_preview_mode}
      id="template-preview-banner"
      class="border-b border-[#c9dff7] bg-[#deecff] px-4 py-6"
      role="region"
      aria-label="Template preview"
    >
      <div class="mx-auto flex max-w-[1512px] flex-col items-center gap-3 sm:grid sm:grid-cols-[1fr_auto_1fr] sm:gap-0">
        <div class="hidden sm:block" />
        <div class="text-center font-['Open_Sans'] text-[24px] font-semibold leading-8 text-[#353740]">
          Preview Mode
        </div>
        <div class="sm:justify-self-end">
          <.link
            href={@template_preview_exit_path}
            method="delete"
            class="inline-flex items-center justify-center rounded-[6px] border border-[#8ab8e5] bg-[#deecff] px-6 py-2 font-['Open_Sans'] text-[14px] font-semibold leading-4 text-[#006cd9] shadow-[0_2px_4px_rgba(0,52,99,0.10)] transition-colors hover:bg-[#eef6ff] hover:no-underline"
          >
            Exit Preview
          </.link>
        </div>
      </div>
    </div>
    """
  end

  @doc """
  Renders the Full Course Preview banner above a full-screen adaptive lesson or attempt review.

  Adaptive delivery positions its header, tools and stage with `position: fixed`, so the banner is
  fixed to the top of the viewport and the adaptive UI inside `.adaptive-full-course-preview-shell`
  is pushed down by the banner height, as `_adaptive_preview_header.html` does for the instructor
  preview header. Callers wrap the adaptive content in that class and render this component only
  for chromeless pages: an adaptive page with chrome runs in an iframe whose parent lesson layout
  already shows the banner.
  """
  def adaptive_full_course_preview_banner(assigns) do
    ~H"""
    <style>
      .adaptive-full-course-preview-shell {
        --full-course-preview-offset: 109px;
        padding-top: var(--full-course-preview-offset);
      }

      @media (min-width: 640px) {
        .adaptive-full-course-preview-shell {
          --full-course-preview-offset: 73px;
        }
      }

      .adaptive-full-course-preview-shell .headerContainer {
        top: var(--full-course-preview-offset);
        z-index: 1040;
      }

      .adaptive-full-course-preview-shell .back-button {
        top: var(--full-course-preview-offset) !important;
        z-index: 1041;
      }

      .adaptive-full-course-preview-shell #PreviewTools,
      .adaptive-full-course-preview-shell #PreviewTools.opened,
      .adaptive-full-course-preview-shell .preview-tools,
      .adaptive-full-course-preview-shell .preview-tools.opened {
        top: calc(70px + var(--full-course-preview-offset)) !important;
      }

      .adaptive-full-course-preview-shell .stageContainer {
        top: calc(80px + var(--full-course-preview-offset));
      }
    </style>

    <div class="fixed inset-x-0 top-0 z-[1060]">
      <.template_preview_banner full_course_preview_mode={true} />
    </div>
    """
  end

  attr :container_class, :string, default: "absolute left-4 right-4 z-[45] md:left-6 md:right-6"

  attr :class, :string, default: nil
  attr :static, :boolean, default: false

  def sayg_saved_work_notice(assigns) do
    ~H"""
    <div
      id="sayg_saved_work_notice"
      phx-hook="ScoreAsYouGoSavedWorkNotice"
      data-sayg-saved-work-static={@static}
      class={[
        "hidden rounded-lg border border-Specially-Tokens-Border-border-input bg-Background-bg-primary px-5 py-4 shadow-md backdrop-blur-sm md:px-8",
        @container_class,
        @class
      ]}
      role="status"
      aria-live="polite"
      aria-atomic="true"
    >
      <div class="flex items-center justify-between gap-4">
        <p
          data-sayg-saved-work-message
          class="text-base font-normal leading-[30px] text-Text-text-high"
        >
        </p>
        <button
          type="button"
          data-sayg-saved-work-dismiss
          class="inline-flex h-8 w-8 shrink-0 items-center justify-center rounded-md text-Icon-icon-default hover:bg-Fill-fill-hover focus:outline-none focus:ring-2 focus:ring-Border-border-active"
          aria-label="Close"
        >
          <Icons.close_sm class="h-5 w-5 stroke-current" />
        </button>
      </div>
    </div>
    """
  end

  attr :return_context, :map, required: true
  attr :preview_active, :boolean, default: true
  attr :view, :atom, values: [:instructor, :student], default: :instructor

  attr :switch_path, :string,
    default: nil,
    doc: "Path that shows the current page in the other view; nil when it has no equivalent."

  attr :static, :boolean,
    default: false,
    doc: "Set on controller-rendered pages, where the selector is initialized without a hook."

  attr :guidance_dismiss_path, :string,
    default: nil,
    doc: "Path that dismisses the selector's first-use guidance; nil when it must not be shown."

  @doc """
  Renders the preview header with the Instructor View / Student Preview selector and the link back
  to the place where the instructor entered the preview.
  """
  def instructor_preview_header(assigns) do
    assigns =
      assign(assigns,
        # The active view is listed first.
        options:
          Enum.sort_by(
            [
              %{view: :instructor, label: "Instructor view"},
              %{view: :student, label: "Student preview"}
            ],
            &(&1.view != assigns.view)
          ),
        current_label: preview_view_label(assigns.view)
      )

    ~H"""
    <header
      :if={@preview_active}
      id="instructor-preview-header"
      data-preview-view={@view}
      class={[
        "h-20 sticky top-0 z-[70] border-b-[3px] bg-Surface-surface-background",
        if(@view == :instructor,
          do: "border-[#a8eed8] dark:border-[#09704f]",
          else: "border-[#bfd2f4] dark:border-[#2957a9]"
        )
      ]}
    >
      <div class="mx-auto flex h-full w-full max-w-[1286px] items-center justify-between gap-4 px-4 sm:px-6">
        <div
          id="preview-view-selector"
          class={[
            "relative",
            if(@guidance_dismiss_path,
              do:
                "[&:has([data-preview-view-guidance])>button]:ring-[4.88px] [&:has([data-preview-view-guidance])>button]:ring-Border-border-bold"
            )
          ]}
          phx-hook={if(!@static, do: "PreviewViewSelector")}
          data-preview-view-selector-static={if(@static, do: "true")}
        >
          <button
            id="preview-view-selector-trigger"
            type="button"
            data-preview-view-trigger
            aria-haspopup="listbox"
            aria-expanded="false"
            phx-mounted={JS.ignore_attributes("aria-expanded")}
            aria-controls="preview-view-selector-options"
            aria-label={"View: #{@current_label}"}
            aria-describedby={if(@guidance_dismiss_path, do: "preview-view-guidance-message")}
            class={
              [
                "group inline-flex h-[35px] items-center gap-1.5 rounded-lg border border-transparent px-2.5 focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-Border-border-focus",
                # Hover and open states follow the design prototype, which only defines light mode.
                if(@view == :instructor,
                  do:
                    "bg-[#a8eed8] text-Text-text-high hover:border-[#218358] hover:bg-[#8de3ca] aria-expanded:border-[#218358] aria-expanded:bg-[#8de3ca] dark:bg-[#09704f] dark:hover:border-transparent dark:hover:bg-[#09704f] dark:aria-expanded:border-transparent dark:aria-expanded:bg-[#09704f]",
                  else:
                    "bg-[#bfd2f4] text-Text-text-high hover:border-[#4b8fd5] hover:bg-[#a9c2ed] aria-expanded:border-[#4b8fd5] aria-expanded:bg-[#a9c2ed] dark:bg-[#2957a9] dark:text-white dark:hover:border-transparent dark:hover:bg-[#2957a9] dark:aria-expanded:border-transparent dark:aria-expanded:bg-[#2957a9]"
                )
              ]
            }
          >
            <Icons.growing_bars
              :if={@view == :instructor}
              class="w-6 h-6"
              stroke_class="stroke-current"
              stroke_width="1.5"
            />
            <%!-- graduation_cap draws on a 39px-wide grid: 3.25 renders a 2px stroke at 24px. --%>
            <Icons.graduation_cap
              :if={@view == :student}
              class="w-6 h-6"
              stroke="stroke-current"
              stroke_width="3.25"
            />
            <span class="whitespace-nowrap font-['Open_Sans'] text-base font-semibold leading-6">
              {@current_label}
            </span>
            <Icons.chevron_down
              variant="stroke"
              view_box="0 0 24 24"
              path="M6 9L12 15L18 9"
              stroke_width="2"
              width="24"
              height="24"
              class="text-current motion-safe:transition-transform group-aria-expanded:rotate-180"
            />
          </button>
          <ul
            id="preview-view-selector-options"
            role="listbox"
            aria-label="Select view"
            phx-mounted={JS.ignore_attributes("class")}
            class="hidden absolute left-0 right-0 top-full z-[70] mt-1 flex flex-col gap-2 rounded-md border border-Specially-Tokens-Border-border-input bg-Specially-Tokens-Fill-fill-input px-2 py-1"
          >
            <li
              :for={option <- @options}
              id={"preview-view-option-#{option.view}"}
              role="option"
              tabindex="-1"
              aria-selected={to_string(option.view == @view)}
              aria-disabled={if(option.view != @view and is_nil(@switch_path), do: "true")}
              data-label={option.label}
              data-href={if(option.view != @view, do: @switch_path)}
              class="-m-1 grid cursor-pointer grid-cols-[16px_minmax(0,1fr)_16px] items-center rounded-md p-1 text-Text-text-high hover:bg-Fill-fill-hover focus:outline-none focus-visible:outline focus-visible:outline-2 focus-visible:outline-Border-border-focus aria-disabled:cursor-not-allowed aria-disabled:opacity-50 aria-disabled:hover:bg-transparent"
            >
              <%!-- These widths render the 1.5px stroke of the 16px Figma icons. --%>
              <Icons.growing_bars
                :if={option.view == :instructor}
                class="w-4 h-4"
                stroke_class="stroke-current"
                stroke_width="2.25"
              />
              <Icons.graduation_cap
                :if={option.view == :student}
                class="w-4 h-4"
                stroke="stroke-current"
                stroke_width="3.65"
              />
              <span class="min-w-0 py-0.5 pl-2 pr-2.5 font-['Open_Sans'] text-sm leading-4">
                {option.label}
              </span>
              <Icons.checkmark :if={option.view == @view} class="w-4 h-4" />
            </li>
          </ul>
          <%!-- phx-update="ignore" keeps later patches from restoring a dismissed guidance. --%>
          <div :if={@guidance_dismiss_path} id="preview-view-guidance" phx-update="ignore">
            <%!-- The shadow is invisible in dark mode, so a border outlines the box and its arrow. --%>
            <div
              data-preview-view-guidance
              data-dismiss-path={@guidance_dismiss_path}
              class="absolute left-0 top-full z-[60] mt-4 flex w-max max-w-[calc(100vw-5rem)] items-center gap-3 rounded-[10px] border-Border-border-default bg-Surface-surface-background dark:border px-3 py-2 drop-shadow-[0px_8px_12px_#0f172a38] lg:left-full lg:top-1/2 lg:ml-[23px] lg:mt-0 lg:min-w-[452px] lg:-translate-y-1/2"
            >
              <span
                aria-hidden="true"
                class="absolute -top-1.5 left-6 h-3 w-3 rotate-45 border-Border-border-default bg-Surface-surface-background dark:border-l dark:border-t dark:lg:border-b dark:lg:border-t-0 lg:-left-1.5 lg:top-1/2 lg:-translate-y-1/2"
              >
              </span>
              <p
                id="preview-view-guidance-message"
                class="relative m-0 font-['Open_Sans'] text-sm leading-5 text-Text-text-high lg:whitespace-nowrap"
              >
                Switch between instructor view and student preview.
              </p>
              <button
                type="button"
                data-preview-view-guidance-dismiss
                aria-label="Dismiss preview guidance"
                class="relative min-h-[24px] rounded-sm font-['Open_Sans'] text-base font-bold leading-6 text-Text-text-button underline hover:text-Text-text-button-hover focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-Fill-Buttons-fill-primary"
              >
                Dismiss
              </button>
            </div>
          </div>
          <span
            id="preview-view-selector-status"
            data-preview-view-status
            phx-update="ignore"
            class="sr-only"
            role="status"
            aria-live="polite"
            aria-atomic="true"
          >
          </span>
        </div>

        <.link
          id="instructor-preview-return"
          href={@return_context.path}
          class="min-w-0 max-w-[60%] truncate font-['Open_Sans'] text-sm font-bold leading-4 text-Text-text-button hover:no-underline"
        >
          {@return_context.label}
        </.link>
      </div>
    </header>
    """
  end

  defp preview_header?(%{preview_header: preview_header}) when is_boolean(preview_header),
    do: preview_header

  defp preview_header?(assigns), do: assigns[:instructor_view] == true

  defp preview_view_label(:instructor), do: "Instructor view"
  defp preview_view_label(:student), do: "Student preview"

  @doc """
  Returns the Return link (`%{path: path, label: label}`) for the preview header: the resolved
  `instructor_preview_return` when present, or the section's Instructor Dashboard fallback.
  """
  def preview_return_context(assigns) do
    case Map.get(assigns, :instructor_preview_return) do
      %{path: path, label: label}
      when is_binary(path) and path != "" and is_binary(label) and label != "" ->
        %{path: path, label: label}

      _ ->
        preview_fallback_context(assigns)
    end
  end

  attr(:section, Section, default: nil)
  attr(:project, Project, default: nil)
  attr(:resource_title, :string, default: nil)
  attr(:instructor_view, :boolean)

  attr :rest, :global, include: ~w(class)

  def title(assigns) do
    ~H"""
    <span :if={@resource_title} class={["text-2xl text-bold", @rest[:class]]}>
      {@resource_title}
    </span>
    <span :if={@section} class={["text-2xl text-bold", @rest[:class]]}>
      {@section.title}
    </span>
    <span :if={@project} class={["text-2xl text-bold", @rest[:class]]}>
      {@project.title}
    </span>
    """
  end

  attr(:ctx, SessionContext)
  attr(:is_admin, :boolean, required: true)
  attr(:section, Section, default: nil)
  attr(:active_tab, :atom)
  attr(:sidebar_expanded, :boolean, default: true)
  attr(:notes_enabled, :boolean, default: false)
  attr(:discussions_enabled, :boolean, default: false)
  attr(:instructor_view, :boolean)
  attr(:has_scheduled_resources?, :boolean, required: true)
  attr :notification_badges, :map, default: %{}
  attr(:instructor_preview_return, :map, default: nil)

  attr(:preview_header, :boolean,
    default: nil,
    doc: "Whether the preview header is rendered above the page. Defaults to `instructor_view`."
  )

  def sidebar_nav(assigns) do
    ~H"""
    <div class="sticky top-0">
      <% header_height = if preview_header?(assigns), do: "136px", else: "56px" %>
      <nav
        id="desktop-nav-menu"
        style={"--header-height: #{header_height}; --toggler-button-height: 24px; --main-links-height: 190px; --footer-buttons-height: 110px; "}
        class={["
        transition-all
        duration-100
        z-50
        w-full
        hidden
        h-[100vh]
        scrollbar-hide
        md:flex
        flex-col
        justify-between
        md:w-[200px]
        shadow-sm
        bg-delivery-navbar
        dark:bg-delivery-navbar-dark
      ", if(!@sidebar_expanded, do: "md:!w-[60px]")]}
        aria-expanded={"#{@sidebar_expanded}"}
      >
        <div class="w-full mt-[var(--header-height)]">
          <.sidebar_toggler
            active={@active_tab}
            section={@section}
            instructor_view={@instructor_view}
            sidebar_expanded={@sidebar_expanded}
            instructor_preview_return={@instructor_preview_return}
          />
          <.sidebar_links
            active_tab={@active_tab}
            section={@section}
            instructor_view={@instructor_view}
            sidebar_expanded={@sidebar_expanded}
            instructor_preview_return={@instructor_preview_return}
            notes_enabled={@notes_enabled}
            discussions_enabled={@discussions_enabled}
            notification_badges={@notification_badges}
            has_scheduled_resources?={@has_scheduled_resources?}
            platform="desktop"
          />
        </div>
        <div class="p-2 flex-col justify-center items-center gap-4 inline-flex">
          <.tech_support_button id="tech_support_sidebar_nav" show_text={@sidebar_expanded} />
          <.exit_course_button
            :if={is_independent_learner?(@ctx.user)}
            sidebar_expanded={@sidebar_expanded}
          />
        </div>
      </nav>
      <nav
        id="mobile-nav-menu"
        class={
          [
            "fixed inset-x-0 bottom-0 z-50 hidden md:hidden flex-col shadow-sm bg-delivery-navbar dark:bg-delivery-navbar-dark",
            # The menu sits under the sticky headers, so it starts below the preview header.
            if(preview_header?(assigns),
              do: "top-20 h-[calc(100dvh-80px)]",
              else: "top-0 h-[100dvh]"
            )
          ]
        }
        phx-click-away={
          JS.hide(to: "#mobile-nav-menu")
          |> JS.show(to: "#mobile-nav-open")
          |> JS.hide(to: "#mobile-nav-close")
        }
      >
        <div class="border-b border-Border-border-subtle h-14 px-3 flex items-center gap-3">
          <.link
            :if={@section}
            id="mobile_header_logo_button"
            navigate={
              logo_link_path(
                @instructor_view,
                @section,
                @ctx.user,
                @sidebar_expanded,
                @is_admin,
                @instructor_preview_return
              )
            }
            class="shrink-0"
          >
            <.logo_img section={@section} />
          </.link>
          <div class="flex-1 min-w-0 text-sm text-Text-text-low truncate">
            {if @section, do: @section.title, else: ""}
          </div>
          <button
            class="p-2"
            aria-label="Close menu"
            phx-click={
              JS.hide(to: "#mobile-nav-menu")
              |> JS.show(to: "#mobile-nav-open")
              |> JS.hide(to: "#mobile-nav-close")
            }
          >
            <i class="fa-solid fa-xmark"></i>
          </button>
        </div>
        <div class="flex-1 flex flex-col justify-between px-3 py-2 overflow-y-auto">
          <div class="flex flex-col gap-2">
            <.sidebar_links
              active_tab={@active_tab}
              section={@section}
              instructor_view={@instructor_view}
              sidebar_expanded={@sidebar_expanded}
              instructor_preview_return={@instructor_preview_return}
              notes_enabled={@notes_enabled}
              discussions_enabled={@discussions_enabled}
              has_scheduled_resources?={@has_scheduled_resources?}
              platform="mobile"
            />
          </div>
          <div class="flex flex-col gap-2 pt-4">
            <.tech_support_button id="mobile-tech-support" class="w-full" />
            <.exit_course_button id="mobile_exit_course_button" />
          </div>
        </div>
        <div class="border-t border-Border-border-subtle px-3 py-4 flex items-center justify-between">
          <div class="flex items-center gap-3 min-w-0">
            <UserAccount.menu
              id="mobile-user-account-menu-sidebar"
              ctx={@ctx}
              is_admin={@is_admin}
              section={@section}
              class="h-10 w-10"
              dropdown_class="!top-auto !bottom-14 right-0 border"
            />
            <div class="text-sm text-Text-text-low truncate">
              {user_name(@ctx)}
            </div>
          </div>
          <.link href={~p"/users/settings"} class="p-2" aria-label="Settings">
            <Icons.adjustments />
          </.link>
        </div>
      </nav>
    </div>
    """
  end

  attr(:section, Section, default: nil)
  attr(:active, :atom, required: true, doc: "The current selected menu link")
  attr(:instructor_view, :boolean)
  attr(:notification_badges, :map, default: %{})
  attr(:sidebar_expanded, :boolean, default: true)
  attr(:instructor_preview_return, :map, default: nil)

  def sidebar_toggler(assigns) do
    ~H"""
    <button
      data-role="toggle sidebar"
      phx-click={
        JS.patch(
          path_for(
            @active,
            @section,
            @instructor_view,
            !@sidebar_expanded,
            @instructor_preview_return
          )
        )
        |> JS.dispatch("click", to: "button[data-role='update-sidebar-state-on-react']")
      }
      title={if @sidebar_expanded, do: "Minimize", else: "Expand"}
      class="flex items-center justify-center ml-auto w-6 h-6 bg-zinc-400 bg-opacity-20 hover:bg-opacity-40 rounded-tl-[52px] rounded-bl-[52px]"
    >
      <div class={if !@sidebar_expanded, do: "rotate-180"}>
        <Icons.left_chevron />
      </div>
    </button>
    """
  end

  attr(:instructor_view, :boolean)
  attr(:sidebar_expanded, :boolean)
  attr(:active_workspace, :atom)
  attr(:active_view, :atom, default: nil)
  attr(:resource_slug, :string, default: nil)
  attr(:uri, :string, default: "")

  def workspace_sidebar_toggler(assigns) do
    ~H"""
    <button
      data-role="toggle sidebar"
      phx-click={
        JS.patch(toggled_workspace_path(@sidebar_expanded, @uri))
        |> JS.hide(to: "div[data-role='expandable_submenu']")
        |> JS.dispatch("click", to: "button[data-role='update-sidebar-state-on-react']")
      }
      title={if @sidebar_expanded, do: "Minimize", else: "Expand"}
      aria-label={if @sidebar_expanded, do: "Minimize sidebar", else: "Expand sidebar"}
      class="flex items-center justify-center ml-auto w-6 h-6 bg-zinc-400 bg-opacity-20 hover:bg-opacity-40 rounded-tl-[52px] rounded-bl-[52px]"
    >
      <div class={if !@sidebar_expanded, do: "rotate-180"} aria-hidden="true">
        <Icons.left_chevron />
      </div>
    </button>
    """
  end

  attr(:ctx, SessionContext)
  attr(:is_admin, :boolean, required: true)
  attr(:active_workspace, :atom)
  attr(:active_view, :atom, default: nil)
  attr(:sidebar_expanded, :boolean)
  attr(:instructor_view, :boolean)
  attr(:section, Section, default: nil)
  attr(:project, Project, default: nil)
  attr(:resource_title, :string)
  attr(:resource_slug, :string)
  attr(:active_tab, :atom)
  attr(:uri, :string, default: "")
  attr(:notification_badges, :map, default: %{})

  def workspace_sidebar_nav(assigns) do
    ~H"""
    <div class="sticky top-0">
      <nav
        id="desktop-workspace-nav-menu"
        style="--header-height: 56px; --toggler-button-height: 24px; --main-links-height: 190px; --footer-buttons-height: 110px; "
        class={["
        transition-all
        duration-100
        z-50
        w-full
        hidden
        h-[100vh]
        scrollbar-hide
        md:flex
        flex-col
        justify-between
        md:w-[200px]
        shadow-sm
        bg-delivery-navbar
        dark:bg-delivery-navbar-dark
      ", if(!@sidebar_expanded, do: "md:!w-[60px]")]}
        aria-expanded={"#{@sidebar_expanded}"}
      >
        <div class="w-full mt-[var(--header-height)]">
          <.workspace_sidebar_toggler
            active_workspace={@active_workspace}
            active_view={@active_view}
            instructor_view={@instructor_view}
            sidebar_expanded={@sidebar_expanded}
            resource_slug={@resource_slug}
            uri={@uri}
          />
          <div class="h-[var(--main-links-height)]">
            <div class="h-[24px]">
              <span
                :if={@sidebar_expanded}
                class="text-[14px] font-bold ml-5 dark:text-[#B8B4BF] text-[#353740] tracking-[-1%] leading-6"
              >
                WORKSPACE
              </span>
            </div>
            <.workspace_sidebar_links
              instructor_view={@instructor_view}
              sidebar_expanded={@sidebar_expanded}
              active_workspace={@active_workspace}
            />
            <div :if={!@sidebar_expanded && @resource_slug} class="flex justify-center">
              <OliWeb.Icons.line_32 />
            </div>
            <WorkspaceUtils.title
              sidebar_expanded={@sidebar_expanded}
              resource_title={@resource_title}
            />
          </div>
          <WorkspaceUtils.sub_menu
            :if={@resource_slug}
            hierarchy={WorkspaceUtils.hierarchy(@active_workspace, @project)}
            resource_slug={@resource_slug}
            resource_title={@resource_title}
            sidebar_expanded={@sidebar_expanded}
            active_view={@active_view}
            active_workspace={@active_workspace}
            notification_badges={@notification_badges}
          />
        </div>
        <div class="p-2 flex-col justify-center items-center gap-4 inline-flex h-[var(--footer-buttons-height)]">
          <.tech_support_button id="tech_support_workspace_sidebar_nav" show_text={@sidebar_expanded} />
          <.exit_workspace_button
            :if={@resource_slug}
            sidebar_expanded={@sidebar_expanded}
            title={if @active_workspace == :course_author, do: "Exit Project", else: "Exit Section"}
            target_workspace={@active_workspace}
          />
        </div>
      </nav>
      <nav
        id="mobile-nav-menu"
        class="
        fixed
        inset-0
        z-50
        hidden
        md:hidden
        flex-col
        h-[100dvh]
        shadow-sm
        bg-delivery-navbar
        dark:bg-delivery-navbar-dark
      "
        phx-click-away={
          JS.hide(to: "#mobile-nav-menu")
          |> JS.show(to: "#mobile-nav-open")
          |> JS.hide(to: "#mobile-nav-close")
        }
      >
        <div class="border-b border-Border-border-subtle h-14 px-3 flex items-center gap-3">
          <.link
            id="mobile_workspace_logo_button"
            navigate={
              logo_link_path(
                @instructor_view,
                nil,
                @ctx.user,
                @sidebar_expanded,
                @is_admin,
                nil
              )
            }
            class="shrink-0"
          >
            <.logo_img />
          </.link>
          <div class="flex-1 min-w-0 text-sm text-Text-text-low truncate">
            {if @resource_title, do: @resource_title, else: "Workspace"}
          </div>
          <button
            class="p-2"
            aria-label="Close menu"
            phx-click={
              JS.hide(to: "#mobile-nav-menu")
              |> JS.show(to: "#mobile-nav-open")
              |> JS.hide(to: "#mobile-nav-close")
            }
          >
            <i class="fa-solid fa-xmark"></i>
          </button>
        </div>
        <div class="flex-1 flex flex-col justify-between px-3 py-2 overflow-y-auto">
          <div class="flex flex-col gap-2">
            <.workspace_sidebar_links
              instructor_view={@instructor_view}
              sidebar_expanded={@sidebar_expanded}
              active_workspace={@active_workspace}
              platform="mobile"
            />
          </div>
          <div class="flex flex-col gap-2 pt-4">
            <.tech_support_button id="mobile-tech-support-workspace" class="w-full" />
            <.exit_workspace_button
              :if={@section}
              id="mobile_exit_workspace_button"
              sidebar_expanded={true}
              target_workspace={@active_workspace || :student}
            />
          </div>
        </div>
        <div class="border-t border-Border-border-subtle px-3 py-4 flex items-center justify-between">
          <div class="flex items-center gap-3 min-w-0">
            <UserAccount.menu
              id="mobile-user-account-menu-workspace-sidebar"
              ctx={@ctx}
              is_admin={@is_admin}
              class="h-10 w-10"
              dropdown_class="!top-auto !bottom-14 right-0 border"
            />
            <div class="text-sm text-Text-text-low truncate">
              {user_name(@ctx)}
            </div>
          </div>
          <.link href={~p"/users/settings"} class="p-2" aria-label="Settings">
            <Icons.adjustments />
          </.link>
        </div>
      </nav>
    </div>
    """
  end

  attr(:instructor_view, :boolean)
  attr(:sidebar_expanded, :boolean)
  attr(:active_workspace, :atom)
  attr(:platform, :string, default: "desktop")

  def workspace_sidebar_links(assigns) do
    ~H"""
    <div class="w-full p-2 flex-col justify-center gap-2 items-center inline-flex">
      <.nav_link
        id={"#{@platform}_course_author_workspace_nav_link"}
        href={path_for_workspace(:course_author, @sidebar_expanded)}
        is_active={@active_workspace == :course_author}
        sidebar_expanded={@sidebar_expanded}
        aria_label={if !@sidebar_expanded, do: "Course Author"}
        on_active_bg="bg-[#F4CFFF] hover:!bg-[#F4CFFF] dark:bg-[#7E2899] dark:hover:!bg-[#7E2899]"
      >
        <:icon>
          <Icons.writing_pencil is_active={@active_workspace == :course_author} />
        </:icon>
        <:text>Course Author</:text>
      </.nav_link>

      <.nav_link
        id={"#{@platform}_instructor_workspace_nav_link"}
        href={path_for_workspace(:instructor, @sidebar_expanded)}
        is_active={@active_workspace == :instructor}
        sidebar_expanded={@sidebar_expanded}
        aria_label={if !@sidebar_expanded, do: "Instructor"}
        on_active_bg="bg-[#A8EED8] hover:!bg-[#A8EED8] dark:bg-[#086F4E] dark:hover:!bg-[#086F4E]"
      >
        <:icon>
          <Icons.growing_bars is_active={@active_workspace == :instructor} />
        </:icon>
        <:text>Instructor</:text>
      </.nav_link>

      <.nav_link
        id={"#{@platform}_student_workspace_nav_link"}
        href={path_for_workspace(:student, @sidebar_expanded)}
        is_active={@active_workspace == :student}
        sidebar_expanded={@sidebar_expanded}
        aria_label={if !@sidebar_expanded, do: "Student"}
        on_active_bg="bg-[#AAC3F0]/75 hover:!bg-[#AAC3F0]/75 dark:bg-[#2957A9] dark:hover:!bg-[#2957A9]"
      >
        <:icon>
          <Icons.graduation_cap
            is_active={@active_workspace == :student}
            stroke="stroke-[#757682] dark:stroke-[#BAB8BF]"
          />
        </:icon>
        <:text>Student</:text>
      </.nav_link>
    </div>
    """
  end

  attr(:section, Section, default: nil)
  attr(:active_tab, :atom)
  attr(:instructor_view, :boolean)
  attr(:sidebar_expanded, :boolean, default: true)
  attr(:notes_enabled, :boolean, default: true)
  attr(:discussions_enabled, :boolean, default: true)
  attr(:has_scheduled_resources?, :boolean, default: false)
  attr(:notification_badges, :map, default: %{})
  attr(:platform, :string, default: "desktop")
  attr(:instructor_preview_return, :map, default: nil)

  def sidebar_links(assigns) do
    ~H"""
    <div class="w-full p-2 flex-col justify-center items-center gap-4 inline-flex">
      <.nav_link
        id={"#{@platform}_home_nav_link"}
        href={
          path_for(:index, @section, @instructor_view, @sidebar_expanded, @instructor_preview_return)
        }
        is_active={@active_tab == :index}
        sidebar_expanded={@sidebar_expanded}
        aria_label="Home"
      >
        <:icon><Icons.home is_active={@active_tab == :index} /></:icon>
        <:text>Home</:text>
      </.nav_link>

      <.nav_link
        id={"#{@platform}_learn_nav_link"}
        href={
          path_for(:learn, @section, @instructor_view, @sidebar_expanded, @instructor_preview_return)
        }
        is_active={@active_tab == :learn}
        sidebar_expanded={@sidebar_expanded}
        aria_label="Learn"
      >
        <:icon><Icons.learn is_active={@active_tab == :learn} /></:icon>
        <:text>Learn</:text>
      </.nav_link>

      <.nav_link
        :if={@has_scheduled_resources?}
        id={"#{@platform}_schedule_nav_link"}
        href={
          path_for(
            :schedule,
            @section,
            @instructor_view,
            @sidebar_expanded,
            @instructor_preview_return
          )
        }
        is_active={@active_tab == :schedule}
        sidebar_expanded={@sidebar_expanded}
        aria_label="Schedule"
      >
        <:icon><Icons.schedule is_active={@active_tab == :schedule} /></:icon>
        <:text>Schedule</:text>
      </.nav_link>

      <.nav_link
        :if={@discussions_enabled || (@notes_enabled && not @instructor_view)}
        id={"#{@platform}_discussions_nav_link"}
        href={
          path_for(
            :discussions,
            @section,
            @instructor_view,
            @sidebar_expanded,
            @instructor_preview_return
          )
        }
        is_active={@active_tab == :discussions}
        sidebar_expanded={@sidebar_expanded}
        badge={Map.get(@notification_badges, :discussions)}
        aria_label="Notes"
      >
        <:icon><Icons.discussions is_active={@active_tab == :discussions} /></:icon>
        <:text>Notes</:text>
      </.nav_link>

      <.nav_link
        :if={section_has_assignments?(@section.id)}
        id={"#{@platform}_assignments_nav_link"}
        href={
          path_for(
            :assignments,
            @section,
            @instructor_view,
            @sidebar_expanded,
            @instructor_preview_return
          )
        }
        is_active={@active_tab == :assignments}
        sidebar_expanded={@sidebar_expanded}
        aria_label="Assignments"
      >
        <:icon><Icons.assignments is_active={@active_tab == :assignments} /></:icon>
        <:text>Assignments</:text>
      </.nav_link>

      <.nav_link
        :if={@section.contains_explorations}
        id={"#{@platform}_explorations_nav_link"}
        href={
          path_for(
            :explorations,
            @section,
            @instructor_view,
            @sidebar_expanded,
            @instructor_preview_return
          )
        }
        is_active={@active_tab == :explorations}
        sidebar_expanded={@sidebar_expanded}
      >
        <:icon><Icons.explorations is_active={@active_tab == :explorations} /></:icon>
        <:text>Explorations</:text>
      </.nav_link>

      <.nav_link
        :if={@section.contains_deliberate_practice}
        id={"#{@platform}_practice_nav_link"}
        href={
          path_for(
            :practice,
            @section,
            @instructor_view,
            @sidebar_expanded,
            @instructor_preview_return
          )
        }
        is_active={@active_tab == :practice}
        sidebar_expanded={@sidebar_expanded}
      >
        <:icon><Icons.practice is_active={@active_tab == :practice} /></:icon>
        <:text>Practice</:text>
      </.nav_link>
    </div>
    """
  end

  defp toggled_workspace_path(sidebar_expanded, uri) do
    url_params_updated = toggle_sidebar_in_params(uri, sidebar_expanded)
    url_path = uri |> URI.parse() |> Map.get(:path)
    "#{url_path}?#{url_params_updated}"
  end

  defp toggle_sidebar_in_params(uri, sidebar_expanded) do
    uri
    |> URI.parse()
    |> Map.get(:query, "")
    |> case do
      nil -> %{}
      query -> URI.decode_query(query)
    end
    |> Map.merge(%{"sidebar_expanded" => "#{!sidebar_expanded}"})
    |> Phoenix.VerifiedRoutes.__encode_query__()
  end

  defp path_for_workspace(target_workspace, sidebar_expanded) do
    url_params = %{
      sidebar_expanded: sidebar_expanded
    }

    case target_workspace do
      :course_author -> ~p"/workspaces/course_author?#{url_params}"
      :instructor -> ~p"/workspaces/instructor?#{url_params}"
      :student -> ~p"/workspaces/student?#{url_params}"
    end
  end

  defp path_for(
         :index,
         %Section{slug: section_slug},
         instructor_view,
         sidebar_expanded,
         preview_return
       ) do
    if instructor_view do
      ~p"/sections/#{section_slug}/instructor?#{preview_shell_params(sidebar_expanded, preview_return)}"
    else
      ~p"/sections/#{section_slug}?#{preview_shell_params(sidebar_expanded, preview_return)}"
    end
  end

  defp path_for(:index, _section, _instructor_view, _sidebar_expanded, _preview_return) do
    "#"
  end

  defp path_for(
         :learn,
         %Section{slug: section_slug},
         instructor_view,
         sidebar_expanded,
         preview_return
       ) do
    if instructor_view do
      ~p"/sections/#{section_slug}/instructor/learn?#{preview_shell_params(sidebar_expanded, preview_return)}"
    else
      ~p"/sections/#{section_slug}/learn?#{preview_shell_params(sidebar_expanded, preview_return)}"
    end
  end

  defp path_for(:learn, _section, _instructor_view, _sidebar_expanded, _preview_return) do
    "#"
  end

  defp path_for(
         :discussions,
         %Section{slug: section_slug},
         instructor_view,
         sidebar_expanded,
         preview_return
       ) do
    if instructor_view do
      ~p"/sections/#{section_slug}/instructor/discussions?#{preview_shell_params(sidebar_expanded, preview_return)}"
    else
      ~p"/sections/#{section_slug}/discussions?#{preview_shell_params(sidebar_expanded, preview_return)}"
    end
  end

  defp path_for(:discussions, _section, _instructor_view, _sidebar_expanded, _preview_return) do
    "#"
  end

  defp path_for(
         :assignments,
         %Section{slug: section_slug},
         instructor_view,
         sidebar_expanded,
         preview_return
       ) do
    if instructor_view do
      ~p"/sections/#{section_slug}/instructor/assignments?#{preview_shell_params(sidebar_expanded, preview_return)}"
    else
      ~p"/sections/#{section_slug}/assignments?#{preview_shell_params(sidebar_expanded, preview_return)}"
    end
  end

  defp path_for(:assignments, _section, _instructor_view, _sidebar_expanded, _preview_return) do
    "#"
  end

  defp path_for(
         :schedule,
         %Section{slug: section_slug},
         instructor_view,
         sidebar_expanded,
         preview_return
       ) do
    if instructor_view do
      ~p"/sections/#{section_slug}/instructor/student_schedule?#{preview_shell_params(sidebar_expanded, preview_return)}"
    else
      ~p"/sections/#{section_slug}/student_schedule?#{preview_shell_params(sidebar_expanded, preview_return)}"
    end
  end

  defp path_for(:schedule, _section, _instructor_view, _sidebar_expanded, _preview_return) do
    "#"
  end

  defp path_for(
         :explorations,
         %Section{slug: section_slug},
         instructor_view,
         sidebar_expanded,
         preview_return
       ) do
    if instructor_view do
      ~p"/sections/#{section_slug}/instructor/explorations?#{preview_shell_params(sidebar_expanded, preview_return)}"
    else
      ~p"/sections/#{section_slug}/explorations?#{preview_shell_params(sidebar_expanded, preview_return)}"
    end
  end

  defp path_for(:explorations, _section, _instructor_view, _sidebar_expanded, _preview_return) do
    "#"
  end

  defp path_for(
         :practice,
         %Section{slug: section_slug},
         instructor_view,
         sidebar_expanded,
         preview_return
       ) do
    if instructor_view do
      ~p"/sections/#{section_slug}/instructor/practice?#{preview_shell_params(sidebar_expanded, preview_return)}"
    else
      ~p"/sections/#{section_slug}/practice?#{preview_shell_params(sidebar_expanded, preview_return)}"
    end
  end

  defp path_for(:practice, _section, _instructor_view, _sidebar_expanded, _preview_return) do
    "#"
  end

  defp path_for(_, _, _, _, _), do: "#"

  attr :href, :string, required: true
  attr :is_active, :boolean, required: true
  slot :text, required: true
  slot :icon, required: true
  attr :sidebar_expanded, :boolean, default: true
  attr :id, :string
  attr :badge, :integer, default: nil
  attr :on_active_bg, :string, default: "bg-zinc-400 bg-opacity-20"
  attr :navigation_type, :string, default: "navigate"
  attr :aria_label, :string, default: nil

  def nav_link(%{navigation_type: "navigate"} = assigns) do
    ~H"""
    <.link
      id={@id}
      navigate={@href}
      aria-label={@aria_label}
      class={["w-full h-[35px] flex-col justify-center items-center flex hover:no-underline"]}
    >
      <.nav_link_content {assigns} />
    </.link>
    """
  end

  def nav_link(%{navigation_type: "href"} = assigns) do
    ~H"""
    <.link
      id={@id}
      href={@href}
      aria-label={@aria_label}
      class={["w-full h-[35px] flex-col justify-center items-center flex hover:no-underline"]}
    >
      <.nav_link_content {assigns} />
    </.link>
    """
  end

  def nav_link_content(assigns) do
    ~H"""
    <div class={[
      "relative w-full h-9 px-3 py-3 dark:hover:bg-[#141416] hover:bg-zinc-400/10 rounded-lg justify-start items-center gap-3 inline-flex",
      if(@is_active,
        do: @on_active_bg
      )
    ]}>
      <div class="w-5 h-5 flex items-center justify-center" aria-hidden="true">
        {render_slot(@icon)}
      </div>
      <div
        :if={@sidebar_expanded}
        class={[
          "text-[#353740] dark:text-[#BAB8BF] text-sm font-medium tracking-tight flex flex-row justify-between",
          if(@is_active, do: "!font-semibold dark:!text-white !text-[#353740]")
        ]}
      >
        <div class="whitespace-nowrap">
          {render_slot(@text)}
        </div>

        <%= if @badge do %>
          <div>
            <.badge variant={:primary} class="ml-2">{@badge}</.badge>
          </div>
        <% end %>
      </div>
    </div>
    """
  end

  attr(:section, Section, default: nil)

  def logo_img(assigns) do
    assigns =
      assigns
      |> assign(:logo_src, Branding.brand_logo_url(assigns[:section]))
      |> assign(:logo_src_dark, Branding.brand_logo_url_dark(assigns[:section]))

    ~H"""
    <img
      src={@logo_src}
      class="inline-block dark:hidden max-h-9 max-w-full w-auto object-contain object-left"
      alt="OLI Torus logo"
    />
    <img
      src={@logo_src_dark}
      class="hidden dark:inline-block max-h-9 max-w-full w-auto object-contain object-left"
      alt="OLI Torus logo"
    />
    """
  end

  attr :id, :string, default: "exit_workspace_button"
  attr :sidebar_expanded, :boolean, default: true
  attr :target_workspace, :atom, default: :student_workspace

  def exit_course_button(assigns) do
    ~H"""
    <.link
      id={@id}
      navigate={~p"/workspaces/student?#{%{sidebar_expanded: @sidebar_expanded}}"}
      class="w-full h-11 flex-col justify-center items-center flex hover:no-underline text-black/70 hover:text-black/90 dark:text-gray-400 hover:dark:text-white"
    >
      <div class="w-full h-9 px-3 py-3 bg-zinc-400 bg-opacity-20 hover:bg-opacity-40 rounded-lg justify-start items-center gap-3 inline-flex">
        <div class="w-5 h-5 flex items-center justify-center"><Icons.exit /></div>
        <div :if={@sidebar_expanded} class="text-sm font-medium tracking-tight whitespace-nowrap">
          Exit Course
        </div>
        <span :if={!@sidebar_expanded} class="sr-only">Exit Course</span>
      </div>
    </.link>
    """
  end

  attr :id, :string, default: "exit_course_button"
  attr :sidebar_expanded, :boolean, default: true
  attr :target_workspace, :atom, default: :student
  attr :title, :string, default: "Exit Course"

  def exit_workspace_button(assigns) do
    base_module =
      case assigns.target_workspace do
        :course_author -> OliWeb.Workspaces.CourseAuthor.IndexLive
        :instructor -> OliWeb.Workspaces.Instructor.IndexLive
        :student -> OliWeb.Workspaces.Student
        _ -> raise "Unknown workspace: #{assigns.active_workspace}"
      end

    assigns = assign(assigns, base_module: base_module)

    ~H"""
    <.link
      id={@id}
      navigate={Routes.live_path(OliWeb.Endpoint, @base_module, sidebar_expanded: @sidebar_expanded)}
      class="w-full h-11 flex-col justify-center items-center flex hover:no-underline text-black/70 hover:text-black/90 dark:text-gray-400 hover:dark:text-white stroke-black/70 hover:stroke-black/90 dark:stroke-[#B8B4BF] hover:dark:stroke-white"
    >
      <div class="w-full h-9 px-3 py-3 bg-zinc-400 bg-opacity-20 hover:bg-opacity-40 rounded-lg justify-start items-center gap-3 inline-flex">
        <div class="w-5 h-5 flex items-center justify-center"><Icons.exit /></div>
        <div :if={@sidebar_expanded} class="text-sm font-medium tracking-tight whitespace-nowrap">
          {@title}
        </div>
        <span :if={!@sidebar_expanded} class="sr-only">{@title}</span>
      </div>
    </.link>
    """
  end

  attr(:current_page, :map)
  attr(:previous_page, :map)
  attr(:next_page, :map)
  attr(:section_slug, :string)
  attr(:pages_progress, :map, default: %{})
  attr(:request_path, :string)
  attr(:selected_view, :string, doc: "The selected view for the Learn page (gallery or outline)")
  attr(:instructor_view, :boolean, default: false)
  attr(:navigation_params, :map, default: %{})

  def previous_next_nav(assigns) do
    # <.links /> were changed from "navigate" to "href" to force a page reload
    # to fix a bug where the page content would render incorrectly some components
    # (for instance, the popup or the formula component from Oli.Rendering.Content.Html)
    # and the page would not react to interactions after navigation to another page
    # ("working" loader kept spinning after interacting with an activity)
    ~H"""
    <div :if={!is_nil(@current_page)}>
      <div
        id="bottom-bar-wrapper"
        phx-hook="FixedNavigationBar"
        data-trigger-point="200"
        class="group fixed bottom-0 left-1/2 -translate-x-1/2 w-full lg:w-[720px] z-50 h-[10px] lg:h-[74px]"
      >
        <div
          id="bottom-bar"
          class="translate-y-full opacity-0 group-hover:translate-y-0 group-hover:opacity-100 absolute bottom-0 left-1/2 -translate-x-1/2 h-auto lg:h-[74px] shadow-lg bg-white dark:bg-black lg:rounded-tl-[40px] lg:rounded-tr-[40px] flex flex-col lg:flex-row items-center gap-2 lg:gap-3 lg:w-[720px] w-full z-50 transition-all duration-500 ease-in-out px-2 lg:px-0 lg:pb-0"
        >
          <div
            :if={!is_nil(@previous_page) or !is_nil(@next_page)}
            class="flex w-full items-center gap-3 lg:hidden justify-center md:justify-between px-4 my-4"
          >
            <%= if @previous_page do %>
              <.link
                href={
                  resource_navigation_url(
                    @previous_page,
                    @section_slug,
                    assigns[:request_path],
                    assigns[:selected_view],
                    @instructor_view,
                    @navigation_params
                  )
                }
                aria-label="Back"
                class="w-full md:w-[20%] flex items-center justify-center gap-1 rounded-md bg-Fill-Buttons-fill-primary-muted text-Specially-Tokens-Text-text-button-muted py-2 text-sm font-semibold hover:text-Text-text-white hover:no-underline focus-ring-Fill-Buttons-fill-primary"
              >
                <Icons.chevron_right class="rotate-90" />
                <span>Previous</span>
              </.link>
            <% end %>

            <%= if @next_page do %>
              <.link
                href={
                  resource_navigation_url(
                    @next_page,
                    @section_slug,
                    assigns[:request_path],
                    assigns[:selected_view],
                    @instructor_view,
                    @navigation_params
                  )
                }
                aria-label="Next"
                class="w-full md:w-[20%] flex items-center justify-center gap-1 rounded-md bg-Fill-Buttons-fill-primary text-Text-text-white py-2 text-sm font-semibold hover:text-Text-text-white hover:no-underline focus-ring-Fill-Buttons-fill-primary"
              >
                <span>Next</span>
                <Icons.chevron_right class="-rotate-90" />
              </.link>
            <% end %>
          </div>

          <div class="hidden lg:block absolute -left-[114px] z-0">
            <svg
              xmlns="http://www.w3.org/2000/svg"
              width="170"
              height="74"
              viewBox="0 0 170 74"
              fill="none"
            >
              <path
                class="fill-white dark:fill-black"
                d="M170 0H134C107 0 92.5 13 68.5 37C44.5 61 24.2752 74 0 74H170V0Z"
              />
            </svg>
          </div>

          <div
            :if={!is_nil(@previous_page)}
            class="hidden lg:flex grow shrink basis-0 min-w-0 h-10 justify-start items-center z-10"
            data-role="prev_page"
          >
            <div
              class="px-2 lg:px-6 rounded justify-end items-center gap-2 flex"
              tooltip="Previous Page"
            >
              <.link
                aria-label="previous"
                href={
                  resource_navigation_url(
                    @previous_page,
                    @section_slug,
                    assigns[:request_path],
                    assigns[:selected_view],
                    @instructor_view,
                    @navigation_params
                  )
                }
                class="w-[72px] h-10 opacity-90 hover:opacity-100 bg-Fill-Buttons-fill-primary/50 flex items-center justify-center focus-ring-Fill-Buttons-fill-primary"
              >
                <.left_arrow />
              </.link>
            </div>
            <div class="hidden sm:flex flex-row gap-x-1 justify-start items-center grow shrink basis-0 w-0 flex-1 min-w-0 dark:text-white text-xs font-normal overflow-hidden whitespace-nowrap">
              {maybe_add_icon(@previous_page, @pages_progress)}
              <span
                class="block w-0 min-w-0 flex-1 overflow-hidden text-ellipsis whitespace-nowrap"
                title={@previous_page["title"]}
              >
                {@previous_page["title"]}
              </span>
            </div>
          </div>

          <div
            :if={!is_nil(@next_page)}
            class="hidden lg:flex grow shrink basis-0 min-w-0 h-10 justify-end items-center z-10"
            data-role="next_page"
          >
            <div class="px-2 lg:px-6 py-2 rounded flex items-center justify-end gap-6 min-w-0">
              <div class="hidden sm:flex flex-row gap-x-1 justify-end items-center min-w-0 text-right dark:text-white text-xs font-normal overflow-hidden whitespace-nowrap">
                {maybe_add_icon(@next_page, @pages_progress)}
                <span
                  class="block min-w-0 overflow-hidden text-ellipsis whitespace-nowrap"
                  title={@next_page["title"]}
                >
                  {@next_page["title"]}
                </span>
              </div>
              <.link
                aria-label="next"
                href={
                  resource_navigation_url(
                    @next_page,
                    @section_slug,
                    assigns[:request_path],
                    assigns[:selected_view],
                    @instructor_view,
                    @navigation_params
                  )
                }
                class="w-[72px] h-10 opacity-90 hover:opacity-100 bg-Fill-Buttons-fill-primary flex items-center justify-center focus-ring-Fill-Buttons-fill-primary"
              >
                <.right_arrow />
              </.link>
            </div>
          </div>

          <div class="hidden lg:block absolute -right-[114px] z-0">
            <svg
              xmlns="http://www.w3.org/2000/svg"
              width="170"
              height="74"
              viewBox="0 0 170 74"
              fill="none"
            >
              <path
                class="fill-white dark:fill-black"
                d="M0 0H36C63 0 77.5 13 101.5 37C125.5 61 145.725 74 170 74H0V0Z"
              />
            </svg>
          </div>
        </div>
      </div>
    </div>
    """
  end

  defp resource_navigation_url(
         %{"id" => resource_id, "slug" => slug, "type" => type, "level" => level},
         section_slug,
         request_path,
         selected_view,
         instructor_view,
         navigation_params
       ) do
    if instructor_view do
      preview_request_path =
        preview_navigation_return_path(
          request_path,
          section_slug,
          resource_id,
          selected_view
        )

      case {type, Integer.parse(level)} do
        {"container", {level, _}} when level <= 2 ->
          preview_request_path

        _ ->
          preview_navigation_params =
            navigation_params
            |> Map.take(["return_to"])
            |> Map.put("request_path", preview_request_path)
            |> Map.put("instructor_view", true)

          Utils.lesson_live_path(
            section_slug,
            slug,
            preview_navigation_params
          )
      end
    else
      return_params =
        case navigation_params do
          %{"return_to" => return_to} -> [return_to: return_to]
          _ -> []
        end

      case {type, Integer.parse(level)} do
        # If the given resource is a unit or module (level <= 2), we navigate to learn page.
        {"container", {level, _}} when level <= 2 ->
          Utils.learn_live_path(
            section_slug,
            [target_resource_id: resource_id, selected_view: selected_view] ++ return_params
          )

        # If the given resource is other than a unit or module (page, section/sub-section), we navigate to lesson page.
        _ ->
          # If the request_path is the Learn page and we navigate to a different lesson,
          # we need to update the request_path to include the new target resource.
          request_path =
            if request_path && String.contains?(request_path, "/learn") do
              Utils.learn_live_path(
                section_slug,
                [target_resource_id: resource_id, selected_view: selected_view] ++ return_params
              )
            else
              request_path
            end

          Utils.lesson_live_path(
            section_slug,
            slug,
            [request_path: request_path, selected_view: selected_view] ++ return_params
          )
      end
    end
  end

  attr(:to, :string)
  attr(:show_sidebar, :boolean, default: false)
  attr(:view, :atom, required: true, doc: "adaptive_chromeless pages can't use the link navigate")

  def back_arrow(assigns) do
    ~H"""
    <div
      class={[
        "flex items-center absolute top-2 left-2 p-4 z-50",
        if(!@show_sidebar, do: "2xl:top-12 2xl:left-8")
      ]}
      data-role="back_link"
    >
      <.link
        :if={@view == :adaptive_chromeless}
        href={@to}
        class="hover:no-underline hover:scale-105 cursor-pointer"
        aria-label="Back"
      >
        <Icons.left_arrow class="hover:opacity-100 hover:scale-105 fill-[#9D9D9D]" />
      </.link>
      <.link
        :if={@view != :adaptive_chromeless}
        navigate={@to}
        class="hover:no-underline hover:scale-105 cursor-pointer"
        aria-label="Back"
      >
        <Icons.left_arrow class="hover:opacity-100 hover:scale-105 fill-[#9D9D9D]" />
      </.link>
    </div>
    """
  end

  defp left_arrow(assigns) do
    ~H"""
    <svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none">
      <path d="M7.825 13H20V11H7.825L13.425 5.4L12 4L4 12L12 20L13.425 18.6L7.825 13Z" fill="white" />
    </svg>
    """
  end

  defp right_arrow(assigns) do
    ~H"""
    <svg
      xmlns="http://www.w3.org/2000/svg"
      width="24"
      height="24"
      viewBox="0 0 24 24"
      fill="none"
      class="rotate-180"
    >
      <path d="M7.825 13H20V11H7.825L13.425 5.4L12 4L4 12L12 20L13.425 18.6L7.825 13Z" fill="white" />
    </svg>
    """
  end

  attr :additional_classes, :string,
    default: "",
    required: false,
    doc: """
    Additional classes to add to the spinner.
    If you want to override the default styling you may probably need to add the Tailwind classes
    with the '!' important flag, ex: "!w-10 !h-10"
    """

  def spinner(assigns) do
    ~H"""
    <svg
      data-role="spinner"
      aria-hidden="true"
      class={[
        "w-8 h-8 text-gray-200 animate-spin dark:text-gray-600 fill-blue-600",
        @additional_classes
      ]}
      viewBox="0 0 100 101"
      fill="none"
      xmlns="http://www.w3.org/2000/svg"
    >
      <path
        d="M100 50.5908C100 78.2051 77.6142 100.591 50 100.591C22.3858 100.591 0 78.2051 0 50.5908C0 22.9766 22.3858 0.59082 50 0.59082C77.6142 0.59082 100 22.9766 100 50.5908ZM9.08144 50.5908C9.08144 73.1895 27.4013 91.5094 50 91.5094C72.5987 91.5094 90.9186 73.1895 90.9186 50.5908C90.9186 27.9921 72.5987 9.67226 50 9.67226C27.4013 9.67226 9.08144 27.9921 9.08144 50.5908Z"
        fill="currentColor"
      />
      <path
        d="M93.9676 39.0409C96.393 38.4038 97.8624 35.9116 97.0079 33.5539C95.2932 28.8227 92.871 24.3692 89.8167 20.348C85.8452 15.1192 80.8826 10.7238 75.2124 7.41289C69.5422 4.10194 63.2754 1.94025 56.7698 1.05124C51.7666 0.367541 46.6976 0.446843 41.7345 1.27873C39.2613 1.69328 37.813 4.19778 38.4501 6.62326C39.0873 9.04874 41.5694 10.4717 44.0505 10.1071C47.8511 9.54855 51.7191 9.52689 55.5402 10.0491C60.8642 10.7766 65.9928 12.5457 70.6331 15.2552C75.2735 17.9648 79.3347 21.5619 82.5849 25.841C84.9175 28.9121 86.7997 32.2913 88.1811 35.8758C89.083 38.2158 91.5421 39.6781 93.9676 39.0409Z"
        fill="currentFill"
      />
    </svg>
    <span class="sr-only">Loading...</span>
    """
  end

  def user_given_name(%SessionContext{user: user, author: author}) do
    case {user, author} do
      {%User{guest: true}, _} ->
        "Guest"

      {%User{given_name: given_name}, _} ->
        given_name

      {_, %Author{given_name: given_name}} ->
        given_name

      {_, _} ->
        ""
    end
  end

  def user_name(%SessionContext{user: user, author: author}) do
    case {user, author} do
      {%User{guest: true}, _} ->
        "Guest"

      {%User{name: name}, _} ->
        name

      {_, %Author{name: name}} ->
        name

      {_, _} ->
        ""
    end
  end

  defp logo_link_path(instructor_view, section, user, sidebar_expanded, is_admin, preview_return) do
    cond do
      section && instructor_view ->
        path_for(:index, section, instructor_view, sidebar_expanded, preview_return)

      is_admin ->
        ~p"/workspaces/course_author"

      is_open_and_free_section?(section) or is_independent_learner?(user) ->
        path_for(:index, section, instructor_view, sidebar_expanded, preview_return)

      true ->
        Routes.static_page_path(OliWeb.Endpoint, :index)
    end
  end

  defp preview_shell_params(sidebar_expanded, %{path: return_to})
       when is_binary(return_to) and return_to != "" do
    %{
      sidebar_expanded: sidebar_expanded,
      return_to: return_to
    }
  end

  defp preview_shell_params(sidebar_expanded, _preview_return) do
    %{sidebar_expanded: sidebar_expanded}
  end

  def show_collab_space?(nil), do: false
  def show_collab_space?(%CollabSpaceConfig{status: :disabled}), do: false
  def show_collab_space?(_), do: true

  defp preview_fallback_context(%{section: %Section{slug: section_slug}}),
    do: PreviewReturn.fallback_context(section_slug)

  defp preview_fallback_context(%{section_slug: section_slug})
       when is_binary(section_slug) and section_slug != "",
       do: PreviewReturn.fallback_context(section_slug)

  defp preview_fallback_context(_), do: %{path: "#", label: "Exit to Instructor Dashboard"}

  defp section_has_assignments?(section_id) do
    section_id |> SectionResourceDepot.graded_pages(hidden: false) |> Enum.any?()
  end

  defp maybe_add_icon(page, pages_progress) do
    page_id = String.to_integer(page["id"])
    progress = Map.get(pages_progress, page_id)

    case {progress, page["graded"]} do
      {1.0, "false"} -> apply(OliWeb.Icons, :check, [%{}])
      {1.0, "true"} -> apply(OliWeb.Icons, :square_checked, [%{}])
      {_, "true"} -> apply(OliWeb.Icons, :flag, [%{}])
      _ -> nil
    end
  end

  defp preview_navigation_return_path(request_path, section_slug, resource_id, selected_view) do
    case URI.parse(request_path || "") do
      %URI{path: path} ->
        if path in [
             "/sections/#{section_slug}/instructor/learn",
             "/sections/#{section_slug}/learn"
           ] do
          OliWeb.Delivery.Instructor.PreviewRoutes.update_learn_path(
            request_path,
            section_slug,
            %{
              target_resource_id: resource_id,
              selected_view: selected_view
            }
          )
        else
          request_path
        end

      _ ->
        OliWeb.Delivery.Instructor.PreviewRoutes.learn_path(section_slug, %{
          "target_resource_id" => resource_id,
          "selected_view" => selected_view
        })
    end
  end
end
