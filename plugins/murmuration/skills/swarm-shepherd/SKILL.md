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

## intake — classify, decompose, draft

Inputs: the campaign sources (channels, issues, logs — read them). Approval
gate: the drafted queue files and mirror issues are shown in chat first.
Output: drafted queue plan files, one PR per batch landing them; drafted
Linear mirror issues.

Every candidate must pass the swarmability check — reject items that share a
file with another in-flight item, that need one deep reasoning thread, or
that have no testable "done" — and list the rejects with one-line reasons.
Never launch two items that touch the same file.

Each survivor becomes a queue plan file at `.aether/swarm/queue/<slug>.md`:

```markdown
# <slug>
Read `docs/swarm/SWARM.md` first.

verify: <the command whose N consecutive green runs mean done>
budget_minutes: <n>
price: <n>
cluster: <the ledger cluster the item came from>
depends: <slugs this item builds on — it is not ready until they are done>
mirror: <Linear issue URL, filled once approved>

<plan body: goal, context, acceptance, out of scope, source links>
```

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
and cleans up before relaunching.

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

Per-item time spent, quarantine rate, how the review slots felt — then one
changed knob justified by a measured fact. Write the v2 backlog from
evidence with owners-or-never labels: first-pass automated PR review,
scheduled auto-intake, the flake-rate metric, a second campaign on a
different problem to test customizability. Tell the user to prune the merged
worktrees (the launcher's prune command reports them) and leave the queue
directory as the campaign record.
