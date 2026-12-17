Report on the flock — every queue item, every session, and the warnings that need a human (murmuration).

Parse $ARGUMENTS for flags. Supported flags:

| Flag | Effect |
|------|--------|
| `--off` | Print "murmuration is disabled for this run." and stop |
| `--help` | Print this flag table and stop |

`/flock-next` launches a session; this reports on all of them from local state
only — queue files, session state, git — and writes nothing.

---

## Configuration

Run this single Bash command:

```bash
aether config show murmuration --raw 2>/dev/null || true
```

Each line is `key: value`, already resolved; if it prints nothing, the
documented defaults apply — continue rather than failing. Honour
`enabled: false` by printing "murmuration is disabled for this project. Run
`aether enable murmuration` to re-enable." and stopping.

---

## Step 1 — Render the flock

```bash
murmuration status
```

If the `murmuration` CLI is not on PATH, say so in one line and stop — this is
a report, not a place to rewrite state files by hand.

## Step 2 — Read the report to the user

The output is one line per item and one summary line. Call out, in this order,
what needs a human:

1. **PAUSE** (on stderr; the command exits 1) — the last three quarantined
   items share a cluster and are probably coupled in a way intake missed.
   Recommend re-running intake on that cluster and launching nothing from it.
2. **OVERDUE** — a session is past its budget; say what `ps -p <pid>` shows
   before touching it.
3. **STALE** — the state says `running` (or `waiting`) but the session is gone
   (the wrapper died). Ask whether to finish the item's bookkeeping by hand
   or clear its state file to make it ready again; never relaunch over a
   stale state unasked.
4. **waiting** — a manual item with an approval pending: its budget clock is
   suspended and it does not count toward `max_parallel`, but its worktree
   and session are held (the render names both). Ask whether the user wants
   to answer the pending approval, and `murmuration resume <slug>` when they
   have — a long-waiting item is a held worktree, not a parked file.
5. **Quarantined items** — read their parking notes: what was tried, the best
   hypothesis. These are the supervisor's next decisions.
6. **Done items with a worktree present** — suggest `murmuration prune` once
   their PRs are merged.

Then the summary: if `ready` is high and `running` plus `waiting` is below
`max_parallel`, `/flock-next` has room to launch.
