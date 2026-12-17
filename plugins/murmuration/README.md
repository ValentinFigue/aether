# murmuration

A flock of starlings moving as one: many coding agents, one direction.

murmuration runs a supervised swarm of coding agents on any decomposable
problem. The queue is a set of committed, write-once plan files — one per
item — under `.aether/swarm/queue/`. `murmuration next` turns the top ready
one into a headless coding session in its own worktree; `murmuration status`
reports on every session. A human reviews the PRs; nobody supervises a
session.

## The writer split

No artifact has two kinds of writer:

| Artifact | Writer |
|---|---|
| Queue plan files (`.aether/swarm/queue/`) | the supervisor, once — the plugin and the sessions only read them |
| Code and commits | the headless session |
| Branch pushes and PRs | the wrapper, never the session |
| Session state (`.aether/swarm/state/`, `.aether/swarm/runs/`, gitignored) | the plugin only |
| Linear / Notion mirrors | the supervisor |

The session cannot push even if it tries: its agent profile (below) denies
`git push` and `gh pr` at the tool layer, and the launcher never runs it with
approval bypassed — a full bypass retires the per-call resolver that enforces
the denylist.

## The queue plan file

`.aether/swarm/queue/<slug>.md`, committed, written once by the supervisor:

```markdown
# <slug>
Read `docs/swarm/SWARM.md` first.

verify: <the command whose N consecutive green runs mean done>
plan: <plan-file>#<section>  # the plan section this item implements; plan: none when it implements none
budget_minutes: <n>          # optional, overrides config
price: <n>                   # optional, overrides config
cluster: <ledger cluster>    # optional, drives the PAUSE warning
depends: <slug>[, <slug>]    # optional — the item is ready only when these are done
trust: <full|manual>         # optional — per item, never per campaign; full when absent
mirror: <Linear URL>         # filled once the mirror issue exists

<plan body: goal, context, acceptance, out of scope, source links>
```

The `plan:` line anchors the item to the plan section it implements —
`<path>#<section-anchor>`, the heading anchors the plan's own links use,
written by intake only after the anchor resolves in the plan file (a heading
renamed between plan and intake is a write-time reject). `plan: none` is
allowed for an item no plan section covers; the close-out asks why it exists.

The `verify:` line is copied mechanically from the plan slice the item
implements — plan to queue without re-derivation, so the queue file is the
single record of the slice's proof. A slice with no nameable verify is either
a `manual` trust item or an intake reject; the strictness and the trust
classification meet at this field.

## Trust modes

Each item runs in one of two trust modes, read from its queue file's `trust:`
header and classified per item at intake — there is no campaign-level default,
and `full` is the mode when the line is absent.

- **`full`** — unattended. The session's agent profile runs with
  `permission = "always"` under the normal approval gate: nothing prompts, and
  the tool-layer denylist is what the gate's per-call resolver enforces. For
  mechanical items — a testable "done" and no risky surface.
- **`manual`** — the session asks a human at the risky operations:
  migrations, deletions, config/auth/secrets changes, anything whose
  acceptance is ambiguous. It launches attached to the terminal (a launch
  from a context with no TTY is refused, not left to park on timeout), its
  budget clock suspends while an approval is pending, and a waiting item
  frees its `max_parallel` slot while still holding its worktree.

The no-bypass rule holds in both modes, and it is the wall: the profile
denies `git push` and `gh pr` at the tool layer in both, and the launcher
never runs a session with approvals fully bypassed — a bypass retires the
per-call resolver that enforces the denylist, so neither mode may trade the
wall for convenience. Pushes and PRs stay wrapper-owned in both modes. One
sharp edge belongs to manual: answering "always allow" at one of its prompts
degrades that item to full trust silently — manual guards the unexpected,
not the approved, so answer "allow once" unless the item has earned more.

Ready order is alphabetical among items whose `depends:` are all done —
intake names items so the order it wants is the order the launcher sees, and
`depends:` carries the graph the alphabet cannot. A dep that is quarantined
blocks (that is a human, not a delay); a dep with no queue file is a typo in
a plan file, and the launcher dies on it. `murmuration status` lists blocked
items with the dependencies they wait on, and `--slug` does not waive the
graph.

