# Torus section permissions and the Facilitator role

A Facilitator is a **read-only, section-scoped role**. Facilitators can see who is in their section, including student email addresses, track progress and scores, and inspect practice questions. They cannot change section or student records, use instructor tools, or see scored assessment questions or students’ answers to them.

## Authorization model

Expose `AuthorizationPolicy.access(actor, action, target)` as the single source of policy decisions. It returns a boolean. The actor is the authenticated user, the action is a named operation, and the target establishes the context for the decision. This signature gives feature code a stable interface for future attribute-based authorization. The Facilitator release implements section-scoped role-based authorization.

`AuthorizationPolicy.authorize(actor, action, target)` is a convenience for Elixir `with` chains. It **must** be implemented as a thin wrapper that calls `access/3` with the same arguments and maps `true` to `:ok` and `false` to `{:error, :forbidden}`. All policy evaluation belongs in the `access/3` path.

```elixir
AuthorizationPolicy.access(actor, :send_emails, section)

with :ok <- AuthorizationPolicy.authorize(actor, :send_emails, section) do
  send_section_emails(...)
end
```

For this call, Torus reads the actor’s current enrolled roles in the supplied section and resolves the effective role using the Mentor precedence described below. The hardcoded permission map allows an Instructor to send email and denies the operation to Students and Facilitators. An actor who teaches one section and facilitates another gets a different result in each section.

Put enrolled-role lookup, effective-role resolution, and the hardcoded role-to-action map together in one delivery module, `DeliveryAuthorizations`. `AuthorizationPolicy.access/3` delegates section-scoped decisions to that module. Keep role names in LMS mapping, dashboard selection, and user-facing labels. Feature code uses the named action and target when asking for access.

| Action | Instructor | Student | Facilitator |
|---|---|---|---|
| `:send_emails` | Allow | Deny | Deny |

Individual grants, grant storage and administration, and attribute-based policy evaluation are deferred. The permission map is version-controlled code shared by the supported roles.

For this delivery rollout, evaluate each request as follows.

1. Resolve the target and its owning section using trusted records. Verify associations between nested IDs such as the section, student, and attempt before loading protected data.
2. Look up the actor’s current section enrollment roles. Apply Mentor precedence only when the section has Facilitators enabled. A second launch role cannot restore privileges excluded by the effective Facilitator role.
3. Check the action in the hardcoded permission map for that role. Deny unknown actions and missing enrollments.
4. Apply the applicable resource and feature checks at the enforcement boundary. These include attempt ownership, classification of practice and scored items, passwords, availability windows, and attempt limits. Deny item inspection when the item cannot be classified. Require the corresponding named permission for an existing instructor override.

Each read query selects only fields and records allowed for the requested operation, including on exports, drill-downs, and shared dashboard payloads.

## Migrating existing checks

This release migrates all existing Delivery authorization checks to `AuthorizationPolicy.access/3` or its `authorize/3` wrapper. Authoring authorization stays outside this migration.

Inventory Delivery call sites that use role helpers such as `is_instructor?/...` and `is_student?/...`, as well as direct enrollment-role comparisons and shared guards that make Delivery access decisions. Cover LiveViews and components, controllers and plugs, channels, APIs, and Delivery context functions that enforce access. For each call site, identify the operation it protects, its target and section, and the existing behavior for each supported role. Use that inventory to plan and verify the replacements.

Map each check to the operation it protects. For example, an instructor-role check could become one of the following calls, depending on what it guards.

```elixir
AuthorizationPolicy.access(actor, :instructor_dashboard, section)
AuthorizationPolicy.access(actor, :manage_section, section)
AuthorizationPolicy.access(actor, :remix, section)
AuthorizationPolicy.access(actor, :assessment_settings, section)
```

Populate the corresponding role permissions in `DeliveryAuthorizations` and use the same action at every entry point for that operation. Replace the rendering check and the authoritative handler or query check together. Preserve existing access for supported roles, apply the Facilitator rules below, and retain applicable target validation, ownership checks, and feature rules. Role checks used purely for LMS mapping, dashboard selection, or user-facing labels remain appropriate.

## Who gets the role

