# AGENTS.md

This file provides guidance to AI Agents when working with code in this repository.

## Project Overview

OLI Torus is a sophisticated learning engineering platform built with Elixir/Phoenix (backend), Gleam for shared typed functional subsystems, and TypeScript/React (frontend). It provides course authoring and delivery capabilities with tight LMS integration via LTI 1.3.

## Essential Commands

### Backend (Elixir/Phoenix)

```bash
# Install dependencies
mix deps.get

# Run development server
mix phx.server

# Run tests
mix test

# Run specific test file
mix test test/path/to/test_file.exs

# Format code
mix format

# Reset database
mix ecto.reset

# Generate a database migration
mix ecto.gen.migration add_posts_table
```

#### Codex Mix Commands

Mix 1.19+ opens a loopback TCP socket for `Mix.PubSub`, which is blocked by the default Codex
sandbox. Run `mix format`, `mix test`, `mix compile`, and other Mix commands with escalated
sandbox permissions on the first attempt. Keep escalation scoped to the specific Mix command.

### Frontend (TypeScript/React)

```bash
# Navigate to assets directory first
cd assets

# Install dependencies
yarn install

# Run tests
yarn test

# Run specific test
yarn test path/to/test

# Format code
yarn format
```

### Shared Gleam

```bash
# Navigate to the Gleam project first
cd gleam

# Download dependencies
gleam deps download

# Run tests on the BEAM target
gleam test --target erlang

# Run tests on the JavaScript target
gleam test --target javascript

# Check formatting
gleam format --check src test
```

## High-Level Architecture

### Backend Structure (Elixir/Phoenix)

The backend follows Phoenix context pattern with clear separation of concerns:

#### Core Contexts (`lib/oli/`)

- **Authoring**: Project management, collaboration, content creation
- **Delivery**: Section management, student progress, grading
- **Activities**: Extensible activity framework with registration system
- **Resources**: Content versioning with resource/revision pattern
- **Publishing**: Publication and deployment workflow
- **LTI**: LTI 1.3 integration for LMS connectivity
- **Accounts**: User and author management

#### Web Layer (`lib/oli_web/`)

- **Controllers**: Traditional HTTP endpoints
- **LiveViews**: Real-time interactive UI components
- **API**: REST endpoints for frontend integration
- **Plugs**: Middleware for auth, authorization, request processing

### Shared Gleam Structure

Located in `gleam/`:

- **src/**: Shared Gleam source compiled for BEAM and, where needed, JavaScript
- **src/torus_math.gleam**: Public math API boundary for parser and evaluator work
- **src/math/**: Internal math AST, lexer, parser, validation, formatting, and equality modules
- **test/**: Gleam tests that should cover shared behavior directly

### Frontend Structure (TypeScript/React)

Located in `assets/src/`:

- **apps/**: Main application entry points (AuthoringApp, DeliveryApp, etc.)
- **components/**: Reusable UI components
- **components/activities/**: Activity type implementations
- **hooks/**: Phoenix hooks and React custom hooks
- **state/**: Redux state management
- **phoenix/**: Phoenix/LiveView integration code

### Key Architectural Patterns

1. **Resource/Revision Pattern**: All content is versioned through resources (containers) and revisions (specific versions)
2. **Publication Model**: Projects are published to create immutable publications, which are then deployed to sections
3. **Activity Framework**: Plugin-based system for adding new activity types via manifests
4. **Multi-tenancy**: Institution-based data separation with proper authorization
5. **Phoenix Clustering**: Horizontal scaling with distributed Erlang

## Database Schema

PostgreSQL with Ecto ORM. Key tables:

- `projects`: Course authoring projects
- `sections`: Course delivery instances
- `resources` & `revisions`: Versioned content
- `activities`: Activity configurations
- `users` & `authors`: Account management
- `enrollments`: Student-section relationships
- `attempts`: Student activity attempts

### Database Migration Policy

- Always create new Ecto migrations with the standard generator command:

  ```bash
  mix ecto.gen.migration add_posts_table
  ```

- Replace `add_posts_table` with a descriptive snake_case migration name for the schema change.
- Do not manually invent migration timestamps or filenames.
- Every migration must define both `up/0` and `down/0` explicitly.
- Do not use `change/0`, even when Ecto could infer the rollback.
- `up/0` must contain the forward migration and `down/0` must explicitly reverse it in dependency-safe order.
- Verify both migration and rollback behavior when the change is non-trivial.

## Activity Development

Activities are self-contained components with:

- Manifest file defining metadata
- Authoring component (React)
- Delivery component (React)
- Model schema (JSON)
- Evaluation logic

Example activity types: Multiple Choice, Short Answer, File Upload, Multi-Input, etc.

## Testing Approach

- **Backend**: ExUnit tests in `test/` directory
- **Gleam**: `gleam test` tests in `gleam/test`, with shared BEAM/browser behavior verified on both Erlang and JavaScript targets
- **Frontend**: Jest tests alongside source files
- Use factories for test data generation
- Integration tests for critical workflows
- Keep the ExUnit portion of a successful `mix test` run clean: once ExUnit starts, output should
  contain only its normal progress dots and summary. Existing setup output from migrations, runtime
  configuration, and seeds that execute before ExUnit starts is acceptable.
- ExUnit captures logs emitted during each test globally through `test/test_helper.exs` and prints
  them when that test fails. If a test needs to verify emitted logs, wrap the relevant code in
  `capture_log(...)`.
- Logs from `setup_all`, `on_exit`, orphaned processes, or activity between tests are outside normal
  per-test capture. Capture intentional output at its source, and fix unexpected output as a process
  lifecycle or test-isolation problem; do not disable Logger's default handler for the entire suite.
- Do not use `IO.puts/1`, `IO.inspect/2`, or similar ad hoc output in tests or test-only setup unless
  the output is explicitly captured and asserted. Fix compiler warnings and asynchronous process or
  database-ownership errors rather than suppressing them.
- After changing test configuration or shared test support, run the full `mix test` suite and confirm
  that the ExUnit portion of a successful run has no output beyond its progress and summary.
- Always run tests before committing

## Branch Workflow

Follow `guides/process/development.md` and the `integration_branch_workflow` skill
for branch setup. Work expected to fit in one PR uses a single feature branch
from `master` with a PR targeting `master`. No feature-branch naming format is
required, but direct-to-master branches should avoid integration naming conventions
(`integ-*`, `integration/**`, `story/*`, `bug/*`, and `task/*`).
Use integration branches for work expected to span multiple implementation PRs.
Every PR to `master` requires one Development (`torus-dev`) and one QA (`torus-qa`) approval; developer
review comes first by convention. Required checks and the merge queue still apply.

## UI Workflow

When a task includes implementing, reconciling, or validating UI against a Figma design, route the work through the repo-local `ui_workflow` skill documented at `.agents/ui-workflow/README.md`.

Treat that workflow as the canonical path for Figma-backed UI implementation.

Important:

- Keep per-iteration workflow memory outside the repo under `~/.codex/memories/oli-torus-ng/ui-work/`.
- Only promote durable learnings and workflow changes back into the repo.

## Code Reviews

When a code review is requested (e.g., with @codex review), the review must always consult the guidelines in the .review directory.

Use the appropriate guideline file(s) based on the nature of the changes in the PR:

- .review/elixir.md → Backend / Elixir code changes
- .review/gleam.md → Shared Gleam code changes
- .review/performance.md → Performance considerations
- .review/requirements.md → Verification of PRD requirements
- .review/security.md → General security review
- .review/ui.md → UI and frontend changes
- .review/audit.md → New writes that may need an audit event (advisory)

### Rules for Applying Guidelines

- Always perform a security review.
- Always perform a performance review.

For other reviews (Elixir, Gleam, UI, Requirements, Audit), only apply the relevant guideline files if the PR contains those types of changes. The requirements
review should be run when a `docs/exec-plans/**/prd.md` file is added or
changed in the PR.

Example: If a PR does not include any UI changes, skip the UI review.

The review process should first assess the scope of the PR, then load the appropriate guidelines from .review and use them to structure the findings.

## Common Development Tasks

### Adding a New Page/LiveView

1. Create LiveView module in `lib/oli_web/live/`
2. Add route in `lib/oli_web/router.ex`
3. Create corresponding templates if needed
4. Add tests in `test/oli_web/live/`

### Modifying Activities

1. Update activity manifest in `assets/src/components/activities/[activity_type]/`
2. Modify authoring/delivery components
3. Update model schema if needed
4. Test both authoring and delivery modes

### Working with Resources/Content

1. Use `Oli.Resources` context for content operations
2. Always work with revisions, not resources directly
3. Respect the publication model - don't modify published content
4. Use proper authorization checks

## Important Considerations

- **LTI Context**: Many features depend on LTI launch context from LMS
- **Multi-tenancy**: Always scope data by institution/section
- **Versioning**: Content is immutable once published
- **Real-time Updates**: Use Phoenix PubSub for real-time features
- **Background Jobs**: Use Oban for async processing
- **Caching**: Leverage Cachex for performance-critical paths

## Documentation Paths

- When referencing repository documents, always use paths relative to the repository root.
- Do not use absolute filesystem paths in documentation.
- Prefer forms like `docs/...`, `lib/...`, `test/...`, or `assets/...` when citing files in markdown or planning artifacts.

## Code Style Guidelines

- Follow Elixir formatting standards (use `mix format`)
- Follow Gleam formatting standards (use `gleam format`)
- Always put alias and import statements at the top of a file
- Add documentation for all new or modified public API functions.
- Document private functions only when the documentation materially improves clarity, especially
  for complex behavior, non-obvious constraints, or important implementation decisions.
- TypeScript code uses ESLint configuration
- React components should be functional with hooks
- Prefer composition over inheritance
- Keep contexts focused and cohesive
- Bootstrap-style classes and dedicated Sass/CSS stylesheets are deprecated for new UI work.
- Prefer Tailwind utility classes and established component-framework patterns for new UI and
  reusable styling.
- When modifying UI that already makes extensive use of Bootstrap classes or dedicated Sass/CSS,
  preserve the existing approach when replacing it would introduce unnecessary risk or expand the
  task substantially.
- When the risk is low, migrate the modified UI surface away from deprecated Bootstrap or
  stylesheet-based styling instead of adding more of it.
- Rarely use "if", prefer "case" statements
- Use the "with" construct to avoid nested "case" statements

## Debugging Tips

- Use `IO.inspect` for Elixir debugging
- Browser DevTools for React debugging
- Phoenix LiveDashboard at `/admin/live_dashboard` (dev mode)
- Check `assets/webpack.config.js` for frontend build configuration
- Database queries can be inspected with Ecto query logging