## Session state

`.aether/swarm/state/<slug>`, gitignored, plugin-owned. Line 1:

```
state|branch|worktree|pid|started_epoch|budget_minutes
```

with state ∈ `running | waiting | quarantined | done`. `waiting` is a manual
item with an approval pending — see "The waiting clock". The lines below are
a free-form parking note, written when an item is quarantined: stop reason
from the session's export, the cost, the session's own where-this-stands
section, and the last lines of the session log. The item's wait interval
records ride in the same file — `wait|<from>|<to>` epochs, one per wait —
and are bookkeeping, not note text: the note render skips them, and an open
wait (`wait|<from>`, no `to`) means the clock is suspended right now.

Alongside the state file sits `<slug>.gen`, the generation token: minted at
every launch, re-minted by `retry` before it cleans up, removed when the item
is `done`. It is how a quarantined session that survived its teardown knows
it has been replaced — the handoff tells the session to re-read it before
every commit, and to stand down the moment it no longer matches what it
first read. Two writers on one item is the write-once contract broken in
silence; the token makes the loser retire on its own.

## The exit contract

`murmuration next` launches the session in the background and returns. The
wrapper subshell owns everything after the session exits:

- **exit 0 + verify green** → assert the branch is `<prefix><slug>`, push it,
  open a **draft** PR from the session's `PR_BODY.md` (a swarm item is never
  merge-ready before the human gate), record the PR's URL in
  `runs/<slug>/pr`, mark the item `done`.
- **exit 0 + verify red, or the session stopped early (time or price limit,
  exit 3)** → write the parking note, mark the item `quarantined`, terminate the
  session's whole process group (children that outlived their leader hold
  the worktree path — a retry would hand them the replacement's files), tear
  the worktree down. A quarantined item is a bounded result, not a failure.
- **three quarantined items in a row from one cluster** → `murmuration status`
  prints a PAUSE warning: the items are probably coupled in a way intake
  missed. Stop widening; re-run intake.

A quarantined item is not a dead end. `murmuration retry <slug>` archives the
parking note under `.aether/swarm/state/parking/`, deletes the branch and
relaunches the item — refusing first if the branch has commits (work a human
has not reviewed is not an item to rerun) or the worktree is still standing
(the parking note says why it was kept).

## The waiting clock

A manual item's approvals happen at the terminal, so only the user knows
when one is pending — the wrapper never guesses (V1 is explicit: no prompt
auto-detection). `murmuration wait <slug>` flips a running manual item to
`waiting` and stamps the transition; `murmuration resume <slug>` flips it
back. The state file records the intervals (`wait|<from>|<to>`; an open
wait closes at `resume` or at teardown, so a killed item never overstates
its elapsed), and elapsed is `now − started − Σ intervals` everywhere it is
computed: the status render, the OVERDUE line, and the budget watchdog —
which skips a waiting item entirely.

A waiting item frees its `max_parallel` slot — only `running` sessions
count, and the launch refusal names that rule — but holds its worktree and
session: resources do not pause, only the clock and the slot do.
`murmuration status` renders waiting items with their waited total and
held worktree, so the held work stays visible while it piles up; revisit a
cap on waiting items if that ever bites.

## trace — the plan-to-PR matrix

`murmuration trace [<plan-file>]` renders the matrix from what the campaign
already wrote — the queue files' `plan:` anchors, the state records, and the
PR record the exit contract leaves at handoff — and stores nothing. One line
per plan section, `section → item → PR → merged|open|parked|missing`, then
the holes:

- a plan section no item implements
- an item that never landed — parked, or done with no PR record
- an item whose PR no plan section claims (`plan: none`)
- an anchor that no longer resolves — the section moved or was renamed, its
  own hole class
- a plan file an anchor references that is missing from disk

