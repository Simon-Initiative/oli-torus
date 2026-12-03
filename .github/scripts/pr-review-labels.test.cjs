const assert = require("node:assert/strict");
const { test } = require("node:test");
const {
  computeLabels,
  getTeamMembers,
  syncOpenPullRequests,
  syncPullRequest,
} = require("./pr-review-labels.cjs");

const teams = { dev: ["dev-a", "dev-b"], qa: ["qa-a"] };

const user = (login, type = "User") => ({ login, type });
const review = (login, state, type = "User") => ({
  user: user(login, type),
  state,
});

function pr({
  draft = false,
  base = "master",
  author = "author",
  requested = [],
} = {}) {
  return {
    draft,
    base: { ref: base },
    user: user(author),
    requested_reviewers: requested.map((login) => user(login)),
  };
}

const labelCases = [
  [
    "draft PR gets no labels",
    pr({ draft: true }),
    [review("dev-a", "COMMENTED")],
    [],
  ],
  ["new PR waits on dev", pr(), [], ["dev", "needs-review"]],
  [
    "dev requested individually takes it",
    pr({ requested: ["dev-a"] }),
    [],
    ["dev", "in-review"],
  ],
  [
    "dev comment-only review takes it",
    pr(),
    [review("dev-a", "COMMENTED")],
    ["dev", "in-review"],
  ],
  [
    "dev changes requested stays in dev review",
    pr({ requested: ["dev-a"] }),
    [review("dev-a", "CHANGES_REQUESTED")],
    ["dev", "in-review"],
  ],
  [
    "QA review before dev keeps the PR waiting on dev",
    pr(),
    [review("qa-a", "CHANGES_REQUESTED")],
    ["dev", "needs-review"],
  ],
  [
    "QA requested before dev keeps the PR waiting on dev",
    pr({ requested: ["qa-a"] }),
    [],
    ["dev", "needs-review"],
  ],
  [
    "bot review is ignored",
    pr(),
    [review("chatgpt-codex-connector[bot]", "COMMENTED", "Bot")],
    ["dev", "needs-review"],
  ],
  [
    "non-member review is ignored",
    pr({ requested: ["outsider"] }),
    [review("outsider", "APPROVED")],
    ["dev", "needs-review"],
  ],
  [
    "author's own review is ignored",
    pr({ author: "dev-a" }),
    [review("dev-a", "COMMENTED")],
    ["dev", "needs-review"],
  ],
  [
    "pending review is ignored",
    pr(),
    [review("dev-a", "PENDING")],
    ["dev", "needs-review"],
  ],
  [
    "dismissed approval returns to dev in review",
    pr(),
    [review("dev-a", "DISMISSED")],
    ["dev", "in-review"],
  ],
  [
    "changes requested after approval revokes it",
    pr(),
    [review("dev-a", "APPROVED"), review("dev-a", "CHANGES_REQUESTED")],
    ["dev", "in-review"],
  ],
  [
    "comment after approval keeps it",
    pr(),
    [review("dev-a", "APPROVED"), review("dev-a", "COMMENTED")],
    ["qa", "needs-review"],
  ],
  [
    "logins match case-insensitively",
    pr(),
    [review("Dev-A", "APPROVED")],
    ["qa", "needs-review"],
  ],
  [
    "one dev approval is enough despite another dev's changes request",
    pr(),
    [review("dev-a", "APPROVED"), review("dev-b", "CHANGES_REQUESTED")],
    ["qa", "needs-review"],
  ],
  [
    "non-master PR waiting on dev",
    pr({ base: "sub-task/MER-1-thing" }),
    [],
    ["dev", "needs-review"],
  ],
  [
    "non-master PR in dev review",
    pr({ base: "story/MER-1-thing", requested: ["dev-b"] }),
    [],
    ["dev", "in-review"],
  ],
  [
    "non-master PR approved by dev gets no labels",
    pr({ base: "integ-MER-1" }),
    [review("dev-a", "APPROVED")],
    [],
  ],
  [
    "dev-approved master PR waits on QA",
    pr(),
    [review("dev-a", "APPROVED")],
    ["qa", "needs-review"],
  ],
  [
    "QA requested after dev approval takes it",
    pr({ requested: ["qa-a"] }),
    [review("dev-a", "APPROVED")],
    ["qa", "in-review"],
  ],
  [
    "QA review before dev approval counts once the PR reaches QA",
    pr(),
    [review("qa-a", "CHANGES_REQUESTED"), review("dev-a", "APPROVED")],
    ["qa", "in-review"],
  ],
  [
    "both approvals mean ready to merge",
    pr(),
    [review("dev-a", "APPROVED"), review("qa-a", "APPROVED")],
    [],
  ],
  [
    "QA approval without dev approval stays in dev",
    pr(),
    [review("qa-a", "APPROVED")],
    ["dev", "needs-review"],
  ],
];

for (const [name, input, reviews, expected] of labelCases) {
  test(`computeLabels: ${name}`, () => {
    assert.deepEqual(computeLabels({ pr: input, reviews, teams }), expected);
  });
}

