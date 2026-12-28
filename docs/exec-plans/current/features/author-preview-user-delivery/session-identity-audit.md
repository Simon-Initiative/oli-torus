# Session-identity audit (MER-6225)

This file classifies every place where delivery code derives the user from the session, or from values copied out of it, on the affected preview paths. It satisfies AC-019 and goes into the PR description. The Location column cites `master` at `b4f5952ef2`; line numbers inside the **done** notes are the branch's final lines.

**Classification:**
- **AUTH:** authentication/authorization. Keeps the real actor.
- **OWNERSHIP:** delivery data. Uses the validated preview user (it follows `current_user` once the preview context is applied).
- **UNRELATED:** unchanged.

**Handling:**
- **follows:** no code change; reads `current_user` / `ctx.user`, which becomes the preview user.
- **fix:** code change needed.
- **keep:** stays the real actor.

## Identity entry points

| Location | Reads | Class | Handling |
|---|---|---|---|
| `lib/oli_web/user_auth.ex:211-226` `fetch_current_user` | session `:user_token` | AUTH | keep (the real login). The preview plug runs after it and moves the user to `real_user` |
| `lib/oli_web/user_auth.ex:445-464` `auto_enroll_admin` | `current_user`, `is_admin`, section | — | **removed**; replaced by `OliWeb.Plugs.PreviewContext` |
| `lib/oli_web/user_auth.ex:366-379` `mount_current_user` | session `"user_token"` (connected mount and reconnect) | AUTH | keep; `SetPreviewContext` runs after it and swaps the user |
| `lib/oli_web/live_session_plugs/secure_assessment.ex:29-50, 96-110` | session `"secure_session_id"` / `"user_token"` | AUTH | keep |
| `lib/oli_web/plugs/session_context.ex:8-10`, `live_session_plugs/set_ctx.ex:11-15` | `current_user` | mixed | fix: `ctx` is rebuilt after the swap, so `ctx.user` is the preview user (data, account menu). Timezone still comes from the session |

## HTTP plugs

| Location | Reads | Class | Handling |
|---|---|---|---|
| `plugs/require_enrollment.ex:15-21` | `current_user.id` | AUTH (enrollment) | follows: checks the preview user's enrollment. Admin bypass unchanged |
| `plugs/enforce_paywall.ex:15, 21` | `current_user` | OWNERSHIP | follows |
| `plugs/ensure_research_consent.ex:16-19` | `current_user` | OWNERSHIP | follows (preview users are `research_opt_out`) |
| `plugs/ensure_user_section_visit.ex:22-64` | `current_user`, session `"visited_sections"` | OWNERSHIP | **done**: the browser-session cache records the user who visited (lines 36, 45, 63-71), so a preview never skips onboarding for a learner in the same browser |
| `plugs/force_required_survey.ex:35-78` | `current_user.id`, session `"completed_section_surveys"` | OWNERSHIP | **done**: the browser-session cache records the user who completed the survey (lines 60, 77-85), so a preview never skips it for a learner in the same browser |
| `plugs/set_token.ex:13-27` | `current_user.sub` | OWNERSHIP (socket) | **done**: in preview, emits the preview context token (lines 21-22) instead of a user-signed token |
| `plugs/ensure_datashop_id.ex:21-43` | session `:datashop_session_id` | UNRELATED | keep |
| `plugs/maybe_gated_resource.ex:35-50` | `current_user`, `is_admin` | OWNERSHIP | follows |
| `plugs/redirect_by_attempt_state.ex:49-64, 150-158` | `current_user.id`, falling back to `current_author.id` | OWNERSHIP | fix: run after the preview plug and drop the author-id fallback |
| `router.ex:1384-1415, 1419-1434` (student dashboard and instructor dashboard preview scopes) | section from the path, `current_user` | AUTH / OWNERSHIP | **done**: these routes never started a preview and still do not. A token the tab carries is checked against the section in `section_slug` (they do not run `:require_section`), and their live sessions run `{SetPreviewContext, :token_only}`, so the dead render and the connected mount use the same user |
| `plugs/authorize_section_preview.ex:15-23` | `current_user`, `current_author` | AUTH | **done**: the admin check uses the author, and the instructor role is read from the real login (`PreviewContext.real_user/1`, line 24), never from the preview user's enrollment |
| `plugs/secure_assessment.ex:136-140` | `user_session.user.id` | AUTH | keep |
| `plugs/maybe_skip_email_verification.ex:20`, `restrict_lms_user_access.ex:18`, `redirect_lti_user_to_section.ex:13`, `require_independent_instructor.ex:8`, `delivery_preview.ex:10-12` | `current_user` | AUTH | follows. The preview user is confirmed and independent, so behavior equals the old hidden user |

