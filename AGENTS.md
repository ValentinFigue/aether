# aether — discipline rules for other agents (Vibe Code, Codex)

This file is the portable equivalent of aether's Claude Code block. On Claude
Code, hooks enforce the checkpoints below automatically; here nothing
intercepts a tool call, so this file plus the installed aether skills are the
whole discipline. Invoke them deliberately at each checkpoint — nothing will
nudge you if you forget.

The lifecycle: **plan → build → swarm → integrate → review → ship**

| Stage | Command | Plugin |
|---|---|---|
| plan | `critique-plan` | whetstone |
| build | `bonsai-first` | bonsai |
| swarm | `flock-next` · `flock-status` · `swarm-shepherd` | murmuration |
| integrate | `sync-main` | splice |
| review | `critique-diff` · `critique-pr` · `interview-pr` · `address-pr` | temper |
| ship | `draft-commit` · `draft-pr` · `draft-changelog` · `draft-summary` · `watch-pr` | cairn |
| outside the lifecycle | `draft-config` | trellis |

`draft-config` (trellis) sits outside the lifecycle: it writes the
`.aether/config` the others read.

`flock-next`/`flock-status` (murmuration) run parallel coding sessions off the
committed plan files in `.aether/swarm/queue/`. The session writes code and
commits; only the wrapper pushes branches and opens PRs, and the session's
agent profile denies `git push` and `gh pr` outright — the checkpoints above
run inside each session, they are not bypassed by being headless.

One rule rides along at every stage: `sync-docs` (temper) — keep documentation
and docstrings true to the code in the same change that alters it.

Every skill degrades gracefully without the `aether` CLI — config reads fall
back to documented defaults — so these rules work on a machine where aether was
never installed. The one write path, `draft-config`'s `aether config set`, needs
the CLI and says so.

---

## Planning — `critique-plan`

Before implementing any non-trivial change, present a plan and run
`critique-plan` on it. Catch blockers at plan time — not at review time and not
at incident time.

Run it when the proposed work:

- Spans more than 2 files
- Introduces a new module, class, or public API
- Involves a database migration or schema change
- Touches authentication, permissions, or secrets handling
- Changes a function signature that has external callers

Skip it for typo fixes, single config values with no downstream effect, and
pure additions with no importers.

After presenting a plan, run the critique immediately rather than waiting to be
asked. After user feedback changes the scope, re-critique the revised plan.

If 🔴 blockers are found, do not proceed to implementation. Present the
blockers and wait for the user to resolve them or explicitly override.

---

## Building — `bonsai-first`

When editing `.py` / `.ts` / `.tsx` files, prefer the bonsai AST tools over
`sed`/`grep`/`awk` for structural operations (rename, move, find references,
signature changes) — text tools miss imports, re-exports, and type references.
This needs the bonsai MCP servers; if they are not configured, say so and fall
back to text tools, stating the risk.

Reach for it proactively:

- Before deleting a function or class — confirm it has no live references first
- After any rename or move — the change must propagate everywhere, not just the
  definition site
- When this session has touched more than 3 files in one module — check for
  orphaned symbols before committing

Always dry-run a mutating bonsai tool and review the diff before applying.

---

## Integrating — `sync-main`

When the working branch falls behind the base, run `sync-main` rather than
merging by hand: it merges base into the current branch, resolves the conflicts
by reading both sides' intent, verifies through `aether check`, and commits —
never pushing.

Its contract is the part worth knowing by heart: a dirty tree stops the run, a
conflict it cannot explain keeps its markers and stays unstaged, and `--rebase`
refuses on a branch with a pushed upstream unless `--force` makes the rewrite
explicit. `--dry-run` reports the conflicts it would raise, touching nothing.

---

## Reviewing — `critique-diff`, `critique-pr` and `interview-pr`

`critique-diff` reviews what you are about to commit. Run it before any
`git commit` or `git push` when:

- The diff touches more than 10 files or 200 lines
- A new module, class, or file was created
- Any function signature changed
- Always, regardless of size, when the diff touches authentication or
  permissions, database migrations, public API contracts, or secrets

`critique-pr` reviews what someone is about to merge. Run it once the PR is
open and before merging when the PR spans more than one subsystem, when commits
landed after the description was written, or when CI is green and the PR
*looks* ready — exactly when nobody re-reads it.

`interview-pr` is for the PRs a one-shot review fails on: too complex to follow,
heading for "5K changes: LGTM". It walks the reviewer through the PR area by
area, asks their opinion one question at a time, and drafts every agreed change
request as a PR comment with context — nothing reaches the PR during the
interview; at the end the reviewer is asked which drafts to post. Run it
deliberately when asked to be walked through a PR; it is interactive and never
advances before the reviewer answers.

`address-pr` resolves what reviewers already asked: every comment on the PR,
gathered with its thread state so resolved and outdated ones are skipped and
named, mapped to a resolution plan — one conventional commit per logical
change, ambiguities as questions — that waits for approval before anything
changes. The replies it drafts are one or two lines in the PR author's own
voice, matched from their past comments, and nothing is posted without
`--post`.

Severity contract:

- 🔴 Blocker — do not push; fix first
- 🟡 Significant — fix before the next session or document the exception
- 🟢 Minor — fix when convenient; still worth tracking

Never bypass a 🔴 finding without a written reason in the commit message.

---

## Shipping — `draft-commit`, `draft-pr`, `draft-changelog`, `draft-summary`

| Moment | Command |
|---|---|
| About to `git commit` | `draft-commit` |
| About to open or update a PR | `draft-pr` (`--apply` to publish it) |
| PR is open and under CI | `watch-pr` — poll the checks, triage failures, alert or merge |
| After a version bump in any manifest | `draft-changelog` |
| A user-visible change lands, in a project whose config declares a fragment model | `draft-changelog` — it prints the fragment file or `[Unreleased]` bullet to write now |
| After a sprint, milestone, or release | `draft-summary` |

Prime moments: run `draft-commit` right after a review comes back clean, and
`draft-pr` while the branch's context is still live. Neither command commits,
pushes, or writes anything unless `--apply` was passed.

`watch-pr` owns the wait between review and merge: bounded polls of
`gh pr checks`, triage that reads the failed logs and looks for the root
cause, an alert by default. Merging requires an APPROVED reviewDecision, a
review record covering the *current* head, and an explicit `--merge` for that
PR — a timeout is an alert, not a verdict.

---

## What is different without Claude Code

- No hooks fire, so nothing enforces the checkpoints above — the agent reading
  this file is the enforcement.
- The `# aether:skip` / `# temper:skip` trailing-comment bypass markers do
  nothing here; they are hook directives. Skipping is a decision you make by
  simply not invoking the skill.
- There is no plan-mode gate: `critique-plan` is invoked on the plan you
  present, wherever it lives.