Use the [section opt-in delivered by role designation](../role-designation/designation.md#schema-and-section-opt-in) to resolve Facilitator access in LTI sections. When the setting is false, use ordinary section role handling even if the LMS sends Mentor or an earlier launch assigned it. RISE’s Moodle is the first rollout. After validating the LTI launch, Torus assigns Facilitator when the LMS supplies the full Mentor role URI `http://purl.imsglobal.org/vocab/lis/v2/membership#Mentor` in the standard LTI roles claim (`https://purl.imsglobal.org/spec/lti/claim/roles`).

In an enabled section, `Mentor` takes precedence over every other launch role. The Facilitator designation must be reflected in the section enrollment roles so requests after launch resolve the same effective role. The user lands on the facilitator dashboard, and the Facilitator permissions below govern section access. If the roles claim does not contain the full Mentor URI, existing role handling applies. When an enrollment has a manual role override, launch preserves the assigned context roles and routing uses those roles. Torus adds no audit log entries for them.

## What facilitators can do

| Area | Read-only access | Allowed actions |
|---|---| --- |
| **Students** | View the section roster and student details, including email addresses wherever they are displayed, and open each student’s Content, Learning Objectives, Assessment Scores, and Progress tabs. | `:read_roster`, `:read_student_progress`, `:read_student_email` |
| **Course Content** | View the dashboard’s course content overview and content insights at the container and page level. | `:read_content_insights` |
| **Scores** | View dashboard quiz scores and individual students’ assessment scores. | `:read_assessment_scores` |
| **Learning Objectives** | View section and individual student proficiency. | `:read_objective_proficiency` |
| **Practice Activities** | View practice activity insights, including question-level insights and full question inspection on practice pages, subject to the scored assessment item restriction below. | `:read_practice_insights`, `:inspect_practice_item` |
| **Surveys** | View survey insights. | `:read_survey_insights` |
| **Recommended Actions** | Read existing recommendations. | `:read_recommendations` |
| **Discussions** | Read course discussions. | `:read_discussions` |
| **Section information** | See the section ID, title, type, institution, base project, and instructor list on the dashboard. | `:read_section_summary` |

The Facilitator also has `:read_graded_prologue` for the curriculum entry, title and overview. The prologue response excludes questions and attempt data.

## What facilitators cannot do

| Area | Access denied |
|---|---|
| **Assessment items and attempts** | View scored assessment questions, students’ answers to those questions, or question-level insights for scored activities, including answer distributions. This protection applies to scored assessment bank items surfaced on practice pages. Open activity bank previews, instructor page or assessment previews, or student attempt review. Fetch restricted items or answers through an API. Use instructor-only content access or bypass attempt review settings. |
| **Taking assessments** | Start, resume, submit, or review a personal assessment attempt in the section. This restriction also applies through learner-facing pages and APIs, including to any personal attempts created before the user became a Facilitator. |
| **Enrollment and student administration** | Add, remove, restore, or transfer enrollments. Invite students or instructors. Change payment status or student support settings. |
| **Communication and discussions** | Email students, send bulk email, or use the dashboard’s copy-email action. Post or moderate discussions, including approving, deleting, or pinning posts. |
| **Scheduling and assessment settings** | Open scheduling or gating tools, change dates or availability, change assessment settings, or create student exceptions. |
| **Content and external tools** | Customize or remix content, manage source materials, or configure section LTI tools. |
| **Grading** | Open the gradebook, grade manually, edit scores, run LMS grade sync, or view failed-sync records or grade-update logs. |
| **Section management** | Open Manage Section, edit or delete the section, or configure the cover image, required surveys, notes, discussions, certificates, collaborative spaces, or feature flags. |
| **AI and analytics** | Change AI assistant settings, browse student conversations, edit recommendation prompts, regenerate recommendations, execute recommended actions, or open the custom-query Analytics tab. |

These restrictions apply to navigation, direct URLs, API requests, and actions sent directly from an allowed screen. Restricted requests must neither return protected data nor change state.

## Enforcement at feature boundaries

Use `AuthorizationPolicy.access/3` to check whether the actor’s effective section role allows the action. Resolve the target in the section that owns the requested record or resource and enforce any applicable resource and feature checks before returning data or changing state. For an instructor-only destination, hide its entry points and deny access before loading protected data. Use a LiveView `on_mount` guard for dedicated views, a `handle_params` guard for restricted tabs in a shared LiveView, and a controller or plug guard for HTTP routes and APIs. If a shared navigation component still exposes a link, the destination must show the forbidden page or return HTTP 403. For controls within allowed views, omit them from the render and authorize any corresponding LiveView event, channel message, or HTTP request before performing the operation.

| Restricted functionality | How to guard it | Actions denied to Facilitator |
|---|---| --- |
| **Start a graded page attempt** | Keep the graded page in the curriculum and allow its prologue to show the title and overview. In `PrologueLive` and the controller-rendered prologue, omit the Start Attempt button and any password prompt used to start the attempt. Show “Facilitators cannot start scored assessments.” Authorize `:start_graded_attempt` in the `begin_attempt` event and the standard and protected start handlers before creating an attempt. | `:start_graded_attempt` |
| **Resume, submit, or review a personal graded attempt** | Omit Continue, Submit, and Review controls and links where they would appear. Guard attempt-state redirects, lesson and adaptive delivery, and review entry points so a saved URL cannot open an attempt, including one created before the user became a Facilitator. Deny graded attempt reads, writes, and submissions at the corresponding resource, activity, and part attempt endpoints. | `:resume_graded_attempt`, `:submit_graded_attempt`, `:review_own_graded_attempt` |
| **Scored questions, student answers, and question-level scored insights** | Keep the scored page summary, quiz scores, and student assessment scores available. Remove links and expanders for scored question details and answer distributions. Filter protected items and responses on the server before assembling data for shared content, objective, survey, or practice insights. For practice pages that draw from a scored assessment bank, include only practice items the Facilitator may inspect. Authorize drill-down events and API requests against the resolved item or attempt before returning details. | `:inspect_scored_item`, `:read_scored_responses`, `:read_scored_item_insights` |
| **Activity bank previews and instructor page or assessment previews** | Hide preview links and buttons in the section dashboard and content views. Deny direct preview routes and any supporting content requests through the applicable LiveView or controller guard before rendering or returning preview content. | `:preview_activity_bank`, `:preview_instructor_content` |
| **Student attempt review and instructor-only content access** | Keep permitted scores and progress visible in student details. Omit attempt review and troubleshooting links. Deny the instructor review route, attempt debugger, and related content endpoints for Facilitators. Require the corresponding override permission before granting any instructor bypass for content access or attempt review settings. | `:review_student_attempt`, `:debug_attempt`, `:bypass_content_access`, `:bypass_review_settings` |
| **Add, remove, restore, or transfer enrollments** | Keep the roster and student details readable. Hide enrollment edit controls and bulk enrollment actions. Guard enrollment management destinations, form submissions, and LiveView events before changing records. | `:manage_enrollments` |
| **Student and instructor invitations** | Hide invitation links and controls on the roster and dashboard. Deny access to the Invitations LiveView and reject individual and bulk invitation submissions before creating or sending invitations. | `:invite_students`, `:invite_instructors` |
| **Payment status and student support settings** | Omit payment status edit controls and student support settings controls from shared student and dashboard views, including the Student Support parameters dialog. Reject the corresponding save events or requests on the server. | `:manage_payment_status`, `:manage_student_support` |
| **Individual email, bulk email, and copy-email** | Render permitted email addresses as text. Omit the Torus email and copy controls wherever they appear, including on the roster, insight views, and recommendation actions. Omit the clipboard hook or recipient data included solely for that action and reject server-side copy and email events. Guard send requests before dispatching mail. | `:send_emails`, `:copy_student_emails` |
| **Discussion posting and moderation** | Render course discussions in read-only mode. Omit post and reply composers and approve, delete, and pin controls. Guard discussion mutation events and the relevant channel and API handlers while allowing reads. | `:post_discussions`, `:moderate_discussions` |
| **Scheduling, gating, dates, and availability** | Hide links and edit controls for Schedule and Gating and Scheduling. Guard those LiveViews and their create and edit routes. Reject scheduling and gating changes at any associated event or API handler. | `:manage_schedule`, `:manage_gating` |
| **Assessment settings and student exceptions** | Hide settings and exception links from assessment summaries and student details. Guard the Assessment Settings and Student Exceptions LiveViews and reject settings or exception writes. | `:assessment_settings`, `:manage_student_exceptions` |
| **Content customization, remix, and source materials** | Keep read-only content overviews and insights. Hide customization, remix, and source material actions. Deny direct Manage Source Materials and Remix routes and associated write requests. | `:customize_content`, `:remix`, `:manage_source_materials` |
| **Section LTI tool configuration** | Hide the LTI External Tools entry point. Deny the configuration LiveView and reject requests that add, edit, or remove tool configurations. | `:configure_section_lti_tools` |
| **Gradebook, manual grading, and score editing** | Keep permitted dashboard and student scores visible as read-only values. Hide gradebook, manual scoring, and edit score controls. Deny direct gradebook, gradebook export, and scoring routes. Reject score updates from shared progress views and grading APIs. | `:read_gradebook`, `:export_gradebook`, `:grade_manually`, `:edit_scores` |
| **LMS grade sync, failed-sync records, and grade-update logs** | Hide LMS grade controls and log links, including any sync action within student progress. Deny direct access to LMS grade management, failed-sync records, and grade-update views. Reject sync and retry actions before queueing or sending a grade update. | `:sync_lms_grades`, `:read_failed_syncs`, `:read_grade_update_logs` |
| **Manage Section, section edits, and deletion** | Hide the entire Manage Section tab and its links because the dashboard already displays the section information Facilitators need. Deny direct `/manage` and `/edit` requests and any dashboard route that forwards to Manage Section. Guard section updates and deletion at the server handler. | `:manage_section`, `:edit_section`, `:delete_section` |
| **Cover image, required surveys, notes, and discussion configuration** | Keep permitted survey insights and discussion reading available in their own views. Deny settings access through Manage Section or any separate route. Omit settings controls on shared views and reject saves, cover image uploads, and configuration changes. | `:manage_cover_image`, `:configure_required_surveys`, `:manage_section_notes`, `:configure_discussions` |
| **Certificates, collaborative spaces, and feature flags** | Hide links to certificate settings, collaborative space configuration, and section feature flags. Deny direct settings views and reject related configuration events and requests. | `:configure_certificates`, `:configure_collaborative_spaces`, `:configure_feature_flags` |
| **AI assistant settings and student conversations** | Omit assistant settings controls and links to student conversations. Deny the dedicated conversations LiveView before fetching student chat data and reject settings changes. | `:configure_ai_assistant`, `:read_student_conversations` |
| **Recommendation prompts, regeneration, and execution** | Keep existing recommendations readable. Omit prompt editing, Regenerate, and action controls. Authorize the requested recommendation operation in the corresponding handlers before changing prompts, requesting generation, or executing an action. | `:edit_recommendation_prompts`, `:regenerate_recommendations`, `:execute_recommendations` |
| **Custom-query Analytics tab** | Hide the Analytics tab. Guard the Analytics branch in the dashboard LiveView's `handle_params` before loading query data, including on live navigation. Reject custom-query events and any existing query endpoint requests for the Facilitator. | `:run_custom_analytics` |

Within a shared feature, check only the permission for the requested operation. For example, the failed-sync view checks `:read_failed_syncs`, while its retry action separately checks `:sync_lms_grades`. Executing a recommendation that sends email requires both `:execute_recommendations` and `:send_emails` for the target section. Recheck current authorization on privileged events from an already-mounted LiveView after a role change.

## Acceptance testing

- Review the completed Delivery authorization inventory. Verify that every identified access check now uses the policy API and that any remaining Delivery role checks serve only non-authorization purposes. Verify that the migration changes no Authoring authorization checks.
- Table-test the hardcoded role-to-action map against the Facilitator permissions and current role behavior. Verify `AuthorizationPolicy.access(actor, :send_emails, section)` returns true for an Instructor and false for a Student or Facilitator. Include missing enrollments and unknown actions.
- Verify `AuthorizationPolicy.authorize/3` maps the same allowed and denied decisions to `:ok` and `{:error, :forbidden}`.
- Use the same actor as Instructor in section A and Facilitator in section B. Verify each section independently, including a request that pairs section A’s URL with section B’s attempt ID. Repeat with shared course content used by both sections.
- Change an Instructor to Facilitator through a valid launch. From a previously mounted view, attempt a privileged event and assert no data disclosure, write, email or queued job. Verify that permitted summary reads still work.

- With Mentor and Learner roles assigned, verify Facilitator access in an enabled section and ordinary learner access in a disabled section.
- In an enabled section, verify that the full Mentor URI in the standard LTI roles claim assigns Facilitator when it is the sole role and when it appears alongside Instructor, Learner, Content Developer, Administrator, or multiple other roles. Each matching launch must open the facilitator dashboard, show every allowed view, and enforce the Facilitator restrictions on section access.
- Verify that existing role handling applies when the roles claim lacks the full Mentor URI, including when it contains the bare string `Mentor`.
- Verify that facilitators can see displayed student email addresses and that sending email and the dashboard’s copy-email action are blocked.
- Verify that facilitators can open question-level practice insights and inspect full practice questions. For practice pages that draw from a scored assessment bank, verify that the UI and APIs protect those bank items.
- Exercise the learner-facing assessment flow with the Mentor URI in the roles claim, including when it also contains `Learner`. Verify that the graded page remains in the curriculum and its prologue opens without attempt controls. Verify that direct start requests and saved URLs for existing attempts are blocked.
- For each restriction, verify the applicable render, direct navigation, and server action or data request. Check that shared views keep their permitted content and that denied requests neither disclose protected data nor change state.