## LiveView hooks

| Location | Reads | Class | Handling |
|---|---|---|---|
| `live_session_plugs/require_enrollment.ex:14-33` | `current_user.id` | AUTH (enrollment) | follows |
| `live_session_plugs/authorize_section_preview.ex:26-31` | `current_user`, `current_author` | AUTH | **done**: same as the HTTP plug (line 31) |
| `live_session_plugs/ensure_research_consent.ex`, `set_paywall_summary.ex`, `set_notification_badges.ex`, `set_require_certification_check.ex` | `current_user` | OWNERSHIP | follows |
| `live_session_plugs/set_token.ex:14-31` | `current_user.sub` | OWNERSHIP (socket) | **done**: same as the HTTP `SetToken` (lines 20-21) |
| `live_session_plugs/init_page.ex:15-64, 120, 188-189` | `current_user`, `ctx.user` | OWNERSHIP | follows (page context, progress, `userId` for the client) |
| `user_auth.ex:406-414` | session `"datashop_session_id"` | UNRELATED | keep |

## Controllers

| Location | Reads | Class | Handling |
|---|---|---|---|
| `page_delivery_controller.ex:345-361, 794-869` (`page_fullscreen`, adaptive params) | `current_user`, session datashop | OWNERSHIP | follows. **done**: the adaptive navigation URLs (`page_delivery_controller.ex:823-827`), the view selector's switch path (1233, 1744), the iframe `src` (`lesson_live.ex:1320, 1448`) and the page lifecycle redirects (`page_lifecycle_controller.ex:65-67, 96, 137`) carry `preview_ctx`; the full-screen layout renders the token for the client (`layout/chromeless.html.heex:12`) |
| `page_delivery_controller.ex:910-1002` (`*_preview` index/progress) | `current_author \|\| current_user` | OWNERSHIP | fix: use `current_user` (the author id was being used as a user id) |
| `page_delivery_controller.ex:1042-1100` (`page_preview` adaptive) | `current_user` (nil → "unsupported") | OWNERSHIP | follows: never nil in an admin preview now |
| `page_delivery_controller.ex:1132-1136` | `current_author` / `current_user` | AUTH | keep |
| `page_delivery_controller.ex:1216, 1386-1387` (`adaptive_screen_preview`) | `current_user \|\| current_author` | OWNERSHIP | fix: prefer the preview user |
| `page_delivery_controller.ex:1429-1510, 1532-1556, 1646` (`start_attempt`, `review_attempt`, `navigate_by_index`) | `current_user` | OWNERSHIP (review access is AUTH on the owner) | follows |
| `delivery_controller.ex:46-96, 230` | `current_user` (writes `research_opt_out`) | OWNERSHIP | follows |
| `legacy_superactivity_controller.ex` `fetch_context` | `current_user`, session datashop | OWNERSHIP | **done**: the `/jcourse/superactivity/*` scope runs the preview plug (`router.ex:470-485`). `command_server_url` (927) carries `preview_ctx` |
| `legacy_superactivity_controller.ex` `authorize_command`/`authorize_read` | `context.user.id` vs the attempt owner | AUTH | follows, plus rule 5 (`PreviewAttemptOwner` on `context` and `process`, line 39) |
| `legacy_superactivity_controller.ex:747-844` | `current_user`/`current_author` (authoring preview) | AUTH | keep |
| `products_controller.ex:183-238` (`preview_launch`/`preview_exit`) | hidden-user login/logout | — | fix: context token, no login or logout |

