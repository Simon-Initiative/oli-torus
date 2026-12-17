# Audit Coverage Review Checklist

> Use this file to flag new writes that may need an audit event and have none. This review is
> advisory: report each candidate once, with its file and line, and let the author decide.

---

## 1) What the audit log covers

The audit log records **administrative and attributable changes**: who changed configuration,
access, accounts, enrollments, content structure, or money, and what changed. The event catalog
lives in `lib/oli/auditing/event_catalog/definitions.ex`. The Families table in
`docs/design-docs/audit-log-events.md` lists every family and its events, and each event section
describes what the event records.

It does **not** cover ordinary learning behavior or bookkeeping. Do not flag:

- page visits, student answers, attempt progress, automatic scoring, or analytics and xAPI events;
- ordinary editing of page and activity content, including creating pages and activities;
  curriculum structure, learning objectives, and removal or replacement of content are audited;
- caches, counters, timestamps such as `last_used_at` or `last_seen_at`, health checks, probes,
  locks, and other derived or bookkeeping state;
- background job state (Oban args, retries) when the job's own business write is already audited;
- writes in tests, `test/support/**`, seeds, dev-only modules (`**/dev/**`), or Mix tasks used only
  in development;
- synchronization the system performs on someone's behalf that is not that person's choice (for
  example, copying a browser cookie-consent choice into the account at sign-in).

---

## 2) How a write counts as audited

A write is already audited when any of these holds:

- it goes through an `*.Audited` facade (`grep -rn "use Boundary" lib` lists them), such as
  `Oli.Accounts.Audited`, `Oli.Delivery.Sections.Audited`, or `Oli.GenAI.Audited`;
- the same transaction or `Ecto.Multi` calls `Oli.Auditing.append/3`, `Oli.Auditing.insert/1`, or
  `Oli.Auditing.insert_all/1`, or a `Command.run` / `Command.insert` / `Command.update` /
  `Command.delete` pipeline;
- it runs inside a facade command that already records an event for the same operation **and**
  that event's changes or details include what this write changes.

A facade call that records an event **without** the detail this write adds (for example, a
duplicate that copies grants but records only `project_duplicated`) is a partial gap: flag it as a
missing detail, not a missing event.

---

## 3) What to look for in the diff

Only flag code the diff **adds or changes**. For each candidate, confirm from the surrounding code
that none of the conditions in section 2 hold before reporting it.

- [ ] **New write paths on sensitive data**: `Repo.insert/insert!/update/update!/delete/delete!`,
      `insert_all`, `update_all`, `delete_all`, `insert_or_update`, or `Ecto.Multi.insert/update/
      delete/insert_all/update_all/delete_all`, in a context under `lib/oli/**`, outside an
      `*.Audited` module.
- [ ] **New public context functions** that create, update, or delete configuration, access,
      accounts, enrollments, invitations, grants, credentials, institutions, communities,
      publications, or project or section structure, and that a web or API caller uses.
- [ ] **New LiveView `handle_event` clauses, controller actions, API endpoints, MCP tools, or Oban
      workers** that call such a function directly instead of an `*.Audited` facade.
- [ ] **Callers switched from a facade to a raw writer**, or a new caller of an old raw writer that
      the facade was meant to replace.
- [ ] **New migrations** that add a table or a column holding settings, access, credentials, or
      account data. A new column on a schema already listed in `Oli.Auditing.EventCatalog.Fields.
      schema_sources/0` must also be classified there; the field-policy drift test catches an
      unclassified column, so only flag it when the PR also adds a write action for it.
- [ ] **Secrets**: a new field that holds a key, token, password, or private key and that an
      audited write changes must be declared `:secret` in its field policy, so only a redaction
      marker is recorded.
- [ ] **Actor and source**: an audited call made on someone's behalf must pass an
      `Oli.Auditing.Context` with the real actor (for example, the administrator who accepts an
      invitation for a user, not the user) and the right `source` (`:ui`, `:api`, `:mcp`, `:job`).

---

## 4) How to report

Each finding is advisory: the author decides whether the write needs an event. Fill the fields
like this:

- `title`: the action and the gap, for example `GenAI Provider create/update/delete records no
  audit event`. Start it with `Missing detail:` when an existing event covers the operation but
  not what this write changes.
- `file` and `line`: the write or the caller the author would change, preferring the caller when
  the write is a shared helper. When a new migration's table or column is written by an unaudited
  path, report the write or its caller, not the migration.
- `description`: what the write changes, why it matters (access, accounts, credentials,
  enrollments, money, destructive operations, or configuration), and why it is not audited (for
  example, a raw `Repo.update` outside any `*.Audited` facade). Mention the other lines of the same
  operation here.
- `suggestion`, in this form:

  > Check whether `<action>` at `<file>:<line>` should record an audit event. If so, use the
  > `add_audit_event` skill to create it. Suggested event: `<existing event to extend>` or
  > `new event, name to be decided`.

Rules:

- Suggest only an event that exists in `lib/oli/auditing/event_catalog/definitions.ex`. When none
  fits, write `new event, name to be decided`; do not invent a name. The `add_audit_event` skill
  chooses and validates the final event.
- Group several writes of the same operation into one finding, even when they live in different
  functions: create, update, and delete of one entity, or accept and decline of one invitation.
  Report the group once, at the caller when the diff includes it, and list the other lines in
  `description`.
- Never anchor a finding on a router, migration, or schema file; anchor it on the write or its
  caller.
- When the code documents that a write is intentionally unaudited, do not report it as a finding;
  mention it in `out_of_scope_notes` only if the reason looks wrong.
- Return `findings: []` when every new write is audited or excluded.
