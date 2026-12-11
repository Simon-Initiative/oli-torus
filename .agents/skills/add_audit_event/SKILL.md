---
name: add_audit_event
description: >
  Add an audit event to an unaudited write in Torus, or add a missing detail to an existing event, end to end: catalog definition, field policy, `*.Audited` facade command, caller rewiring, example, generated reference, and tests. Use when the `audit` AI reviewer flags a write, or when a developer asks to audit a create, update, or delete of configuration, access, accounts, enrollments, credentials, content structure, or money. Takes one finding at a time: a `file:line`, what the write does, and optionally a suggested event.
---

## Purpose

Make one write attributable in the audit log, the same way the existing events are built and
tested. The event must be recorded in the same transaction as the write, so a failed audit insert
rolls the change back.

## Input

One finding, in free text. It needs:

1. **Where**: the write or its caller, as `file:line` (several lines for one operation are fine).
2. **What**: the action, in one sentence.
3. **Suggested event** (optional): an existing event to extend. Treat it as a hint; this skill
   chooses and validates the final event.

The output of the `audit` reviewer (`.review/audit.md`) already has this shape. If several findings
are given, handle them one at a time, each with its own proposal and approval.

## Workflow

### 1. Investigate (read only)

- Re-read the cited lines; line numbers may have drifted.
- Confirm the write is really unaudited (see section 2 of `.review/audit.md`). If it is already
  audited, say so and stop.
- Find **every** caller of the raw writer (`grep -rn`), including tests, seeds, Mix tasks, jobs,
  API controllers, and MCP tools. Note which ones own a transaction.
- Read the facade of the area (`grep -rn "use Boundary" lib` lists them) and one existing command
  in it with the closest shape. Typical shapes:
  - a plain `Command.insert/update/delete` (for example `lib/oli/institutions/audited.ex`);
  - a wrapper around an existing writer with a domain lock, a locked before-state, a nested write,
    and `Auditing.append` (for example `configured/4` in `lib/oli/gen_ai/audited.ex`);
  - a `*_multi` variant for callers that own the transaction, with an affected user or author
    (for example `remove_collaborator_multi/4` in `lib/oli/authoring/audited.ex`).
- Find candidate events in `docs/design-docs/audit-log-events.md`: its Families table lists every
  family with its events, and each event section lists actors, entity types, affected person,
  change fields, detail keys, and an example of the stored event. `definitions.ex` is the source of
  truth; the examples come from `test/support/audit/event_examples.ex`.
- Read the candidate event in `lib/oli/auditing/event_catalog/definitions.ex` and its field
  policy in `lib/oli/auditing/event_catalog/fields.ex`.

### 2. Propose and wait for approval

Present a short design before editing anything:

- **Event**: extend an existing event or add a new one, with its family, label, and description.
  Verify that a suggested name exists in `definitions.ex`; never carry over an invented name.
- **Entity, scope, affected, refs**: entity type and ID, scope IDs, and the affected user or author.
- **Actor and source** at each caller.
- **Fields**: which columns are recorded as values, which as `:secret`, which are excluded and why,
  and any pseudo keys.
- **No-op**: whether an unchanged write records nothing (`no_op: :skip`) or always records
  (`:lifecycle`).
- **Facade function** and which callers move to it; which callers stay on the raw writer and why.
- **Example of the stored event**, in the format of `docs/design-docs/audit-log-events.md`: event
  name, entity, actor and source, affected, scope, and each change with its operation and before
  and after values (a secret shows as `changed (hidden)`). When extending an existing event, copy
  its current example from the reference, show the extended one, and mark what is new. For example:

  ```
  ai_service_settings_changed   (extended)
  entity:  ai_service  "provider:3"  label "OpenAI main"
  actor:   author 12 (admin), source: ui
  changes:
    base_url  set  "https://old/v1" -> "https://api.openai.com/v1"
    api_key   set  changed (hidden)            <- new: secret marker
    enabled   set  true -> false               <- new field in the policy
  ```

- **Tests** to add.

Choose the family, actor, affected, and scope with these rules:

- **Family**:
  1. Extending an existing event is preferred when its family and entity type already fit.
  2. If the entity type is already in a family's `entity_types`, a new event goes in that family
     (for example, `:community` belongs to `organizations`).
  3. Otherwise choose the family of the domain: access and enrollments go to `enrollment`,
     removal, replacement, import, or restoration of authoring content goes to `authoring_content`,
     and administrative operations on the system go to `administrative_operations`.
  4. Add a new family only when none fits, and call it out separately in the proposal: it adds a
     filter to the Audit Log UI and changes the family count in the catalog test.
  5. A family is only a grouping in the catalog: stored events keep their event name, not their
     family, so a family can be renamed or an event moved later at little cost (only saved Audit
     Log links filtered by the old family break). Event names are stored and permanent, so spend
     the care on the name.