## API and channels

| Location | Reads | Class | Handling |
|---|---|---|---|
| `api/attempt_controller.ex:516, 645, 756` | **session `:current_user_id`** (triggers) | OWNERSHIP | **done**: `current_user_id/1` (line 529) reads `conn.assigns.current_user` |
| `api/attempt_controller.ex:761` | **session `:current_user_id`** (LLM feedback) | OWNERSHIP | **done**: `current_user_id/1` |
| `api/attempt_controller.ex` (all actions), `api/page_lifecycle_controller.ex`, `api/resource_attempt_state_controller.ex` | guid only | OWNERSHIP | **done**: rule 5 via `OliWeb.Plugs.PreviewAttemptOwner` (`attempt_controller.ex:18`, `page_lifecycle_controller.ex:10`, `resource_attempt_state_controller.ex:13`) |
| `api/attempt_controller.ex:495-872` | session `:datashop_session_id` | UNRELATED | keep |
| `api/state.ex` → `global_state_controller.ex:46-81`, `section_state_controller.ex:53-88` | `current_user` | OWNERSHIP | follows. The section-less `/api/v1/state` scope already runs the preview plug through `:delivery_protected` |
| Section-less requests (page lifecycle, `state`, xAPI, activity report, blob, legacy superactivity, user socket) | token only | AUTH | **done**: validated against the section the token was issued for (`preview_context.ex:268-285`), so a revoked access is rejected on them too |
| `api/xapi_controller.ex:11-20` | `current_user.id` | OWNERSHIP | follows (the scope already runs the preview plug through `:delivery_protected`) |
| `api/trigger_point_controller.ex:10-25` | `current_user.id` | OWNERSHIP | follows |
| `api/directed_discussion_controller.ex` | `current_user.id` | OWNERSHIP | follows |
| `api/blob_storage_controller.ex:26, 41` | `current_user` | OWNERSHIP | follows (the scope already runs the preview plug through `:delivery_protected`) |
| `api/activity_report_data_controller.ex:10-24` | `current_user.id` | OWNERSHIP | follows (the scope already runs the preview plug through `:delivery_protected`) |
| `api/scheduling_controller.ex:223-225` | `current_user` | AUTH | keep (not a preview path) |
| `lti_controller.ex:694-705` (`authorize_redirect`, delivery launch) | `current_user`, falling back to the login hint's user | OWNERSHIP | **done**: a launch started by a preview tab uses the login hint's user when it is the logged-in author's preview user for the section (`delivery_launch_user/3`, line 838) |
| `channels/user_socket.ex:32-57` | signed `user.sub` | OWNERSHIP | **done**: a preview context token in `token` is validated against the author from the `connect_info` session (`endpoint.ex` passes the session) and the token's section (line 42) |
| `channels/global_user_state_channel.ex:7`, `section_user_state_channel.ex:7` | user id from the topic (unchecked) | OWNERSHIP | follows (pre-existing gap, unchanged) |

## LiveViews

