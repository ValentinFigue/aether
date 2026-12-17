Launch the next swarm session — turn the top ready queue plan file into a headless coding session in its own worktree (murmuration).

Parse $ARGUMENTS for flags. Supported flags:

| Flag | Effect |
|------|--------|
| `--dry-run` | Report which item would launch, its branch, worktree and budget — touch nothing |
| `--slug=<slug>` | Launch that queue item instead of the top ready one |
| `--session-command=<cmd>` | Launch with this headless binary instead of `vibe` |
| `--help` | Print this flag table and stop |

The queue is the committed plan files under `.aether/swarm/queue/`, written
once by the supervisor. One launch is one plan file, one worktree, one branch:
the session writes code and commits; the wrapper — never the session — pushes
the branch and opens a **draft** PR when the session finishes cleanly and its
`verify:` command passes.

Never launch two items that touch the same file; the swarmability check at
intake guarantees it, and this command trusts that.

---

## Configuration

Run this single Bash command:

```bash
aether config show murmuration --raw 2>/dev/null || true
```

Each line is `key: value`, already resolved; if it prints nothing, the
documented defaults apply — continue rather than failing. Honour
`enabled: false` by printing "murmuration is disabled for this project. Run
`aether enable murmuration` to re-enable." and stopping. Flags override
config; a queue file's `budget_minutes:` and `price:` headers override both.
Defaults: `max_parallel` 2, `budget_minutes` 90, `price` 5.

---

## Step 1 — See what would launch

```bash
murmuration next --dry-run
```

Read the report to the user: slug, branch, worktree, budget, price, verify. If
the command refuses (no ready item, or `max_parallel` sessions already
running), report the refusal verbatim and stop — a refusal is the flock saying
it is full, not an error to work around. If the `murmuration` CLI is not on
PATH, say so and stop.

## Step 2 — Launch

```bash
murmuration next
```

This returns once the session is running in the background — for a `full`
item. Trust is per item (`trust: full|manual` in the queue file, `full` when
absent): the launcher installs the matching agent profile on first use
(`swarm-worker` for full, `swarm-gated` for manual) and refuses to launch —
leaving the item ready — if a different profile already exists at
`~/.vibe/agents/`: a user's edit wins, and the user decides which to keep.

A `manual` item runs attached: `murmuration next` blocks, the session asks
for approvals at its risky operations on that terminal, and the launch is
refused when no TTY is present. Launch a manual item in a terminal the user
can stay at, and relay the two clock commands the launcher prints — they
suspend and resume the item's budget clock while an approval is pending.

## Step 3 — After the session ends

The wrapper owns everything after the exit. A clean exit with a green verify
re-run pushes the branch and opens the draft PR. Anything else — a red verify,
the time or price limit, a failed push — parks the item: the parking note
(stop reason, cost, the session's own where-this-stands) goes into its state
file and the worktree is torn down. When the user asks what happened to an
item, `murmuration status` is the answer; for a quarantined one, read the
parking note before proposing anything. `murmuration retry <slug>` is the
honest way to relaunch a quarantined item: it archives the parking note under
`.aether/swarm/state/parking/`, deletes the branch and relaunches — and
refuses when the branch has commits (unreviewed work, not an item to rerun).