With no argument, every plan file the queue's anchors reference is traced;
with one, that plan alone. Item-level holes are always the whole queue's —
one queue is one campaign. In-flight items (running, waiting, queued) and
open PRs are not holes: the matrix's business is landed versus missing, not
review progress. Merged means the item's branch is on the landing ref —
origin's default branch when the checkout knows one, else the local default —
so pull before tracing; a branch that no longer exists reads
`open (unverified)`, said as such rather than guessed.

Exit 0: the trace is complete. Exit 1: the hole list — the close-out answers
every hole with a named v2 backlog entry or an explicit waiver written in the
digest, or the campaign never closes. Read-only and local-only, like
`status`: no fetch, no network, nothing written.

## The session policies — `swarm-worker`, `swarm-gated`

`next` installs the profile matching the item's trust mode into
`~/.vibe/agents/` on first use — `swarm-worker.toml` for `full`,
`swarm-gated.toml` for `manual` — and **refuses to overwrite** a file that is
already there and differs: a user's edit wins, under either name. The two
profiles share one denylist — the wall — and differ in exactly one line:
worker runs `permission = "always"`, so nothing prompts headless; gated runs
`permission = "ask"`, so the session's risky Bash operations prompt the
terminal it was launched from. Neither ever runs with a full approval
bypass: a bypass retires the per-call resolver that enforces the denylist,
in either mode. `murmuration profile` prints both; the CLI embeds them as
its single source, because the install engine ships only declared assets.

## The launcher

```bash
vibe --workdir "<worktree>" --trust \
  --prompt-file ".aether/swarm/runs/<slug>/handoff.md" \
  --agent swarm-worker \
  --time-limit $((budget_minutes * 60)) \
  --max-price "$price" \
  --output-dir ".aether/swarm/runs/<slug>/" \
  --output streaming
```

