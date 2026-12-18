# UI Implementation Brief: Publish entry and preview banner (MER-6238)

## Design Sources

- Primary source: Figma "User Preview Overhaul" (`S8qAFhjjlnRyTHCg2Dyb8p`), Publish page and Course preview frames.
- Supporting sources:
  - Torus design-system Buttons (`4pTqLuqHbALAbZ31wvIHIX`, node `1007-140`) and Colors (node `5-31`).
  - MER-6215's bank question preview banner, `lib/oli_web/templates/activity_bank/question_preview.html.heex`. The parent story asks to reuse "the same preview banner implemented in MER-6215".
  - The MER-6236 launch view, `lib/oli_web/live/workspaces/course_author/full_course_preview_live.ex` (primary Exit with `window.close()`).
- Jira references: [MER-6238](https://eliterate.atlassian.net/browse/MER-6238), parent [MER-6217](https://eliterate.atlassian.net/browse/MER-6217).
- Figma node ids / links:
  - Publish header block: `546:55564` (title, description, Connect with LTI 1.3, badge, button and status sentence; in scope since 2026-12-18)
  - Latest Publication badge: `546:56049`
  - Preview published course button: `546:56056`
  - Preview Mode banner: `563:30491`
  - Exit preview button: `563:31766`

## Publish header alignment (2026-12-18)

After the manual pass, the user asked to match the whole Publish header block (`546:55564`) to Figma:

- The legacy "Publication Details" heading is removed; Figma has none.
- Title "Publish": Heading/S.600, `text-2xl font-semibold leading-8 text-Text-text-high`, 24px below the 56px workspace header as in the Figma page frames (content at y=80). The shared workspace container sits partly under the header, so the Publish title adds `mt-5` locally rather than changing the container used by every workspace page.
- Description and status sentence: Body 16/24 regular (`text-base font-normal leading-6`), not headings. The no-changes copy follows the published-state frame: "Last published <date>. There are no changes since last publish." (Figma ends it with a colon although no list follows; a period is used.)
- Connect with LTI 1.3: outlined, no fill, `border-Text-text-link text-Text-text-link` (`#1B67B2`, dark `#99CCFF`), 16px regular, `fa-link` icon (closest match to the Figma chain icon; `OliWeb.Icons` has no link icon), right-aligned on the description row from `sm` up and stacked below it on narrow screens.
- Preview published course: no fill (`!bg-transparent`), as in Figma. Hover uses `Fill-Buttons-fill-tertiary-hover` (also used by the LTI button), with the primitive's hover border and text.

## Implementation Surface

- Surface: `liveview/heex`
- Target user flow:
  1. On Publish (`PublishLive` and the legacy `PublishView`, both render `OliWeb.Projects.PublicationDetails`), an author sees the restyled "Latest Publication: vX.Y.Z" badge with a "Preview published course" secondary button beside it.
  2. Activating the button opens `/workspaces/course_author/:project_id/full_course_preview` (MER-6236's `FullCoursePreviewLive`) in a new tab, opened from a script. The Publish tab stays unchanged.
  3. The launch view waits, then enters Learn in that same tab. Every student page of the preview section shows the "Preview Mode" banner above the delivery header.
  4. "Exit preview" closes the tab, assuming success.
- Responsive considerations:
  - The banner pushes content down. It does not overlay the header.
  - Below `sm`, the banner stacks the label and the button, centered, like MER-6215 and the template banner.
  - The badge and button wrap onto two lines at narrow widths and at 200–400% zoom (`flex-wrap`). Nothing is clipped.
- Interaction/state considerations:
  - The button needs default, hover and `focus-visible` states. Figma shows only default; use `Button` `:secondary`.
  - Exit preview needs default, hover and `focus-visible` states. Figma shows only default; reuse MER-6215's treatment.
  - The new-tab behavior is announced through the accessible name, with sr-only text "(opens in a new tab)".
  - The button renders only when a latest publication exists, which matches the badge's existing condition. Unpublished projects show neither.
  - Exit must close a script-opened tab. A plain `target="_blank"` link is not enough: after the launch view redirects to Learn, the tab's history is longer than one entry and browsers refuse `window.close()`. Open the tab with `window.open(url, "_blank")`. Verify in the browser that Chrome, Firefox and Safari allow the close when the tab was opened with `noopener`.

## Design System Alignment

- Shared vs local decision:
  - Preview published course button: `extend existing design_tokens shared primitive`. Compose `OliWeb.Components.DesignTokens.Primitives.Button` with `variant={:secondary} size={:sm}`; no new variant is needed.
  - Latest Publication badge: `keep feature-local`. The `Badge` primitive is an identification tag (`text-sm font-bold`, accent colors). Figma's badge is a neutral 16px regular label. MER-6239's Review card shows the same published version, so it is a candidate for a `Badge` variant once a second use exists.
  - Preview Mode banner: `keep feature-local`. Adapt `Layouts.template_preview_banner/1`, as the ticket asks, with a variant for the full course preview. The banner is preview-domain chrome, not a generic feedback component.
- Rationale:
  - Buttons are the first shared extraction target, and `Button` already covers this design.
  - The badge and the banner each have one or two preview-specific uses. Extracting either now would be early centralization.
  - The template/product banner keeps its current look and its `DELETE` exit. It is not restyled on purpose (user decision, 2026-12-18).
- Existing design-system references consulted: Buttons, Colors, `docs/design_tokens.md`, `assets/tailwind.tokens.js`.

## Token Mapping

| Element | Figma value | Torus token | Dark value |
|---|---|---|---|
| Banner background | `light/blue/300` `#DEECFF` | `bg-Fill-Accent-fill-accent-blue` (as in MER-6215) | `#363B59` |
| Banner bottom border | `border/border-subtle` `#E6E9F2` | `border-Border-border-subtle` | `#2B282E` |
| Banner label text | `text/text-high` `#353740` | `text-Text-text-high` | `#EEEBF5` |
| Banner shadow | `Shadow/shadow-surface` (0 2 10 `#0032631A`) | `shadow-[0_2px_10px_rgba(0,50,99,0.10)]` (as in MER-6215; no Tailwind token exists) | same |
| Exit button fill | `fill/buttons/fill-primary` `#0073E5` | `!bg-Fill-Buttons-fill-primary`, hover `!bg-Fill-Buttons-fill-primary-hover` (MER-6215 overrides `Button` `:primary`, whose default is `fill-primary-bold`) | outlined, see below |
| Exit button text/icon | `text/text-white` | `text-Text-text-white`, icon `stroke-current` | `#FFFFFF` |
| Exit button, dark mode | not designed | MER-6215 treatment: `dark:border dark:border-white/50 dark:!bg-transparent dark:hover:border-white dark:hover:!bg-white/10 dark:focus-visible:!outline-white` | — |
| Badge background | `#E6E9F2` (raw hex in Figma) | `bg-Fill-Accent-fill-accent-muted` | `#2F2C33` |
| Badge text | `#353740` (raw hex) | `text-Text-text-high` | `#EEEBF5` |
| Secondary button border | `border/border-bold` `#8AB8E5` | from `Button` `:secondary`: `border-Border-border-bold` | `#FFFFFF80` |
| Secondary button text | `text-button-secondary` `#006CD9` | from `Button` `:secondary`: `text-Specially-Tokens-Text-text-button-secondary` | `#FFFFFF` |

- Background / surface: banner `Fill-Accent-fill-accent-blue`. The secondary button uses `Surface-surface-background` (from `Button`).
- Text: `Text-text-high`, `Text-text-white`, `Specially-Tokens-Text-text-button-secondary`.
- Border / divider: `Border-border-subtle` (banner), `Border-border-bold` (button).
- Fill / accent: `Fill-Buttons-fill-primary` and `-hover` (Exit), `Fill-Accent-fill-accent-muted` (badge).
- Icon: `stroke-current`, inheriting the button text color.
- Spacing / layout:
  - Banner: `px-4 py-5 sm:px-12`, three-column grid `sm:grid-cols-[1fr_auto_1fr]` so the label is centered and Exit sits at the end. Figma's 82px height comes from `py-5` plus the 32px button and the border.
  - Badge to button gap: `gap-3` (12px). Badge padding: `px-2 py-1`, `rounded` (4px).
  - Button: `Button` `:sm` (`h-8 px-6`, `rounded-md`, `gap-2`), which matches Figma's 24/8 padding and 6px radius.
- Typography:
  - Banner label: Heading/XS.700, `font-['Open_Sans'] text-lg font-bold leading-6`.
  - Buttons: Label/S.600, `text-sm font-semibold leading-4` (from `Button`).
  - Badge: Body 16/24 regular, `text-base font-normal leading-6`.
- Dark mode:
  - No dark designs exist. Every value above is a semantic token with a dark variant, or follows MER-6215's dark Exit treatment.
  - A primary-blue fill on the dark banner `#363B59` has weak contrast, which is why MER-6215 switches to an outlined white button in dark mode.
  - Check text and focus-ring contrast (WCAG AA) in both themes in the browser.
- Token gaps requiring approval: none. The Figma badge uses raw hex values (`#E6E9F2`, `#353740`) that map exactly to `Fill-Accent-fill-accent-muted` and `Text-text-high`.

## Icon Mapping

- Existing icons to reuse:
  - Exit preview: `OliWeb.Icons.exit` with `class="h-4 w-4 -scale-x-100 stroke-current"`, wrapped in `<span aria-hidden="true">`, exactly as MER-6215 does. Figma's `20px/Exit` rotated 180°, shown at 16px, matches.
  - Preview published course: `OliWeb.Icons.chevron_right`, `aria-hidden`. Its default `class` is `-rotate-90`, so a custom class must keep the rotation: `class="-rotate-90 h-4 w-4 stroke-current"`.
- Icons that need extension: none.
- Notes on surface-specific icon implementation: HEEx uses `OliWeb.Icons`. Do not download or inline the Figma SVG assets.

## Component Reuse Plan

- Existing components/patterns to reuse:
  - `Button.button` `:secondary` `:sm` with an `icon_right` chevron for Preview published course.
  - `Button.button` `:primary` `:sm` with an `icon_right` exit icon and MER-6215's class overrides for Exit preview. Use `type="button"` with `onclick="window.close()"`, the same pattern as `FullCoursePreviewLive` and `page_preview.html.heex`.
  - MER-6215 banner markup and classes as the visual reference.
- Components to extend:
  - `OliWeb.Components.Delivery.Layouts.template_preview_banner/1`: add a full-course-preview variant (for example a `full_course_preview` boolean or a `kind` attribute, chosen during implementation).
    - Template/product variant: unchanged markup, classes and `DELETE` exit link.
    - Full course preview variant: MER-6215 visuals, the "Preview Mode" label and an Exit button that closes the tab.
    - Keep `role="region"`, labelled by the visible "Preview Mode" text (`aria-labelledby`), so the landmark name matches what is shown.
    - Render the label as text, not a heading, because each delivery page owns its own `h1`.
  - The delivery layouts that already render the banner: `student_delivery.html.heex`, `student_delivery_lesson.html.heex`, `page.html.heex`. They pass the new assign for preview sections.
  - `OliWeb.Projects.PublicationDetails`:
    - Restyle the badge, replacing Bootstrap `badge badge-secondary` with token classes.
    - Wrap the badge and the new button in a `flex flex-wrap items-center gap-3` row.
- Proposed extractions: none now. After MER-6239, consider a neutral `Badge` variant for the published-version label if the Review card uses the same badge.
- States that must be supported:
  - Button: default, hover, `focus-visible` (outline from `Button`), keyboard activation (Enter/Space), hidden when there is no publication.
  - Exit: default, hover, `focus-visible`, light and dark.
  - Banner: present on every preview-section delivery page (Home, Learn, lessons, pages, Notes/Explorations/Practice), at increased zoom and in both themes; absent in ordinary sections and in template/product previews (which keep their own banner).

## File Targets

- Primary implementation files:
  - `lib/oli_web/live/projects/publication_details.ex`: badge restyle, button row.
  - `lib/oli_web/components/delivery/layouts.ex`: banner variant.
  - `lib/oli_web/components/layouts/student_delivery.html.heex`, `student_delivery_lesson.html.heex`, `page.html.heex`: pass the full-course-preview assign.
  - The plug or `on_mount` that sets the template preview assigns: set the new assign when the section is `type: :preview`. Locate it during implementation.
- Shared component targets: none modified. `Button` is consumed as-is.
- Feature-local component targets: the banner variant in `Layouts`, the badge markup in `PublicationDetails`.
- Script-opened tab: a small client-side handler, either a Phoenix hook or `JS.dispatch` plus a listener, that calls `window.open(url, "_blank")` on button activation. Reuse an existing hook if one exists.
- Styling/token touch points: none. Token files are not changed.
- Tests: `test/oli_web/components/delivery/layouts_test.exs`, `test/oli_web/live/publish_live_test.exs`.

## Open Questions / Requires Approval

- Unmapped colors or tokens: none.
- Missing design states:
  - Hover, focus and dark-mode states for both buttons and the banner are not designed. They follow the `Button` primitive and MER-6215.
  - The narrow-viewport banner layout is not designed. It follows MER-6215's stacked layout.
- Ambiguous interactions:
  - Resolved (2026-12-18): the banner scrolls with the page (non-sticky). The delivery header is already sticky, a sticky banner plus header would use about 120px permanently, and that hurts reflow at 200–400% zoom (WCAG 1.4.10). The banner shows again at the top of every page, as the template preview banner does in the same layouts. MER-6215's banner is sticky because its standalone page has no app header.
  - Whether `window.open` with `noopener` still allows `window.close()` from the opened tab in every supported browser. To verify in the browser before choosing the `noopener` setting.
- Reuse/extraction decisions needing confirmation: a neutral `Badge` variant, deferred until MER-6239 shows a second use.
- Anything else that should be confirmed before coding:
  - The section title shown in Learn (open in `fdd.md`, deferred to MER-6238). To be decided with the user when implementation reaches it.
  - Bypassing learner flows (surveys, onboarding, schedule-dependent views) is a MER-6238 requirement (AC-030), but it is not a visual design item.
