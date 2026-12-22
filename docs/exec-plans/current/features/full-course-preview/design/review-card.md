# UI Implementation Brief: Review page cards (MER-6239)

## Design Sources

- Primary source: Figma "User Preview Overhaul" (`S8qAFhjjlnRyTHCg2Dyb8p`), Review page frames.
- Supporting sources:
  - [publish-entry-and-preview-banner.md](publish-entry-and-preview-banner.md) (MER-6238), for the shared token decisions, the script-opened tab and the Publish title treatment.
  - The current Review pages: `lib/oli_web/live/workspaces/course_author/review_live.ex` and the legacy `lib/oli_web/live/qa/qa_live.ex`.
- Jira references: [MER-6239](https://eliterate.atlassian.net/browse/MER-6239), parent [MER-6217](https://eliterate.atlassian.net/browse/MER-6217).
- Figma node ids / links:
  - Title and both cards, published with draft changes: [`546:54272`](https://www.figma.com/design/S8qAFhjjlnRyTHCg2Dyb8p/User-Preview-Overhaul?node-id=546-54272)
  - Full Course Preview card, never published: [`546:54510`](https://www.figma.com/design/S8qAFhjjlnRyTHCg2Dyb8p/User-Preview-Overhaul?node-id=546-54510)
  - Full Course Preview card, published without draft changes: [`546:54719`](https://www.figma.com/design/S8qAFhjjlnRyTHCg2Dyb8p/User-Preview-Overhaul?node-id=546-54719)
  - No design exists for the page after a review has run, for dark mode or for narrow viewports.

## Implementation Surface

- Surface: `liveview/heex`
- Target user flow:
  1. The author opens Review and sees the title and two cards: Automated Review and Full Course Preview.
  2. "Run review" runs the existing automated review. Its results (last-reviewed summary, filters, warnings list and details) stay below the cards.
  3. "Open full course preview" opens `/workspaces/course_author/:project_id/full_course_preview` (MER-6236) in a new tab. Review stays unchanged.
  4. "Go to Publish" navigates to the project's Publish page in the same tab.
- Card states:

| Element | Never published | Published, no draft changes | Published, draft changes |
|---|---|---|---|
| Badge | "Publish to unlock" (muted) | "Published vX.Y.Z" (teal) | "Published vX.Y.Z" (teal) |
| Description | "Explore the course as a student in the latest published version of your project." | same | same |
| Draft notice | none | none | "N draft changes are not included." (orange) |
| Supporting text | "Publish your project to enable full course preview. Individual pages can be previewed before publishing." | "Uses published vX.Y.Z. Draft edits do not appear here." | same as no draft changes |
| Actions, in order | Go to Publish | Open full course preview | Go to Publish, Open full course preview |

- Responsive considerations:
  - Default layout: two cards side by side, equal height, 14px apart. Figma widths are 466px and 779px, a 3:5 ratio.
  - Stack the cards below `lg`, because the 200px sidebar leaves too little room for two columns. Automated Review comes first.
  - Do not use Figma's fixed widths and heights. Text and actions wrap at 200 to 400% zoom without clipping.
- Interaction/state considerations:
  - Figma prototypes hover for all three buttons. Use the `Button` primitive's hover and `focus-visible` states.
  - "Run review" keeps `phx-click="review"`, `phx-disable-with="Reviewing..."` and its current id.
  - Singular notice: "1 draft change is not included."
  - Each card is a `<section>` labelled by its `h3`. The page title stays an `h2`, as in the other workspace pages.
  - The new tab is announced in the accessible name: sr-only "(opens in a new tab)".
  - The notice is conveyed by text; its icon is decorative.
  - The state is resolved on mount and does not change while the page is open, so the card needs no loading state or live announcement.

## Design System Alignment

- Shared vs local decision:
  - Buttons: `extend existing design_tokens shared primitive`. Compose `Button.button` `:primary` and `:secondary`, `:sm`. No new variant.
  - Status badge: `keep feature-local`. The `Badge` primitive is a square, bold course-builder tag (`rounded text-sm font-bold`); this one is a semibold pill.
  - Draft notice: `keep feature-local`. Figma names it "Flash Message", but it is a static inline notice with one use.
  - Card shell: `keep feature-local`. Both cards share one private component.
- Rationale:
  - The MER-6238 brief deferred a neutral `Badge` variant until this card showed a second use. It does not: the shape, weight and colors differ from Publish's badge, so there is nothing to extract.
- Existing design-system references consulted: `docs/design_tokens.md` conventions through the skill references, `assets/tailwind.tokens.js`, the `Button` and `Badge` primitives.

## Token Mapping

| Element | Figma value | Torus token | Dark value |
|---|---|---|---|
| Page background | — | `bg-Background-bg-primary`, already set by the workspace layout | `#0D0C0F` |
| Card background | `surface/surface-secondary` `#FFFFFF` | `bg-Surface-surface-secondary` | `#2B282E` |
| Card border | `border/border-subtle` `#E6E9F2` | `border-Border-border-subtle` | `#2B282E` |
| Title, headings, description | `text/text-high` `#353740` | `text-Text-text-high` | `#EEEBF5` |
| Never-published supporting text | `text/text-low` `#45464C` | `text-Text-text-low` | `#BAB8BF` |
| Published supporting text | `text/text-high` `#353740` | `text-Text-text-high` | `#EEEBF5` |
| Published badge | `#DCF3F5` / `#00525C` | `bg-Fill-Accent-fill-accent-teal text-Text-text-accent-teal` | `#364147` / `#87D7E0` |
| Publish to unlock badge | `#E6E9F2` / `#353740` | `bg-Fill-Accent-fill-accent-muted text-Text-text-high` | `#2F2C33` / `#EEEBF5` |
| Draft notice | `#FFECDE` / `#A94F0E` | `bg-Fill-Accent-fill-accent-orange text-Text-text-accent-orange` | `#4C3F39` / `#FFB387` |
| Primary buttons | `fill/buttons/fill-primary` `#0073E5` | `!bg-Fill-Buttons-fill-primary hover:!bg-Fill-Buttons-fill-primary-hover` over `Button` `:primary`, as in MER-6238 (its default is `fill-primary-bold`) | `#0062F2` |
| Secondary button | `#8AB8E5` / `#006CD9`, no fill | `Button` `:secondary` with `!bg-transparent hover:!bg-Fill-Buttons-fill-tertiary-hover`, as on Publish | `#FFFFFF80` / `#FFFFFF` |

- Background / surface: see table.
- Text: see table.
- Border / divider: see table.
- Fill / accent: see table.
- Icon: `stroke-current` for both icons, so they follow the text color. In Figma the warning icon is `#A94F0E`, the same as its text.
- Spacing / layout:
  - Title to cards and between cards: 14px (`gap-3.5`).
  - Cards: `rounded-xl border p-4` (12px card padding plus the 4px inner wrapper), shadow `shadow-[0px_2px_10px_0px_rgba(0,50,99,0.05)]`, already used by the dashboard tiles. Grid: `grid gap-3.5 lg:grid-cols-[3fr_5fr]`.
  - Card heading: `px-1 pb-2`. In Figma it sits 4px to the right of the content below.
  - Badge: `rounded-full px-3 py-1`, plus 4px on the right of the label (`pr-4`). Badge to description: 10px (`gap-2.5`).
  - Notice: `rounded-lg p-3`, `gap-2` between icon and text, 10px below the description.
  - Notice to supporting text: 12px (`gap-3`). Supporting text to actions: 18px. Between actions: 8px (`gap-2`).
  - Never published: 6px between the two paragraphs and 24px (`gap-6`) before the action.
  - Pin the actions of both cards to the bottom (`flex flex-col`, `mt-auto`). This gives Figma's larger gap in the state without a notice and lines up the actions when heights are equal.
- Typography (Open Sans, the default sans family):
  - Page title: Heading/S.600, `text-2xl font-semibold leading-8`. Reuse Publish's `mt-5`, which compensates for the workspace header.
  - Card headings: Heading/XS.600, `text-lg font-semibold leading-6`.
  - Descriptions: Body/M.500, `text-base font-medium leading-6`.
  - Never-published supporting text: Body/M.400, `text-base font-normal leading-6`.
  - Published supporting text: Label/S.400, `text-sm font-normal leading-4`.
  - Badge: Label/S.600, `text-sm font-semibold leading-4`. Notice: Label/S.700, `text-sm font-bold leading-4`.
- Dark mode:
  - Every color is a semantic token with a dark value.
  - The dark card border equals the dark card background. The card still stands out from the page background (`#2B282E` on `#0D0C0F`).
  - The muted badge almost matches the dark card (`#2F2C33` on `#2B282E`). Its text stays readable, but the pill outline is nearly lost. See open questions.
- Token gaps requiring approval: none.

## Icon Mapping

- Existing icons to reuse:
  - Draft notice: `OliWeb.Icons.warning_16` with `class="size-4 shrink-0 stroke-current"`. Its path is identical to the Figma asset.
  - Open full course preview: `OliWeb.Icons.chevron_right` with `class="-rotate-90 h-4 w-4 stroke-current"`, as on Publish.
- Icons that need extension: none.
- Notes on surface-specific icon implementation: wrap both icons in an `aria-hidden="true"` element. Do not download the Figma assets.

## Component Reuse Plan

- Existing components/patterns to reuse:
  - `Button.button`, with `navigate` for Go to Publish.
  - The client-side `JS.dispatch("phx:template-preview-open", detail: %{url: ...})` from `PublicationDetails`, so Exit preview can close the tab.
  - `Utils.render_version/3` for the version. The draft-change count comes from a count query (see [plan.md](../plan.md), phase 11), not from the full publication diff.
- Components to extend: none.
- Proposed extractions:
  - One function component with both cards, rendered by the two Review pages. It receives the project, the preview state (version and count) and the Publish path, which differs between the two pages.
- States that must be supported:
  - The three publication states, with singular and plural counts.
  - Default, hover, `focus-visible` and reviewing (disabled) for the buttons.
  - Existing results below the cards: none yet, no warnings, and warnings with filters and selection.

## File Targets

- Primary implementation files:
  - `lib/oli_web/live/workspaces/course_author/review_live.ex`: title, cards, preview state.
  - `lib/oli_web/live/qa/qa_live.ex`: the same cards. The ticket names this file, and the sidebar of the legacy authoring layout still links to it (`_project_sidebar.html.eex`).
- Shared component targets: none modified.
- Feature-local component targets: a new module next to `PublicationDetails`, for example `lib/oli_web/live/projects/review_cards.ex`.
- Styling/token touch points: none. `assets/styles/authoring/project/review.scss` keeps styling the results.
- Tests:
  - `test/oli_web/live/workspaces/course_author_test.exs` asserts the removed "Preview Course" link and needs updating.
  - New Review LiveView tests for both pages.

## Open Questions / Requires Approval

The user approved the proposals below on 2026-12-22.

- Unmapped colors or tokens: none.
- Missing design states:
  - Results after a review has run are not designed. Proposal: keep their markup, styles and behavior, and place them below the cards with consistent spacing.
  - The narrow layout is not designed. Proposal: stack the cards below `lg`.
  - Dark mode is not designed. Proposal: use the tokens above, and add a subtle border to the "Publish to unlock" badge in dark mode if the browser check confirms that the pill is lost.
- Ambiguous interactions:
  - Figma says "Individual pages can be previewed before publishing". That is still true through the page editor's preview.
- Reuse/extraction decisions needing confirmation: none.
- Anything else that should be confirmed before coding:
  - Jira asks to preserve "the chart". Neither Review page has a chart. This brief reads it as the existing results area (filters, warnings list and details).
  - Copy follows Figma: "Run review" replaces "Run Review", which existing tests assert.

Next step: implement phases 11 and 12 of [plan.md](../plan.md) with `harness-develop`.
