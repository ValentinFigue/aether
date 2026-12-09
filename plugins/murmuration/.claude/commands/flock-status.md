Report on the flock — every queue item, every session, and the two warnings that need a human (murmuration).

Parse $ARGUMENTS for flags. Supported flags:

| Flag | Effect |
|------|--------|
| `--off` | Print "murmuration is disabled for this run." and stop |
| `--help` | Print this flag table and stop |

`/flock-next` launches a session. This reports on all of them: what is
running against its budget, what was parked with a parking note, what
finished, and what is still waiting in the queue. It reads only local state —
queue files, session state, git — and never writes anything.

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

---

## Step 1 — Render the flock

```bash
murmuration status
```

If the `murmuration` CLI is not on PATH, say so in one line and stop — this
command is a report, not a place to improvise the state files by hand.

---

## Step 2 — Read the report to the user

The output has one line per item and one summary line. Call out, in this
order, the things a human must act on:

1. **PAUSE** (printed to stderr, the command exits non-zero) — the last three
   quarantined items share a cluster: they are probably coupled in a way
   intake missed. Recommend stopping new launches and re-running intake on
   that cluster; do not launch anything from it.
2. **OVERDUE** — a running session has passed its budget. The wrapper should
   have quarantined it at the limit; if it is still OVERDUE, find out why
   (`ps -p <pid>`) before killing anything, and say what you found.
3. **STALE** — the state says `running` but the session process is gone: the
   wrapper itself died (crash, reboot). Recommend either finishing the item's
   bookkeeping by hand (was its branch pushed? does its PR exist?) or
   clearing the state file to make the item ready again — the user decides;
   never relaunch over a stale state without saying so.
4. **Quarantined items** — read their parking note lines aloud: they say what
   was tried and the best hypothesis. These are the supervisor's next
   decisions: re-scope, re-queue, or drop.
5. **done items with a worktree present** — suggest `murmuration prune` once
   their PRs are reviewed and merged.

Then the summary line: running / quarantined / done / ready counts against
`max_parallel`. If `ready` is high and `running` is below `max_parallel`, say
that `/flock-next` has room to launch.
