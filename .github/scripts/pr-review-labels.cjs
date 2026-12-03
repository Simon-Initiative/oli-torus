/**
 * Review labels for open PRs: which team must act next (`dev` / `qa`) and whether
 * a member of that team already took the review (`needs-review` / `in-review`).
 * Labels are recomputed from the PR's current state on every run, never from the
 * previous labels. See guides/process/pull-request-review-labels.md.
 */

const DEV_TEAM = "torus-dev";
const QA_TEAM = "torus-qa";
const QA_STAGE_BASE = "master";

const MANAGED_LABELS = {
  dev: { color: "1d76db", description: "Waiting on a torus-dev review" },
  qa: { color: "5319e7", description: "Waiting on a torus-qa review" },
  "needs-review": {
    color: "fbca04",
    description: "Nobody from the current team has taken this PR yet",
  },
  "in-review": {
    color: "0e8a16",
    description: "A member of the current team has taken this PR",
  },
};

// Review states that set a reviewer's verdict. COMMENTED never cancels an approval.
const DECISIVE_STATES = new Set(["APPROVED", "CHANGES_REQUESTED", "DISMISSED"]);

/**
 * Return the managed labels a PR should carry. First matching rule wins:
 * 1. Draft: none.
 * 2. No current torus-dev approval: `dev` + taken state.
 * 3. Base is not master: none (only the dev stage applies).
 * 4. No current torus-qa approval: `qa` + taken state.
 * 5. Otherwise: none (ready to merge).
 *
 * `teams` holds lowercase logins: `{ dev: Set|Array, qa: Set|Array }`.
 * `pr.requested_reviewers` lists individual (User) review requests only.
 */
function computeLabels({ pr, reviews, teams }) {
  if (pr.draft) return [];

  const dev = new Set(teams.dev);
  const qa = new Set(teams.qa);
  const author = normalize(pr.user?.login);
  const counts = (user) =>
    user?.login && !isBot(user) && normalize(user.login) !== author;

  const submitted = reviews.filter(
    (review) => review.state !== "PENDING" && counts(review.user),
  );
  const requested = (pr.requested_reviewers ?? []).filter(counts);

  const stage = (members) => {
    const isMember = (user) => members.has(normalize(user.login));
    const memberReviews = submitted.filter((review) => isMember(review.user));
    const approved = hasCurrentApproval(memberReviews);
    const taken =
      memberReviews.length > 0 || requested.some((user) => isMember(user));
    return { approved, taken };
  };

  const devStage = stage(dev);
  if (!devStage.approved) return ["dev", takenLabel(devStage)];

  if (pr.base?.ref !== QA_STAGE_BASE) return [];

  const qaStage = stage(qa);
  if (!qaStage.approved) return ["qa", takenLabel(qaStage)];

  return [];
}

/**
 * Read the active members of torus-dev and torus-qa, inherited members included.
 * Requires a token with organization Members: read. A missing or inaccessible team
 * fails instead of looking like an empty team.
 */
async function getTeamMembers({ github, context }) {
  const org = context.repo.owner;
  const members = async (team_slug) => {
    await github.rest.teams.getByName({ org, team_slug });
    const users = await github.paginate(github.rest.teams.listMembersInOrg, {
      org,
      team_slug,
      per_page: 100,
    });
    return users.map((user) => normalize(user.login));
  };

  return { dev: await members(DEV_TEAM), qa: await members(QA_TEAM) };
}

/**
 * Fetch one PR and its reviews, then set its managed labels.
 * Closed and fork PRs are left untouched.
 */
async function syncPullRequest({ github, context, core, teams, pullNumber }) {
  const { data: pr } = await github.rest.pulls.get({
    ...context.repo,
    pull_number: pullNumber,
  });
  return applyLabels({ github, context, core, teams, pr });
}

/**
 * Recompute the managed labels of every open PR in the repository.
 */
async function syncOpenPullRequests({ github, context, core, teams }) {
  const prs = await github.paginate(github.rest.pulls.list, {
    ...context.repo,
    state: "open",
    per_page: 100,
  });

  const results = [];
  for (const pr of prs) {
    results.push(await applyLabels({ github, context, core, teams, pr }));
  }
  return results;
}

async function applyLabels({ github, context, core, teams, pr }) {
  const repository = `${context.repo.owner}/${context.repo.repo}`;
  if (pr.state !== "open" || pr.head?.repo?.full_name !== repository) {
    core?.info(`#${pr.number}: skipped (closed or fork PR)`);
    return { number: pr.number, skipped: true };
  }

  const reviews = await github.paginate(github.rest.pulls.listReviews, {
    ...context.repo,
    pull_number: pr.number,
    per_page: 100,
  });

  const desired = computeLabels({ pr, reviews, teams });
  const current = pr.labels
    .map((label) => label.name)
    .filter((name) => name in MANAGED_LABELS);
  const toRemove = current.filter((name) => !desired.includes(name));
  const toAdd = desired.filter((name) => !current.includes(name));

  for (const name of toRemove) {
    try {
      await github.rest.issues.removeLabel({
        ...context.repo,
        issue_number: pr.number,
        name,
      });
    } catch (error) {
      if (error.status !== 404) throw error;
    }
  }

  if (toAdd.length > 0) {
    await ensureLabels({ github, context, names: toAdd });
    await github.rest.issues.addLabels({
      ...context.repo,
      issue_number: pr.number,
      labels: toAdd,
    });
  }

  core?.info(`#${pr.number}: ${desired.join(", ") || "no review labels"}`);
  return { number: pr.number, labels: desired };
}

// Create missing managed labels; existing ones keep their color and description.
async function ensureLabels({ github, context, names }) {
  for (const name of names) {
    try {
      await github.rest.issues.getLabel({ ...context.repo, name });
    } catch (error) {
      if (error.status !== 404) throw error;
      try {
        await github.rest.issues.createLabel({
          ...context.repo,
          name,
          ...MANAGED_LABELS[name],
        });
      } catch (createError) {
        // 422: another run created it in the meantime.
        if (createError.status !== 422) throw createError;
      }
    }
  }
}

// A reviewer's current verdict is their latest decisive review.
function hasCurrentApproval(memberReviews) {
  const verdicts = new Map();
  for (const review of memberReviews) {
    if (DECISIVE_STATES.has(review.state)) {
      verdicts.set(normalize(review.user.login), review.state);
    }
  }
  return [...verdicts.values()].includes("APPROVED");
}

function takenLabel({ taken }) {
  return taken ? "in-review" : "needs-review";
}

function isBot(user) {
  return user.type === "Bot" || user.login.endsWith("[bot]");
}

function normalize(login) {
  return (login ?? "").toLowerCase();
}

module.exports = {
  MANAGED_LABELS,
  computeLabels,
  getTeamMembers,
  syncPullRequest,
  syncOpenPullRequests,
};
