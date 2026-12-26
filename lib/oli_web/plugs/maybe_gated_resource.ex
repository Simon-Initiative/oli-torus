defmodule Oli.Plugs.MaybeGatedResource do
  import Plug.Conn
  import Phoenix.Controller
  import OliWeb.Common.FormatDateTime

  alias OliWeb.Router.Helpers, as: Routes
  alias Oli.Accounts
  alias Oli.Accounts.User
  alias Oli.Publishing.DeliveryResolver
  alias Oli.Delivery.Sections
  alias Oli.Resources.Revision
  alias Oli.Delivery.Gating
  alias Oli.Delivery.Attempts.Core
  alias Oli.Delivery.Sections.SectionResourceDepot
  alias OliWeb.Components.SecureAssessment
  alias OliWeb.Delivery.Instructor.PreviewViewSwitch
  alias OliWeb.Delivery.Student.GatingPreview

  # `visit_only: true` is for routes that never show an attempt review: any blocking gate restricts
  # them, because `:allows_review` only opens a graded page for its attempts.
  def init(opts), do: opts

  def call(conn, opts) do
    with %{"section_slug" => section_slug, "revision_slug" => revision_slug} <- conn.path_params,
         revision <- DeliveryResolver.from_revision_slug(section_slug, revision_slug) do
      case revision do
        %Revision{resource_id: resource_id} ->
          enforce_gating(conn, resource_id, revision, opts[:visit_only] == true)

        _ ->
          conn
          |> redirect(to: Routes.static_page_path(conn, :not_found))
          |> halt()
      end
    else
      _ ->
        conn
    end
  end

  # Classifies the request once: a page visit, or a review of an attempt that is the requester's
  # own or another user's on this section's page, or that belongs to another section or page.
  # Gates apply to the attempt owner, so an admin or section instructor reviewing another user's
  # attempt on this page is not gated by their own progress. A mismatched attempt always gets the
  # restriction: no graded-resource policy, no reveal.
  defp review_target(
         %{"attempt_guid" => attempt_guid},
         %User{id: user_id},
         %{id: section_id},
         resource_id
       ) do
    case Core.get_resource_access_from_guid(attempt_guid) do
      %{user_id: ^user_id, section_id: ^section_id, resource_id: ^resource_id} -> :own_attempt
      %{section_id: ^section_id, resource_id: ^resource_id} -> :others_attempt
      _ -> :mismatched_attempt
    end
  end

  defp review_target(_path_params, _user, _section, _resource_id), do: :page

  # Same reviewer rule as the review action (admin or section instructor), checked before skipping
  # the gate so a learner gets the same restriction for a classmate's attempt as for an unknown one.
  defp reviews_others?(conn, user, section),
    do:
      Accounts.at_least_content_admin?(conn.assigns[:current_author]) or
        Sections.has_instructor_role?(user, section.slug)

  defp enforce_gating(conn, resource_id, revision, visit_only?) do
    %{section: section, current_user: user} = conn.assigns

    case Gating.blocked_by(section, user, resource_id) do
      [] ->
        conn

      blocking_gates ->
        case review_target(conn.path_params, user, section, resource_id) do
          :others_attempt ->
            case reviews_others?(conn, user, section) do
              true -> conn
              false -> restrict(conn, section, revision, blocking_gates, :mismatched_attempt)
            end

          :mismatched_attempt ->
            restrict(conn, section, revision, blocking_gates, :mismatched_attempt)

          :page when visit_only? ->
            restrict(conn, section, revision, blocking_gates, :page)

          target ->
            apply_gates(conn, section, user, resource_id, revision, blocking_gates, target)
        end
    end
  end

  defp apply_gates(conn, section, user, resource_id, revision, blocking_gates, target) do
    # Graded resources are governed by the graded_resource_policy of gates. At this level
    # if there is at least one gate that has the `allows_nothing` policy we block access
    # to this graded resource
    if revision.graded do
      if Enum.any?(blocking_gates, fn gc -> gc.graded_resource_policy == :allows_nothing end) or
           !Core.has_any_attempts?(user, section, resource_id) do
        restrict(conn, section, revision, blocking_gates, target)
      else
        # These are the gates that apply at a more granular level that "allows_nothing"
        blocking_gates =
          Enum.filter(blocking_gates, fn gc ->
            gc.graded_resource_policy == :allows_review
          end)

        conn
        |> Plug.Conn.assign(:blocking_gates, blocking_gates)
      end
    else
      restrict(conn, section, revision, blocking_gates, target)
    end
  end

  # Student Preview previewers can reveal the page, or the review of their own attempt on it, with
  # `preview_gating=revealed`; the request continues with `gating_preview: :revealed`, which
  # `/adaptive_lesson` pages use to render the note. Everyone else, previewers without the
  # parameter, reviews of an attempt from another section or page, and secure assessment sessions
  # (whose page has no place for the note) get the restriction page.
  defp restrict(conn, section, revision, blocking_gates, target) do
    case {target, PreviewViewSwitch.preview_view(conn.assigns),
          SecureAssessment.restrict_navigation?(conn.assigns[:user_session]),
          GatingPreview.requested_state(conn.params)} do
      {target, :student, false, :revealed} when target in [:page, :own_attempt] ->
        assign(conn, :gating_preview, :revealed)

      {target, :student, false, state} when target in [:page, :own_attempt] ->
        gated_resource_unavailable(conn, section, revision, blocking_gates, state)

      _ ->
        gated_resource_unavailable(conn, section, revision, blocking_gates, nil)
    end
  end

  defp gated_resource_unavailable(conn, section, revision, blocking_gates, gating_preview) do
    {:ok, {previous, next, current}, _} =
      Oli.Delivery.PreviousNextIndex.retrieve(section, revision.resource_id)

    details = Gating.details(blocking_gates, format_datetime: format_datetime_fn(conn))

    section_resource = Sections.get_section_resource(section.id, revision.resource_id)

    numbered_revisions = Sections.get_revision_indexes(section.slug)

    conn
    |> put_view(OliWeb.DeliveryView)
    |> put_root_layout(html: {OliWeb.Layouts, :delivery})
    |> put_layout(html: {OliWeb.Layouts, :page})
    |> put_status(403)
    |> render("gated_resource_unavailable.html",
      section_slug: section.slug,
      scripts: [],
      previous_page: previous,
      next_page: next,
      numbered_revisions: numbered_revisions,
      current_page: current,
      page_number: section_resource.numbering_level,
      instructor_view: false,
      revision: revision,
      title: revision.title,
      resource_slug: revision.slug,
      details: details,
      page_link_url: &Routes.page_delivery_path(conn, :page, section.slug, &1),
      container_link_url: &Routes.page_delivery_path(conn, :container, section.slug, &1),
      bib_app_params: %{
        bibReferences: []
      },
      has_scheduled_resources?: SectionResourceDepot.has_scheduled_resources?(section.id),
      gating_preview: gating_preview
    )
    |> halt()
  end

  defp format_datetime_fn(conn) do
    fn datetime ->
      date(datetime, conn: conn, precision: :minutes)
    end
  end
end