`--agent` is the profile the item's trust picks: `swarm-worker` for `full`,
`swarm-gated` for `manual`. A `full` item launches headless in the
background, as above. A `manual` item launches attached: `next` blocks, the
session's prompts and output stream to the terminal that ran it, its
approvals are answered live — and the launch is refused outright when there
is no TTY (CI, an agent's tool call), because a prompt nobody can answer
would park the item on its budget for nothing. The budget watchdog still
covers an attached session; it signals the session's PID alone, since the
attached session shares the launcher's process group and a group signal
would take the launcher with it. The session log is the headless mode's
capture — an attached session streams to the terminal instead.

The wrapper pays the known one-time costs before the clock starts: the worktree
(a sibling of the repo, `<repo>-<slug>`), the copied plan file as `PLAN.md`,
the configured `warmup_command` (deps sync), and a commit-signing check — if a
signed commit fails in the worktree (agent keyring unreachable headless),
signing is disabled in that worktree's local git config only. The budget
measures the session, not the setup. Neither `PLAN.md` nor the session's
`PR_BODY.md` may land on the branch — two items that each commit their own
`PR_BODY.md` collide add/add at merge — so the launcher hands the session a
git exclude scoped to its own environment (`core.excludesFile` via
`GIT_CONFIG_*`, git 2.31+), and the handoff says it outright: the PR body
lives on GitHub. The budget is also the wrapper's
guarantee, not the session CLI's promise: a background watchdog terminates a
session that outlives its budget (TERM at the limit, KILL after a grace
period, to the session's whole process group) even when the CLI ignores
`--time-limit`, and the parking note says the watchdog stopped it. The session
runs as its own process group (`set -m`), which is also what lets the
quarantine kill orphaned children a parent-walk could not reach. A dev
server the session leaves running is not killed on the done path: the wrapper
only owns the session, and a match on the worktree path would also hit an
editor opened on it.

Launch from a durable terminal: `next` returns immediately, but the wrapper
subshell it leaves behind owns the exit contract — the push, the PR, the
parking note. An agent's tool call or an integrated terminal kills its whole
process tree at the end of the call, supervisor included, and the item ends
up genuinely STALE. The supervisors are orphans by design; give the launch a
terminal that outlives it.

## The session command contract

`session_command` (or `--session-command`) can point at any program that
implements this contract — the adapter is officially supported, and the
default `vibe` is feature-detected at launch while a custom command is
never probed: this contract is its guarantee.

**The invocation** — argv, in order, every launch:

```bash
<session_command> --workdir <worktree> --trust \
  --prompt-file runs/<slug>/handoff.md \
  --agent <swarm-worker|swarm-gated — the item's trust picks> \
  --time-limit <budget_minutes × 60> \
  --max-price <price> \
  --output-dir runs/<slug>/ \
  --output streaming
```

- **Exit codes**: `0` — the session finished; `3` — the session stopped at
  its own time or price limit; anything else — the item is quarantined with
  the status. Only after rc `0` is `export.json` read: an
  `{"outcome": "finished"}` that is absent or different quarantines the item.
- **Streams**: headless (`trust: full`) stdout and stderr are captured to
  `runs/<slug>/log.txt`; attached (`trust: manual`) they stream to the
  launching terminal — the parking note's log tail belongs to the headless
  shape. End with the diagnosis, not the noise, either way.
- **Handoff files**: the environment carries a git exclude for `PLAN.md` and
  `PR_BODY.md` (`core.excludesFile` via `GIT_CONFIG_*`, passed to your
  process — adapters must hand the environment through). They never land on
  the branch: two branches that each carry a `PR_BODY.md` collide at merge.
- **Budget**: `--time-limit` must be honored, and a TERM must reach the
  program's children — the wrapper's watchdog is only a backstop, and it
  signals the whole process group (TERM at the budget, KILL after a grace
  period). Children that escape the group (`setsid`, a daemon of their own)
  answer to the contract clause above, not to the group kill.
- **Generation**: the handoff names the item's `.aether/swarm/state/<slug>.gen`
  file — read it before every commit and every few minutes; if it no longer
  matches what you first read, a newer session has replaced you: stop, write
  nothing more, exit 0.
- **Verify**: after a clean exit the wrapper re-runs the queue file's
  `verify:` command in `bash -c` from the worktree; its output is discarded,
  its exit code decides `done` or quarantined.
- **Side of the wall**: the session never pushes and never opens PRs — its
  agent profile denies both, and the launcher does them only after the exit
  contract says `done`.

## Config

Eight keys live under `[murmuration]` (see the manifest for the full schema
with defaults): `enabled`, `queue` (`dir` in v1; `linear` is reserved for the
multi-user flip and reads as unsupported), `max_parallel`, `budget_minutes`,
`price`, `branch_prefix`, `warmup_command` and `session_command`. The
`--session-command` flag overrides the key for one launch. Everything
degrades to the documented defaults without the aether CLI. The swarm's
directories are not settings: the queue is `.aether/swarm/queue/`
(committed), state and runs are `.aether/swarm/state/` and
`.aether/swarm/runs/` (gitignored), all relative to the repo root.

The gitignore rules are part of the contract, and they are precise — only
those two state directories, never a blanket `.aether/*`. A blanket rule
silently uncommits the queue, and the queue is what every session reads in
its worktree (a real launch hit exactly this: `.aether/*` appeared in the
project's `.gitignore` between two commands, and the nine plan files went
untracked until `git check-ignore -v` caught it). `murmuration` writes
nothing into the project's `.gitignore` — the supervisor owns it, and intake
says what to write.

## The supervisor

The `swarm-shepherd` skill (this plugin's `skills/` tree) is the supervisor:
`intake` — classify, decompose, draft queue files and mirror issues;
`launch` — hand the next items to the local swarm launcher; `status` — mirror
local truth to Linear; `digest` — the daily report and Notion summary;
`close-out` — the campaign retro, gated on the trace: every hole the
plan-to-PR matrix leaves is a named v2 backlog entry or an explicit waiver in
the digest, or the campaign stays open. It is agent-neutral: the deployed text
never names this plugin, so it reads the same wherever the connectors exist.

## Out of scope (v1)

Linear as the queue backend, pushing status to the mirror (`flock-status
--push`), scheduled auto-intake, multi-repo campaigns. The config schema
reserves the `queue: linear` value from day one so the flip is a config
change, not a migration.
