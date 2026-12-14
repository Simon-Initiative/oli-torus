# PR review labels

The `PR review labels` workflow (`.github/workflows/pr-review-labels.yml`) labels
every open PR with who must act next and whether someone already took it, so
reviewers can pick the oldest untaken PR from the PR list without opening each one.
PRs to `master` stay open after the dev review until QA approves and merges them,
so the PR list alone does not show which PRs still need a reviewer. Tracked in
[MER-6244](https://eliterate.atlassian.net/browse/MER-6244).

## Finding the next PR to review

| Role | GitHub search                                                 |
| ---- | ------------------------------------------------------------- |
| Dev  | `is:pr is:open label:dev label:needs-review sort:created-asc` |
| QA   | `is:pr is:open label:qa label:needs-review sort:created-asc`  |

Take the first result and request yourself as a reviewer; the PR then moves to
`in-review`.

## Labels

A PR in review carries exactly two labels: one for who acts, one for the state.
It never carries `dev` and `qa` at the same time.

| Dimension | Label          | Meaning                                                                  |
| --------- | -------------- | ------------------------------------------------------------------------ |
| Who       | `dev`          | Waiting on a member of `torus-dev`                                       |
| Who       | `qa`           | Waiting on a member of `torus-qa`                                        |
| State     | `needs-review` | Nobody from that team has taken it yet                                   |
| State     | `in-review`    | A member of that team is requested as reviewer or has submitted a review |

No review labels means the PR is a draft, targets a non-`master` branch and has
its dev approval, or has every approval it needs and is ready to merge. The
workflow owns these four labels: manual edits are overwritten on the next event.
The workflow creates a missing label on first use; its color and description can
be changed afterwards, but renaming it makes the workflow create it again.

## State machine

```mermaid
stateDiagram-v2
    direction LR
    DevNeeds: dev + needs-review
    DevIn: dev + in-review
    QaNeeds: qa + needs-review
    QaIn: qa + in-review
    Ready: no labels (ready to merge)

    [*] --> DevNeeds: opened / ready for review
    DevNeeds --> DevIn: dev requested or reviews
    DevIn --> DevNeeds: request removed, no dev review
    DevNeeds --> QaNeeds: dev approves
    DevIn --> QaNeeds: dev approves
    QaNeeds --> QaIn: QA requested or reviews
    QaNeeds --> DevIn: push dismisses dev approval
    QaIn --> DevIn: push dismisses dev approval
    QaIn --> Ready: QA approves
    QaNeeds --> Ready: QA approves
```

On a non-`master` base, the dev approval removes all labels instead of moving the
PR to `qa`. Converting to draft from any state removes all labels.

## Rules

On every event the workflow recomputes the labels from the PR's current state,
never from the previous labels. The first rule that matches wins.

1. Draft PR: no review labels.
2. No current approval from a `torus-dev` member: `dev`, plus `in-review` if a
   `torus-dev` member is requested as reviewer or has submitted any review
   (including dismissed ones), else `needs-review`.
3. Base branch is not `master`: no review labels. Integration, sub-task, story,
   hotfix and prerelease PRs only need the dev stage.
4. No current approval from a `torus-qa` member: `qa`, plus `in-review` if a
   `torus-qa` member is requested as reviewer or has submitted any review, else
   `needs-review`.
5. Otherwise: no review labels, ready to merge.

Who counts:

- Team is resolved by active membership of `torus-dev` or `torus-qa`, inherited
  members included, not by which team request GitHub removed. This works the same
  on PRs that never had team requests (non-`master` bases).
- Ignored: bots (for example `chatgpt-codex-connector[bot]`), the PR author, and
  users in neither team.
- During the dev stage only `torus-dev` members count. A QA review before the dev
  approval leaves the PR in `dev`; that is a process slip to correct with QA, not
  a state.
- A user has a current approval when their latest review that approves, requests
  changes or was dismissed is an approval. Comment-only reviews are skipped, so a
  comment after an approval does not cancel it. Approvals dismissed by a new push (`master` dismisses stale reviews) no
  longer count, so the PR returns to `dev` + `in-review` with the same reviewer.
- One current dev approval is enough, even if another dev requested changes.

## Implementation

- Triggers: `pull_request` (`opened`, `reopened`, `ready_for_review`,
  `converted_to_draft`, `synchronize`, `review_requested`,
  `review_request_removed`, and `edited` when the base branch changes) and
  `pull_request_review` (`submitted`, `dismissed`).
- `workflow_dispatch` recomputes every open PR. Run it from the Actions tab to
  backfill labels or to recover from missed events.
- The logic lives in `.github/scripts/pr-review-labels.cjs`. It is loaded from the
  protected default branch (`master`), never from the PR head, so a PR cannot
  change the rules it is labeled with. This also covers PRs into integration or
  story branches cut before the script existed, and rule changes apply to every PR
  once merged to `master`.
- Team membership is read with the `TEAM_MEMBERS_READ_TOKEN` secret (organization
  **Members: read**, see [Development and QA approvals](pull-request-approvals.md)).
  The default `GITHUB_TOKEN` cannot read team membership; it only writes labels.
  An inaccessible team or invalid token fails the run instead of mislabeling PRs.
- A `concurrency` group per PR cancels older runs: each run reads the current
  state, so the latest one wins.
- Fork PRs are skipped: their events get a read-only token and no secrets.

Run the local tests from the repository root:

```sh
node --test .github/scripts/*.test.cjs
```

## Known limitations and follow-ups

- Fork PRs get no labels. Fix with a scheduled reconciliation run or
  `pull_request_target`.
- No scheduled reconciliation for missed events; run the workflow by hand instead.
- No "changes requested" state: the PR stays `in-review` until approved.
- No "rework" state for when QA sends a PR back to dev for not meeting requirements.
- Conflicting dev reviews: one current dev approval is enough.
- QA must request themselves as reviewer (or submit a review) for the PR to move
  to `qa` + `in-review`.