| Location | Reads | Class | Handling |
|---|---|---|---|
| `delivery/student/*` (lesson, prologue, review, index, learn, assignments, schedule, explorations, discussions) | `current_user` / `ctx.user` | OWNERSHIP | follows |
| `delivery/student/utils.ex:1339-1400` (`page_viewed` xAPI) | `current_user.id` | OWNERSHIP | follows |
| `delivery/instructor/preview_lesson_live.ex:57, 793-1742` | `current_user` | OWNERSHIP | follows |
| `delivery/instructor/preview_lesson_live.ex:1067-1099`, `bank_selection_manager_live.ex:281-563` | `actor: current_user` (customizations) | AUTH | follows: the admin's preview user is instructor-enrolled, the same as the old hidden user |
| `dialogue/window_live.ex:156-185, 237, 929-932` | **session `"current_user_id"`** | OWNERSHIP | **done**: `student_delivery.html.heex:104`, `student_delivery_lesson.html.heex:284`, `page_delivery/page.html.heex:145` and `page_delivery/advanced_delivery.html.eex:34` pass `current_user_id` from the assign |
| `collaboration_live/collab_space_view.ex:54-60` | `"current_user_id"` passed from `@user` | OWNERSHIP | follows |
| `collaboration_live/collab_space_config_view.ex:68-69` | session `"current_user_id"` | AUTH | keep |
| `components/tech_support_live.ex:404-429` | session `"current_user_id"`, `current_author \|\| current_user` | AUTH | keep |
| `components/delivery/user_account.ex` | `ctx.user` | AUTH/display | follows (shows "Preview User" while in preview) |

## Client-built navigation

| Location | Builds | Class | Handling |
|---|---|---|---|
| `assets/src/apps/delivery/layouts/deck/RestartLessonDialog.tsx:30` | practice restart `/sections/:slug/page/:rev/attempt` | OWNERSHIP | **done**: through `withPreviewContextUrl` |
| `assets/src/apps/delivery/layouts/deck/LessonFinishedDialog.tsx:47`, `LessonDeadlineDialog.tsx:45`, `IdleTimeOutDialog.tsx:25`, `assets/src/phoenix/finalize.ts:25` | server-given redirect URLs | OWNERSHIP | **done**: through `withPreviewContextUrl`, which also refreshes a token renewed after the page loaded |
| `assets/src/components/parts/janus-capi-iframe/sourceResolver.ts:67, 74` | internal course links in a CAPI iframe | OWNERSHIP | **done**: through `withPreviewContextUrl` |
| `assets/src/hooks/preview_view_selector.ts:65` | view switch navigation | OWNERSHIP | **done**: through `withPreviewContextUrl` |

## Hidden-flag branches

| Location | Handling |
|---|---|
| `lib/oli/delivery/sections.ex:103-176` | removed |
| `lib/oli/delivery/template_preview.ex:51-59, 83, 87` | removed (context-based launch) |
| `lib/oli_web/controllers/products_controller.ex:197-199, 234` | removed |
| `lib/oli_web/live/delivery/remix_section.ex:145`, `lib/oli/delivery/remix.ex:48, 132` | removed; admins use the `{:admin, author, section}` mount |
| `lib/oli_web/live/sections/overview_view.ex:114` | **done**: also excludes `is_preview`, in the query before paging (`exclude_hidden`, `sections.ex:301-313`) |
| `lib/oli_web/live/workspaces/instructor/index_live.ex:203, 383` | keep (legacy hidden sessions, outside delivery) |
| `lib/oli_web/preview_context.ex:244-245` | **done**: a legacy hidden-user session counts as no real login when an admin enters delivery, so it is never kept as the shared user |
| `lib/oli/scenarios/section_ops.ex` (`revise_section_resource!`) | **done**: assessment-setting updates act as the scenario's author, passed in by `ManipulateHandler` (`section_ops.ex:17, 38, 68`) |

## Data leaving Torus

None of these paths has a hidden-user guard today. They are recorded as pre-existing behavior and are not changed by this ticket.

| Path | Today | Handling |
|---|---|---|
| LMS grade passback (`Grading.send_score_to_lms`, `GradeUpdateWorker`) | no hidden/preview guard | follows (pre-existing, unchanged) |
| Certificate granting and emails (`CertificationEligibility`, `GrantedCertificates`) | no guard | follows (pre-existing, unchanged) |
| xAPI (`XAPI.emit`) | no guard; datasets exclude `research_opt_out` | follows (open roster/analytics question) |
| GenAI (LLM feedback, dialogue) | hidden admins excluded only by accident, because `:current_user_id` was never set | follows the section configuration (confirmed by product) |
