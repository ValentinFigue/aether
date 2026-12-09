Launch the next swarm session — turn the top ready queue plan file into a headless coding session in its own worktree (murmuration).

Parse $ARGUMENTS for flags. Supported flags:

| Flag | Effect |
|------|--------|
| `--dry-run` | Report which item would launch, its branch, worktree and budget — touch nothing |
| `--slug=<slug>` | Launch that queue item instead of the top ready one |
| `--session-command=<cmd>` | Launch with this headless binary instead of the configured one (`vibe` by default) |
| `--help` | Print this flag table and stop |

The queue is the set of committed plan files under `.aether/swarm/queue/` —
written once by the supervisor, never edited here. Each launch is one plan
file, one worktree, one branch: the session writes code and commits; the
wrapper — not the session — pushes the branch and opens the PR when the
session finishes cleanly and its `verify:` command passes.

Never launch two items that touch the same file: the swarmability check at
intake guarantees it, and this command trusts that guarantee. If the user
names an item, check its cluster against what is already running before
launching.

---

## Configuration

Run this single Bash command:

```bash
aether config show murmuration --raw 2>/dev/null || true
```

Each line is `key: value`, already resolved. If it prints nothing (aether
missing or not installed), use the documented defaults and continue rather
than failing. Honour `enabled: false` by printing "murmuration is disabled for
this project. Run `aether enable murmuration` to re-enable." and stopping.

Resolve, highest first: config value, then documented default.

- `max_parallel` — running sessions allowed before the launcher refuses
  (default 2)
- `budget_minutes` — wall-clock per item; the queue file's `budget_minutes:`
  header overrides it (default 90)
- `price` — max spend per item in dollars; the queue file's `price:` header
  overrides it (default 5)

---

## Step 1 — See what would launch

```bash
murmuration next --dry-run
```

Read the report to the user: slug, branch, worktree path, budget, price. If
the command refuses (no ready item, or `max_parallel` running sessions
reached), report the refusal verbatim and stop — a refusal is the flock
telling the supervisor it is full, not an error to work around.

If the `murmuration` CLI is not on PATH, say so in one line and stop.

---

## Step 2 — Launch

```bash
murmuration next
```

This returns once the session is running in the background; it does not wait
for the item to finish. Report to the user: the slug, the branch, the
worktree, and that `/flock-status` shows progress. The launcher prints a
warning and skips the launch (leaving the item ready) if the `swarm-worker`
agent profile it wants to install already exists at
`~/.vibe/agents/swarm-worker.toml` in a different form — a user's edit wins
over the plugin's, and the user decides which one to keep.

---

## Step 3 — After the session ends (the exit contract)

The wrapper, not the session, owns everything after the headless run exits:

- **clean exit + verify green** → it asserts the branch prefix, pushes the
  branch, opens the PR from the session's `PR_BODY.md`, marks the item done.
- **verify red, or the session stopped early (time or price limit)** → it
  parks the item: a parking note (stop reason, cost, the session's own "where
  this stands" section) goes into the state file and the item is quarantined.

Nothing here needs you — but when the user asks what happened to an item,
`murmuration status` is the answer, and for a quarantined one, read its
parking note before proposing anything.