function apiFixture({
  pulls = [],
  reviews = {},
  labels = [],
  teamErrors = {},
} = {}) {
  const calls = [];
  const notFound = () => Object.assign(new Error("Not Found"), { status: 404 });
  const members = { "torus-dev": ["Dev-A"], "torus-qa": ["qa-a"] };
  const rest = {
    pulls: {
      get: async ({ pull_number }) => ({
        data: pulls.find((pull) => pull.number === pull_number),
      }),
      list: "pulls.list",
      listReviews: "pulls.listReviews",
    },
    teams: {
      getByName: async ({ team_slug }) => {
        calls.push(["team", team_slug]);
        if (teamErrors[team_slug]) throw teamErrors[team_slug];
        return { data: { slug: team_slug } };
      },
      listMembersInOrg: "teams.listMembersInOrg",
    },
    issues: {
      getLabel: async ({ name }) => {
        calls.push(["getLabel", name]);
        if (!labels.includes(name)) throw notFound();
        return { data: { name } };
      },
      createLabel: async ({ name, color }) => {
        calls.push(["createLabel", name, color]);
        labels.push(name);
      },
      addLabels: async ({ issue_number, labels: added }) => {
        calls.push(["addLabels", issue_number, added]);
      },
      removeLabel: async ({ issue_number, name }) => {
        calls.push(["removeLabel", issue_number, name]);
      },
    },
  };
  const paginate = async (endpoint, parameters) => {
    if (endpoint === "pulls.list") return pulls;
    if (endpoint === "pulls.listReviews")
      return reviews[parameters.pull_number] ?? [];
    if (endpoint === "teams.listMembersInOrg") {
      return members[parameters.team_slug].map((login) => user(login));
    }
    throw new Error(`unexpected endpoint ${endpoint}`);
  };

  return {
    calls,
    github: { rest, paginate },
    context: { repo: { owner: "Simon-Initiative", repo: "oli-torus" } },
  };
}

function openPull(number, { labels = [], fork = false, ...rest } = {}) {
  return {
    ...pr(rest),
    number,
    state: "open",
    head: {
      repo: {
        full_name: fork ? "someone/oli-torus" : "Simon-Initiative/oli-torus",
      },
    },
    labels: labels.map((name) => ({ name })),
  };
}

test("getTeamMembers returns lowercase logins for both teams", async () => {
  const { github, context, calls } = apiFixture();
  assert.deepEqual(await getTeamMembers({ github, context }), {
    dev: ["dev-a"],
    qa: ["qa-a"],
  });
  assert.deepEqual(calls, [
    ["team", "torus-dev"],
    ["team", "torus-qa"],
  ]);
});

test("getTeamMembers fails when a team is inaccessible", async () => {
  const error = Object.assign(new Error("Not Found"), { status: 404 });
  const { github, context } = apiFixture({ teamErrors: { "torus-qa": error } });
  await assert.rejects(getTeamMembers({ github, context }), error);
});

test("syncPullRequest swaps only managed labels and keeps others", async () => {
  const { github, context, calls } = apiFixture({
    pulls: [openPull(7, { labels: ["dev", "in-review", "bug"] })],
    reviews: { 7: [review("dev-a", "APPROVED")] },
    labels: ["dev", "in-review", "bug", "qa", "needs-review"],
  });

  const result = await syncPullRequest({
    github,
    context,
    teams,
    pullNumber: 7,
  });

  assert.deepEqual(result, { number: 7, labels: ["qa", "needs-review"] });
  assert.deepEqual(calls, [
    ["removeLabel", 7, "dev"],
    ["removeLabel", 7, "in-review"],
    ["getLabel", "qa"],
    ["getLabel", "needs-review"],
    ["addLabels", 7, ["qa", "needs-review"]],
  ]);
});

test("syncPullRequest makes no calls when labels are already correct", async () => {
  const { github, context, calls } = apiFixture({
    pulls: [openPull(7, { labels: ["dev", "needs-review"] })],
  });

  await syncPullRequest({ github, context, teams, pullNumber: 7 });

  assert.deepEqual(calls, []);
});

test("syncPullRequest creates missing labels without touching existing ones", async () => {
  const { github, context, calls } = apiFixture({
    pulls: [openPull(7)],
    labels: ["dev"],
  });

  await syncPullRequest({ github, context, teams, pullNumber: 7 });

  assert.deepEqual(calls, [
    ["getLabel", "dev"],
    ["getLabel", "needs-review"],
    ["createLabel", "needs-review", "fbca04"],
    ["addLabels", 7, ["dev", "needs-review"]],
  ]);
});

test("syncPullRequest removes all review labels from a draft", async () => {
  const { github, context, calls } = apiFixture({
    pulls: [openPull(7, { draft: true, labels: ["qa", "in-review"] })],
  });

  await syncPullRequest({ github, context, teams, pullNumber: 7 });

  assert.deepEqual(calls, [
    ["removeLabel", 7, "qa"],
    ["removeLabel", 7, "in-review"],
  ]);
});

test("syncOpenPullRequests skips fork PRs", async () => {
  const { github, context, calls } = apiFixture({
    pulls: [
      openPull(1, { fork: true }),
      openPull(2, { labels: ["dev", "needs-review"] }),
    ],
  });

  const results = await syncOpenPullRequests({ github, context, teams });

  assert.deepEqual(results, [
    { number: 1, skipped: true },
    { number: 2, labels: ["dev", "needs-review"] },
  ]);
  assert.deepEqual(calls, []);
});
