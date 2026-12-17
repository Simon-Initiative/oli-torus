# Curriculum filter for the authoring media library

Authors can narrow the page editor’s media picker to library items already used in a Unit or Module. This gives authors on large projects a way to find assets in the part of the course they are editing.

## Picker behavior

- Add a labeled **Curriculum** dropdown at the lower left of the picker footer, opposite Cancel and OK or Select. Start each opening at **All items**, which shows the existing project library, including assets that have yet to be used. The current media type selection still applies.
- List Units and Modules in curriculum order, with Modules indented under their Units. Use the current unpublished title, the established authoring number, and the project’s configured container label, such as **Topic 7 · Sampling**. Use Unit and Module defaults for missing labels. Deeper Sections contribute descendant pages to results and are omitted from the dropdown.
- When the author selects a container, immediately replace the grid or list with a loading indicator and an accessible status message. Keep the dropdown and type filter usable. Show an empty state for zero matches and a retryable error for a failed request.
- While a container is active, retain its complete result set in picker memory. Apply the existing media type filters, filename search, and sort to that set. Switching to **All Media** in the type filter shows all matched file kinds within the current scope. Returning to **All items** resumes the normal project library.
- Check that the confirmation action cannot submit an item hidden by a curriculum change. Preserve upload-and-select by returning to **All items** after a successful upload from a scoped view, where the new upload can be selected before it is used on a page. Remove a successfully archived item from the local results.

## Authoring hierarchy and lookup

1. The project-authorized picker options endpoint uses `AuthoringResolver.curriculum_outline/1` with the same working publication and numbering as curriculum navigation. It builds the hierarchy from lightweight revision fields and project `customizations`. The response contains only the resource IDs, display labels, and nesting of live containers at levels 1 and 2.
2. Add a scoped result endpoint in the existing media API. Check project access with the existing authoring permission check. Anchor the requested stable resource ID to a live Unit or Module reachable from the working publication root. Derive a descendant page relation on demand with a recursive CTE through the working publication’s resource mappings and container `children`. Descend through every container level and deduplicate page IDs. Resolve membership and content in the same statement so a newly moved page is read in its current scope.
3. `contained_pages` is populated for delivery sections and keyed by `section_id`. An authoring project can have several delivery sections with independent outlines and published revisions, or none. The recursive query serves the same page-membership purpose for the working publication and avoids adding a second table that must stay in sync on curriculum edits.
4. Apply one strict recursive `jsonb_path_query` to each live descendant page revision’s saved `content`. Use a fixed set of recognized element types and extract their actual URL fields from matched objects. Deduplicate URLs and match them to non-archived media rows owned by the same project. A partial index on project and URL digest supports the match, and the query also checks the full URL. The scoped endpoint uses existing media item serialization and returns all matched metadata in one response. The lookup has a 10-second database timeout. Ordinary browsing continues through its existing paginated endpoint.

Relevant code includes `lib/oli/publishing/authoring_resolver.ex`, `lib/oli/delivery/sections/contained_page.ex`, `lib/oli/qa/utils.ex`, `lib/oli/authoring/media_library.ex`, and `lib/oli_web/controllers/api/media_controller.ex`.

### Media references

Start with block and inline images (`img` and `img_inline`), audio, and each source in a video’s `src` array. Cover other explicit library references in saved page JSON, including video posters and captions, library-backed links and embedded HTML, and supported page fields such as pronunciation audio and dialog portraits. Match known fields against the project library. External URLs appear only when they resolve to an existing library record. Verify the saved forms of supported legacy media against fixtures before finalizing the extractor.

This release searches saved page JSON. Media stored only in activity revisions, adaptive models, page metadata, or remote embeds is outside that boundary. Media referenced by separately versioned activities is a future consideration.

`Oli.Qa.Utils.elements_of_type/2` establishes the recursive JSONPath pattern. Its default lax mode can duplicate hits by unwrapping arrays during recursive traversal. Use the strict form already used by the authoring resolver’s hyperlink lookup and deduplicate matched URLs explicitly. Measure the cost of limiting page revisions before extraction with `EXPLAIN (ANALYZE, BUFFERS)` on a representative large draft before deciding whether an index or precomputed authoring relation is warranted. [PostgreSQL 18 JSON functions and operators](https://www.postgresql.org/docs/18/functions-json.html)

## Request handling and integration

Use the existing page editor picker entry points, with a shared footer control and one shared implementation for scoped media state. The page editor uses both `UrlOrUpload` and the connected `MediaManager` directly. Wire the footer through both paths and keep it scoped to the media-library tab where applicable. Reuse existing grid, list, selection, and status components and keep the scoped data separate from the paginated Redux cache.

Track the selected container separately from the running request. Start the first request immediately and retain only the latest pending selection. For example, if Unit 1 is in flight while the author selects Unit 3 and then Unit 5, keep showing the loading state, ignore Unit 1’s response, and start Unit 5 after Unit 1 settles. Unit 3 generates no request. Selecting **All items** restores unscoped browsing immediately and clears the queued scope. A later scoped choice still waits for the active request to settle. Ignore responses after the picker closes. Type, filename, and sort changes do not invoke the scoped endpoint.

## Verification

- Verify hierarchy labels, numbering, and option order against an unpublished rename and reorder, including partially customized labels. Verify pages nested under deeper Sections match their parent Unit and Module.
- Verify project permissions, invalid scope IDs, moved and deleted pages, draft versus published content, supported nested media shapes, repeated references, archived assets, and reused URLs across projects.
- In the page editor, verify both grid and list, empty results, retry, keyboard use, default scope on reopen, and confirmation after switching scopes. Use deferred responses to confirm the first-and-latest request behavior and that repeated changes to the type filter make zero additional scoped requests.
- On local PostgreSQL 18, the final indexed query ran in about 81 ms for a 500-page Unit and 23 ms for a 25-page Module in a synthetic 5,000-page draft with 500,000 library rows across projects. The database plan used the new index and applied JSONPath only to the scoped pages. Production hierarchy load time, scoped query time, and response size remain unmeasured.
