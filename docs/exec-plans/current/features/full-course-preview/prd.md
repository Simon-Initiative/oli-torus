# Full Course Preview - Product Requirements Document

Jira: [MER-6217](https://eliterate.atlassian.net/browse/MER-6217) (epic MER-6158, User Preview November 2026).
Delivery is split into sub-tasks on the integration branch `story/MER-6217-full-course-preview`:

| Sub-task | Owns |
|---|---|
| [MER-6235](https://eliterate.atlassian.net/browse/MER-6235) | Shared preview section: creation, project association, preview marker, Publish-driven updates, exclusion from listings and section management |
| [MER-6236](https://eliterate.atlassian.net/browse/MER-6236) | Authorized launch view, readiness checks and automatic navigation to Learn |
| [MER-6237](https://eliterate.atlassian.net/browse/MER-6237) | Reset Preview for a failed preview section |
| [MER-6241](https://eliterate.atlassian.net/browse/MER-6241) | Author-linked preview user across launch, enrollment, rendering, navigation and activities |
| [MER-6238](https://eliterate.atlassian.net/browse/MER-6238) | Publish entry point, preview banner and student-only shell |
| [MER-6239](https://eliterate.atlassian.net/browse/MER-6239) | Full Course Preview card on Review |

Design source: Figma "User Preview Overhaul" (`S8qAFhjjlnRyTHCg2Dyb8p`). Review states: nodes `484-13117`, `484-13490`, `545-51183`, `545-51964`. Publish page: `546-53431`, `546-54200`. Course preview: `553-14997`, `563-30474`. The exact node per screen is confirmed when each UI sub-task starts.

## Problem and desired outcome

Authors can preview individual pages from their working content, but they cannot walk through an entire course as students experience it, with real course navigation and the published structure. The existing product/template preview depends on a product and logs a shared hidden user into the browser, which is not suitable for project authors.

Authors need to open the latest published version of their project as a complete student-facing course, know which version they are viewing, and know that draft changes are not included. Preview must not affect their real accounts, learners, or ordinary course sections.

## Scope and non-goals

### In scope

- One shared preview section per project, built from the latest publication on the first authorized launch and kept current by every successful Publish.
- A launch view used by both entry points. It waits while the preview updates, opens Learn when ready, and offers Reset Preview when the update failed.
- Preview runs as the author's dedicated preview user, without changing the author's or any learner's login.
- A Full Course Preview card on Review and a Preview published course action on Publish.
- A preview banner with a primary Exit Preview that closes the tab.
- Preview sections stay out of ordinary section listings and section-management screens.

### Non-goals

- Per-author preview sections, automatic progress reset, refresh at launch time, or periodic content synchronization.
- Cleanup, deletion or retention handling of retired preview sections or superseded preview users.
- Redesigning the Publish table. The new table in Figma is out of scope.
- Previewing draft (unpublished) content.
- An instructor view selector in Full Course Preview, which is always student-only.
- Excluding preview users from user listings. That belongs to [MER-6225](https://eliterate.atlassian.net/browse/MER-6225), noted there on 2026-12-10.

## Users and use cases

- **Project author:** opens Full Course Preview from Review or Publish. They navigate the published course as a student and interact with activities, then exit by closing the tab. Progress persists across launches until a failed-state reset.
- **Admin:** same as an author, for any project. Their preview user is enrolled as an instructor but sees the student-only presentation.
- **Author of a project with draft changes:** sees the published version used and how many draft changes are excluded.
- **Author of a never-published project:** learns that publishing is required and is sent to Publish.
- **Learners, instructors and ordinary sections:** unaffected. They never see preview sections or preview users.

## Requirements and constraints

The canonical requirements are in [requirements.yml](requirements.yml). Each requirement's title names its owning sub-task.

### Product constraints

- Both entry points open the same latest published version through the same launch view. Readiness checks never create tabs or schedule updates.
- Ordinary updates preserve attempts and progress. Active graded attempts may keep older content revisions. Only an explicit Reset Preview on a failed preview yields fresh progress, and it affects everyone sharing that project preview.
- Exit Preview closes the tab. There is no return tracking, fallback redirect or logout.

### Accessibility

- All actions are keyboard operable, with logical focus order and visible focus. Course navigation in preview remains keyboard accessible.
- The card has a programmatically associated heading, actions have descriptive names, and publication details and excluded draft counts are readable text.
- Opening a new tab is communicated in advance.
- Status is never conveyed by color alone. Dynamic status changes are announced without moving focus.

### Robustness

Preview creation, Publish, background updates and reset run concurrently and can fail or retry independently. The implementation must prevent inconsistent states without adding protection beyond these cases:

- Each project has exactly one current preview section, and concurrent creation does not duplicate it.
- No successful publication is missed, and a rolled-back Publish leaves no work behind.
- Obsolete or out-of-order work never moves a section backward or touches a retired or replacement section.
- A failed update or reset exposes no partial result and stays recoverable.
- Readiness is derived from persisted section, publication and live-job state, not from job history (Oban prunes it) or broadcasts alone.

### Agreed decisions (2026-12-10)

- **Marker:** preview sections use the existing section `type` field with a new `:preview` value instead of a new column. `type` is a string column, so `:preview` is mutually exclusive with `:enrollable` and `:blueprint`, and retired sections keep it. Some listings already filter on `type == :enrollable`. Queries that do not filter by type, and code that treats anything other than `:blueprint` as enrollable, must be audited (FR-006).
- **Ownership:** MER-6235 owns preview-section exclusion from listings, blocking section management, and creating the section without schedule, surveys, payments or open enrollment. MER-6238 owns bypassing non-applicable learner flows in the preview shell. MER-6241 owns auditing delivery paths that pattern-match `type: :enrollable`. These notes were added as Jira comments on 2026-12-10.
- **Process:** this PRD, `requirements.yml` and the follow-up architecture and plan live in this directory and cover all sub-tasks. Each sub-task implements its phase without its own PRD.

### Dependencies

- The author preview-user resolver, reset, markers and enrollment-role rule from [MER-6220](https://eliterate.atlassian.net/browse/MER-6220) are already on master via MER-6276. MER-6241 consumes them.
- The shared delivery-context handling from [MER-6225](https://eliterate.atlassian.net/browse/MER-6225) is required by MER-6241.
- MER-6223's student presentation (My Notes, learner Class Notes) and the existing template preview banner are reused by MER-6238.

### Open decisions

- **Project deleted or archived:** what happens to its preview section. This is not covered by the ticket, and the proposal is to leave it unchanged (no cleanup) and confirm in the architecture.
- **Section title shown in Learn:** whether the preview section shows the project title or a distinct label. To confirm with design when MER-6238 starts.
