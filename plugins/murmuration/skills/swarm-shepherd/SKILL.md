---
name: swarm-shepherd
description: >
  Supervise a swarm of coding agents on a decomposable problem — intake,
  launch, status mirror, digest, close-out (murmuration). Use when the user
  asks to run or report on a swarm campaign, to turn a list of work items
  into queue plan files, or to launch items with the local swarm launcher.
  The executor is always "the coding agent in VS Code" — never name the
  launcher's implementation. Do not use for reviewing a PR (critique-pr) or
  resolving reviewer comments (address-pr).
user-invocable: true
argument-hint: "[intake|launch|status|digest|close-out]"
---

Supervise a swarm of coding agents (murmuration).

Parse the invocation arguments for the command: `intake`, `launch`,
`status`, `digest`, or `close-out`. No arguments means report the flock first
(run the launcher's status report locally) and ask which command to run.

## When this campaign should exist

A swarm campaign is for work that is big *and* decomposable: many items that
are independent of each other, each with a testable "done" that a coding agent
can prove on its own. A single coherent change, one deep reasoning thread, or
work whose acceptance only a human can judge stays in-session — a swarm of one
is an expensive way to write one PR. When in doubt, decompose first and see
whether the pieces survive the swarmability check below; a list that does not
survive it was never a campaign.

The writer split — never cross it:

| Artifact | Writer |
|---|---|
| Queue plan files (`.aether/swarm/queue/*.md`, committed) | you, once, after the user approves the draft |
| Code and commits | the coding agent in VS Code |
| Branch pushes and PRs | the local swarm launcher, never the session |
| Session state (`.aether/swarm/state/`, `.aether/swarm/runs/`, gitignored) | the launcher only |
| Linear mirror issues | you — status updates and drafts only |
| Notion summary | you, from the digest |

Nothing is created on any external system before the user approves the draft
in chat — silence is not a yes. Reading and searching needs no gate.

---

## Campaign knobs

Resolve once per run, from the campaign block the user maintains in this
skill's deployment notes (or chat, highest wins). Defaults are the pilot's:

| Knob | Meaning | Default |
|---|---|---|
| `campaign` | Problem being swarmed | — |
| `sources` | Where work items come from | — |
| `repo` | Target repository | — |
| `max_parallel` | Concurrent agents | 2 |
| `budget` | Max wall-clock per item | 90 min |
| `acceptance` | Default "done" test | 10 consecutive green runs |
| `digest` | Report cadence | daily |

---

## Trust modes

Every queue item carries its own trust mode, classified at intake like
`depends` and `cluster` — per item, never per campaign. There is no
campaign-level default: each file states its mode, and `full` is the default
when the line is absent.

- `full` — the item runs unattended. The session's agent profile carries a
  tool-layer denylist (`git push`, `gh pr`, and the blast-radius guards) and
  never an approval bypass, because a bypass retires the resolver that
  enforces the denylist. For mechanical items: a testable "done", no risky
  surface.
- `manual` — the session asks a human at the risky operations: migrations,
  deletions, config/auth/secrets changes, anything whose acceptance is
  ambiguous. The same denylist holds — manual adds a person at the terminal,
  it does not remove the wall. A manual item needs an interactive terminal
  for its whole run; its budget clock suspends while an approval is pending.

The classification rule of thumb: if you can name the operation that would
make you flinch to see a session do unattended, the item is `manual`; if the
flinch list is empty, it is `full`.

---

## intake — classify, decompose, draft

Inputs: the campaign sources (channels, issues, logs — read them). Approval
gate: the drafted queue files and mirror issues are shown in chat first.
Output: drafted queue plan files, one PR per batch landing them; drafted
Linear mirror issues.

Every candidate must pass the swarmability check — reject items that share a
file with another in-flight item, that need one deep reasoning thread, or
that have no testable "done" — and list the rejects with one-line reasons.
Never launch two items that touch the same file.

Classify each survivor's trust mode (see "Trust modes") while decomposing:
`manual` for anything whose risky operations a human should approve as they
happen, `full` for the mechanical rest. The drafts shown for approval state
each item's mode — the approval covers the classification too, and a mode
changed in review is changed in the file, not in prose.

Each survivor becomes a queue plan file at `.aether/swarm/queue/<slug>.md`:

```markdown
# <slug>
Read `docs/swarm/SWARM.md` first.

verify: <the command whose N consecutive green runs mean done>
plan: <plan-file>#<section-anchor> — the plan section this item implements; plan: none when it implements none
budget_minutes: <n>
price: <n>
cluster: <the ledger cluster the item came from>
depends: <slugs this item builds on — it is not ready until they are done>
trust: <full|manual — classified per item at intake; full when absent>
mirror: <Linear issue URL, filled once approved>

<plan body: goal, context, acceptance, out of scope, source links>
```

The `verify:` line is copied mechanically from the plan slice the item
implements — plan to queue without re-derivation, so the queue file is the
single record of the slice's proof. A slice with no nameable verify is either
a `manual` trust item or an intake reject; the strictness and the trust
classification meet at this field.

The `plan:` line anchors the item to the plan section it implements —
`<path>#<section-anchor>`, the heading anchors the plan's own links use, both
fields written by the same intake pass. Verify the anchor resolves in the
plan file before writing the queue file: a heading renamed between plan and
intake is a write-time reject, not a close-out surprise. `plan: none` is
allowed for an item no plan section covers — the close-out asks why it
exists.

The file must be self-sufficient — a coding agent with no chat context can
run it. The slug order is the launch order (alphabetical) among items whose
dependencies are done; name items so the order is the priority, and put the
graph the alphabet cannot carry — "this builds on that" — in `depends:`,
never in the plan body's prose. A wrong wave is cheaper to fix at intake
than to watch race itself in the launcher.

The queue directory is committed and the launcher's state and runs
directories are gitignored — and the ignore rules must name exactly those
two state directories, never the whole config tree: a blanket ignore
silently uncommits the queue, and the queue is what every session reads in
its worktree. Verify with `git check-ignore` and `git ls-files` before the
batch lands. Present the drafts in chat; only after approval land them
(one PR per batch) and create the mirror issues. The mirror issue is
minimal: title `[swarm] <item>`, failure signature, acceptance criterion,
source links, link to the queue file — no state lives in it.

## launch — handoff

Inputs: the queue. Approval gate: none — the queue was already approved at
intake; say what is about to start. Output: up to `max_parallel` items
running.

Produce the local instruction, phrased generically: "start the next N items
with your local swarm launcher". Never name the launcher's implementation or
commands in anything you write outside this session — the deployed artifacts
stay self-contained. Relaunching a quarantined item goes through the
launcher's own retry path, never through hand-editing its state: the launcher
archives the parking note, refuses when the branch holds unreviewed commits,
and cleans up before relaunching. A `manual` item runs attached to the
terminal its launcher was invoked from — it blocks that terminal until it
finishes, so launch manual items one terminal each, and remind the user that
the launcher's own output names the two commands that suspend and resume a
manual item's budget clock.

## status — the mirror loop

Inputs: open PRs on `swarm/` branches, the launcher's local status report
(pasted by the user — the human is the transport in v1), quarantined items'
parking notes. Approval gate: none — mirror updates are mechanical.
Output: Linear states that match reality.

Map: PR open → In review, merged → Done, launched → In progress, still
queued → Backlog. Quarantined items have no PR — paste their parking note as
a comment on the mirror issue, never as a scope change. Report merged items
whose worktrees still exist so the user can prune them. Spot-check three
items against their PRs; zero mismatches before you call the mirror done.

## digest — the supervisor report

Inputs: the status loop's output. Approval gate: the Notion page content is
shown in chat first. Output: one scannable block in chat plus a Notion
summary page.

Format: counts by state, per-item one-liners with links, [P1] blockers
first, quarantined items last with their parking comments. The test: a human
answers "what's stuck and why" in under 30 seconds of reading. Keep the
Notion page simple and human — the readers are humans, not machines.

## close-out

Inputs: the campaign's evidence. Approval gate: the retro is shown in chat
first. Output: updated knobs, the v2 backlog, a pruned flock.

Before the retro, run the local swarm launcher's trace report over the
campaign's plan file: it renders `section → item → PR → merged|open|parked|missing`
from the queue files' `plan:` anchors, the session records and the PR record
the launcher writes at handoff — and exits nonzero while holes remain:
sections no item implements, items that never landed (parked, or done with
no PR), PRs no plan section claims, anchors that no longer resolve. The
digest carries the trace output, and every hole is then either a named v2
backlog entry or an explicit waiver with its reason, written in the digest —
a hole that is neither keeps the campaign open, because the trace keeps
exiting nonzero on it and nobody has answered it. `plan: none` items are
flagged too: the close-out asks why each exists and answers with a backlog
entry or a waiver, never silence.

Per-item time spent, quarantine rate, how the review slots felt — then one
changed knob justified by a measured fact. Write the v2 backlog from
evidence with owners-or-never labels: first-pass automated PR review,
scheduled auto-intake, the flake-rate metric, a second campaign on a
different problem to test customizability. Tell the user to prune the merged
worktrees (the launcher's prune command reports them) and leave the queue
directory as the campaign record.