- **Actor**: the person who triggered the action at the caller (`current_author` or
  `current_user`), not the owner of the data: `Context.for_actor(user_or_author, source: ...)`.
  Jobs, teardowns, and other automatic processes use `Context.for_system(key, source: ...)`. The
  source comes from the channel: `:ui`, `:api`, `:mcp`, or `:job`.
- **Affected**: the user or author whose account or access changes, when different from the actor.
  Declare it with `affected_kinds` (and `affected_required` when every event has one) in the
  definition. Omit it when the actor acts on their own account.
- **Scope**: `project_id`, `section_id`, or `institution_id` when the action happens inside one of
  them. Scope IDs go in `scope`, not in `refs` or `details`.

For example, an administrator accepting a learner's section invitation: the actor is the
administrator (`source: :ui`), the affected account is the learner, and the scope is the
`section_id`.

Do not edit until the user approves the design.

### 3. Implement

1. **Definition** in `definitions.ex`. Merge order is base defaults, then family defaults, then
   event overrides; the keys are documented in `lib/oli/auditing/event_catalog/contract.ex`
   (`entity_types`, `actor_kinds`, `required`, `affected_kinds`, `affected_required`, `no_op`,
   `change_fields`, `detail_keys`, `ref_roles`, ...). The description has more than 20 characters
   and ends with a period. Never rename or remove a released name; only extend `change_fields` and
   `detail_keys`.
2. **Field policy** in `fields.ex`: a policy function built with `values/1` and `secrets/1`, and a
   `schema_sources/0` entry that classifies every other column with `excluded` and a reason
   (helpers `row/1`, `timestamps/0`, `scope/1`, `excluded/2`). Any field whose name matches the
   sensitive pattern (`lib/oli/auditing/sensitive.ex`) must be `:secret` unless listed in
   `not_secret/0`.
3. **Facade command** in the area's `*.Audited` module:
   - the write and its event in one transaction: `Command.run` with `Command.insert/update/delete`,
     or `Auditing.append/3` in a `Multi`;
   - take the domain lock (if the area has one) before the row lock, then read the before-state
     with `Command.lock/4`;
   - return `:skip` when nothing changed, unless the event is `:lifecycle`;
   - `event_key` is `"<entity>:<id>:<operation>"`;
   - publish PubSub changes after commit, not inside the transaction;
   - `Command.run` returns `{:error, :nested_transaction}` inside another transaction, so callers
     that own a transaction need a `*_multi` variant.
4. **Raw write**: move it into the facade's private module (`@moduledoc false`, hidden by
   `use Boundary, exports: []`) and remove or restrict the old public writer. If other callers
   still need it and moving it would widen the change, keep it and say so in the report.
   A new facade module must be added to the Boundary `deps` in `lib/oli.ex`, `lib/oli_web.ex`,
   `lib/oli/constellation.ex`, and `test/support/live_component_tests.ex`.
5. **Callers**: rewire them to the facade with the real actor and source.
6. **Example**: a `defp spec(:event_name)` in `test/support/audit/event_examples.ex`; use
   `Changes.secret_record()` for secret fields.
7. **Released names**: add a new event name to `test/support/audit/released_event_names.txt`. No
   test enforces this step.
8. **Catalog test**: update `@expected` and the event and family counts in
   `test/oli/auditing/event_catalog_test.exs` for a new event.
9. **Generated reference**: regenerate `docs/design-docs/audit-log-events.md` with
   `MIX_ENV=test mix run --no-start test/support/audit_log_event_reference.exs`.
10. **Audit Log UI**: nothing per event is needed; filters, families, and change rows come from the
    catalog. Add friendlier value names or field titles in
    `lib/oli_web/live/admin/audit_log/value_labels.ex` only when the raw
    values are unreadable.

### 4. Test

- **Facade test**: created, updated, unchanged (`:skip`), deleted, and a rollback when the audit
  insert fails (`reject_audit_inserts/0`, with `async: false`). For secrets, assert with
  `stored_audit_fields/1` that the value never reaches the stored event.
- **Caller side-effect test** for every rewired caller:
  `assert_audited(:event_name, project_id: ..., actor: author, source: :ui)` returns exactly one
  event; `audit_events/2` returns a list, oldest first (`test/support/test_helpers.ex`).
- Confirm every new test fails first: break the code, run the test, restore, and check the file is
  unchanged.
- Run the catalog tests, which enforce most steps above:
  `test/oli/auditing/event_catalog_test.exs`, `test/oli/auditing/contracts_test.exs`,
  `test/oli/auditing/field_policy_drift_test.exs`, `test/oli/auditing/event_reference_test.exs`,
  and `test/oli_web/live/admin/audit_log_live_test.exs`.

### 5. Report

Summarize the event, the fields and secrets, the callers rewired and any left on the raw writer,
and the tests added. Do not commit unless the user asks.
