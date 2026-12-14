#!/usr/bin/env bash
# tests/test_murmuration.sh — the flock: profile, status render, launcher,
# exit contract, prune.
#
# Everything runs against throwaway fixtures: a git repo with queue plan
# files, a bare origin to push to, a fake headless session (the real one
# costs money and minutes), and a throwaway HOME so the agent-profile install
# is exercised from zero every time. The CLI runs with a minimal PATH — no
# aether on it — which is its documented degradation path, so these tests
# pin the fallback defaults as well as the behaviour.
set -u

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
. "$REPO/tests/lib.sh"

MURM="$REPO/plugins/murmuration/bin/murmuration"
# git, awk, sed, sort, pkill, date — and deliberately no aether and no gh.
MINPATH="/usr/bin:/bin"

FIXTURE="" FAKE=""

make_fixture() { # a repo with an initial commit and a bare origin → FIXTURE
  local d
  d="$(mktemp -d)" || exit 1
  git -C "$d" init -q
  git -C "$d" config user.name "Swarm Test"
  git -C "$d" config user.email "swarm@test.local"
  # The machine's real gitconfig signs commits with a keyring a test cannot
  # reach — the fixture opts out locally, exactly the trap the launcher's
  # signing probe handles.
  git -C "$d" config commit.gpgsign false
  echo base > "$d/base.txt"
  git -C "$d" add base.txt
  git -C "$d" commit -qm "chore: base"
  git -C "$d" init -q --bare "$d-origin.git"
  git -C "$d" remote add origin "$d-origin.git"
  FIXTURE="$d"
}

make_fake_session() { # a stand-in for the headless binary → FAKE
  local d
  d="$(mktemp -d)" || exit 1
  cat > "$d/fake-session" <<'EOS'
#!/bin/bash
wd="" od=""
while [ $# -gt 0 ]; do
  case "$1" in
    --workdir) wd="$2"; shift 2 ;;
    --output-dir) od="${2%/}"; shift 2 ;;
    *) shift ;;
  esac
done
cd "$wd" || exit 9
echo "fake-session stdout line"
if [ -n "${FAKE_CHILD:-}" ]; then ( sleep 60 ) & printf '%s\n' "$!" > "$od/child-pid"; fi
[ -n "${FAKE_SLEEP:-}" ] && {
  sleep "$FAKE_SLEEP" &
  _sl=$!
  trap 'kill "$_sl" 2>/dev/null; exit 143' TERM
  wait "$_sl"
}
if [ -n "$FAKE_COMMIT" ]; then
  echo fix > fix.txt
  git add fix.txt
  git commit -qm "fix: the item"
fi
printf 'The fix.\n' > PR_BODY.md
if [ -n "${FAKE_ADDALL:-}" ]; then
  git add .
  git commit -qm "add all"
  git ls-files > "$od/ls-files"
fi
printf '{"outcome": "%s", "cost_usd": 0.42}\n' "${FAKE_OUTCOME:-finished}" > "$od/export.json"
exit "${FAKE_RC:-0}"
EOS
  chmod +x "$d/fake-session"
  FAKE="$d/fake-session"
}

# murm <workdir> <args...> — run the CLI under test with a throwaway HOME;
# sets OUT, returns its exit code.
murm() {
  local wd="$1"; shift
  OUT="$(cd "$wd" && env HOME="$(mktemp -d)" PATH="$MINPATH" "$MURM" "$@" 2>&1)"
  return $?
}

queue_file() { # <repo> <slug> <verify> [cluster] [depends]
  mkdir -p "$1/.aether/swarm/queue"
  printf '# %s\nRead docs/swarm/SWARM.md first.\n\nverify: %s\n' "$2" "$3" > "$1/.aether/swarm/queue/$2.md"
  [ -n "${4:-}" ] && printf 'cluster: %s\n' "$4" >> "$1/.aether/swarm/queue/$2.md"
  [ -n "${5:-}" ] && printf 'depends: %s\n' "$5" >> "$1/.aether/swarm/queue/$2.md"
}

state_file() { # <repo> <slug> <line1> [note lines...]
  local rp="$1" slug="$2" line="$3"
  mkdir -p "$rp/.aether/swarm/state"
  printf '%s\n' "$line" > "$rp/.aether/swarm/state/$slug"
  shift 3
  [ $# -gt 0 ] && printf '%s\n' "$@" >> "$rp/.aether/swarm/state/$slug"
}

wait_state() { # <repo> <slug> <prefix> — poll until the state line starts with it
  local i
  for i in $(seq 1 100); do
    case "$(head -1 "$1/.aether/swarm/state/$2" 2>/dev/null)" in
      "$3"*) return 0 ;;
    esac
    sleep 0.1
  done
  return 1
}

# ─────────────────────────────────────────────────────────────────────────────

suite "murmuration — the session policy"

murm "$REPO" profile
assert_exit 0 $? "profile prints cleanly"
assert_contains "$OUT" '"git push",' "the profile denies git push"
assert_contains "$OUT" '"gh pr",' "the profile denies gh pr"
assert_contains "$OUT" 'permission = "always"' "nothing prompts headless"
if printf '%s' "$OUT" | grep -q '"git commit"'; then
  fail "the profile still denies git commit" 'expected no "git commit" denylist entry'
else
  pass "the profile allows git commit (absent from the denylist)"
fi

suite "murmuration — install and uninstall via the engine"

HP="$(mktemp -d)"
env HOME="$HP" bash "$REPO/bin/aether" install murmuration global >/dev/null 2>&1
assert_contains "$(env HOME="$HP" bash "$REPO/bin/aether" status 2>&1)" "murmuration" "install lists murmuration in aether status"
[ -f "$HP/.claude/commands/flock-next.md" ] \
  && pass "slash commands installed" || fail "slash commands installed"
[ -x "$HP/.local/bin/murmuration" ] \
  && pass "CLI installed to the CLI dir" || fail "CLI installed to the CLI dir"
assert_contains "$(env HOME="$HP" bash "$REPO/bin/aether" config show murmuration 2>&1)" "enabled" "the config schema resolves for murmuration"
env HOME="$HP" bash "$REPO/bin/aether" uninstall murmuration global >/dev/null 2>&1
[ ! -f "$HP/.claude/commands/flock-next.md" ] \
  && pass "uninstall removes the commands" || fail "uninstall removes the commands"

suite "murmuration — status renders the flock"

make_fixture
murm "$FIXTURE" status
assert_exit 0 $? "status exits 0 on an empty queue"
assert_contains "$OUT" "no queue directory yet" "an empty queue says so"

queue_file "$FIXTURE" alpha-item "pnpm test alpha" "cluster-a"
state_file "$FIXTURE" beta-item "running|swarm/beta-item|/nonexistent-worktree|999999|1|90"
state_file "$FIXTURE" gamma-item "quarantined|swarm/gamma-item|/nonexistent-worktree-2|1|2|90" "session exited 3 (time limit)" "best hypothesis: lease race"
state_file "$FIXTURE" delta-item "done|swarm/delta-item|/nonexistent-worktree-3|1|3|90"
murm "$FIXTURE" status
assert_contains "$OUT" "STALE" "a running state with a dead pid is called STALE"
assert_contains "$OUT" "session exited 3 (time limit)" "parking notes are shown"
assert_contains "$OUT" "ready       alpha-item" "a queue file with no state is ready"
assert_contains "$OUT" "1 running, 1 quarantined, 1 done, 0 blocked, 1 ready" "the summary counts every state"

# A fresh fixture: the PAUSE read is recency-ordered, and an unclustered
# quarantine between the clustered ones should break the chain — so the
# clustered three must be alone.
make_fixture
queue_file "$FIXTURE" q1 "true" "cluster-a"
queue_file "$FIXTURE" q2 "true" "cluster-a"
queue_file "$FIXTURE" q3 "true" "cluster-a"
state_file "$FIXTURE" q1 "quarantined|swarm/q1|/nowhere|1|1|90"
state_file "$FIXTURE" q2 "quarantined|swarm/q2|/nowhere|1|2|90"
state_file "$FIXTURE" q3 "quarantined|swarm/q3|/nowhere|1|3|90"
murm "$FIXTURE" status >/dev/null 2>&1
assert_exit 1 $? "status exits 1 when the flock must PAUSE"
assert_contains "$OUT" "PAUSE" "three quarantined from one cluster say PAUSE"
assert_contains "$OUT" 'cluster "cluster-a"' "the PAUSE names the cluster"
queue_file "$FIXTURE" q4 "true" "cluster-b"
state_file "$FIXTURE" q4 "quarantined|swarm/q4|/nowhere|1|4|90"
murm "$FIXTURE" status >/dev/null 2>&1
assert_exit 0 $? "a newer quarantine from another cluster lifts the PAUSE"

suite "murmuration — next: refusal before launch"

make_fixture
make_fake_session
queue_file "$FIXTURE" ready-one "true"
queue_file "$FIXTURE" ready-two "true"
murm "$FIXTURE" next --dry-run
assert_contains "$OUT" "would launch ready-one" "dry-run picks the first ready item"
assert_contains "$OUT" "swarm/ready-one" "the branch carries the configured prefix"
assert_contains "$OUT" "verify:    true" "dry-run shows the verify command"

queue_file "$FIXTURE" busy-one "true"
state_file "$FIXTURE" busy-one "running|swarm/busy-one|/nowhere|999999|1|90"
state_file "$FIXTURE" busy-two "running|swarm/busy-two|/nowhere|999999|2|90"
murm "$FIXTURE" next
assert_exit 0 $? "a full flock refuses without erroring"
assert_contains "$OUT" "refusing: 2 running session(s) is the maximum" "the refusal names the limit"

murm "$FIXTURE" next --slug=busy-one
assert_contains "$OUT" "already has a session" "a slug with a state refuses a relaunch"

# `depends:` is a launch gate: ready order is alphabetical among items whose
# deps are all done, blocked items are visible in status, and --slug or retry
# naming an item does not waive its graph.
make_fixture
queue_file "$FIXTURE" a-freeze "true" "cluster-f" "b-boids"
queue_file "$FIXTURE" b-boids "true" "cluster-f"
murm "$FIXTURE" next --dry-run
assert_contains "$OUT" "would launch b-boids" "an item whose dep is not done is not picked"
murm "$FIXTURE" status
assert_contains "$OUT" "blocked     a-freeze" "status lists the blocked item"
assert_contains "$OUT" "waiting on b-boids" "status names the dependency"
assert_contains "$OUT" "1 blocked, 1 ready" "the summary counts blocked items"
murm "$FIXTURE" next --slug=a-freeze
assert_exit 0 $? "a dep gate refusal is not an error"
assert_contains "$OUT" "refusing: a-freeze waits on b-boids" "--slug does not waive the graph"
[ ! -f "$FIXTURE/.aether/swarm/state/a-freeze" ] \
  && pass "a dep-gated refusal leaves no state" \
  || fail "a dep-gated refusal leaves no state"

state_file "$FIXTURE" b-boids "done|swarm/b-boids|/nonexistent-wt|1|1|90"
murm "$FIXTURE" next --dry-run
assert_contains "$OUT" "would launch a-freeze" "a done dep unblocks the item"
assert_contains "$OUT" "deps:      b-boids" "dry-run shows the dependency"

state_file "$FIXTURE" c-quar "quarantined|swarm/c-quar|/nonexistent-wt-9|1|2|90"
queue_file "$FIXTURE" c-quar "true" "cluster-f"
queue_file "$FIXTURE" a-freeze "true" "cluster-f" "b-boids, c-quar"
murm "$FIXTURE" next --dry-run
assert_contains "$OUT" "every queued item waits on a dependency" "a quarantined dep still blocks"
murm "$FIXTURE" status
assert_contains "$OUT" "waiting on c-quar" "status names the quarantined dependency"

# A dep naming a nonexistent queue file is a typo in a plan file — an error,
# not a wait.
make_fixture
queue_file "$FIXTURE" typo-item "true" "cluster-t" "ghost-dep"
murm "$FIXTURE" next
assert_exit 1 $? "a ghost dep is an error"
assert_contains "$OUT" "depends on ghost-dep, which has no queue file" "the error names the typo"

# When everything is blocked, `next` says the graph is the reason, not an
# empty queue.
make_fixture
queue_file "$FIXTURE" never-done "true" "cluster-o"
state_file "$FIXTURE" never-done "running|swarm/never-done|/nowhere|999999|1|90"
queue_file "$FIXTURE" only-blocked "true" "cluster-o" "never-done"
murm "$FIXTURE" next
assert_contains "$OUT" "every queued item waits on a dependency" "a fully blocked queue says so"

# Quarantine kills the session's whole process group: a child that
# outlives its exited leader holds the worktree path, and the retry that
# replaces the item would hand it the new session's files to write into.
make_fixture
make_fake_session
queue_file "$FIXTURE" kill-tree "true" "cluster-x"
HP="$(mktemp -d)"
(cd "$FIXTURE" && env HOME="$HP" PATH="$MINPATH" FAKE_CHILD=1 FAKE_RC=2 "$MURM" next --session-command="$FAKE") >/dev/null 2>&1
wait_state "$FIXTURE" kill-tree quarantined
CHILD="$(cat "$FIXTURE/.aether/swarm/runs/kill-tree/child-pid")"
ok=""
for i in $(seq 1 50); do
  if ! ps -p "$CHILD" >/dev/null 2>&1; then ok=1; break; fi
  sleep 0.1
done
[ -n "$ok" ] && pass "quarantine kills the session's surviving children" \
  || fail "quarantine kills the session's surviving children" "pid $CHILD still alive"

# The done path does not kill: a dev server the session leaves running is
# a documented, accepted leak — the group kill belongs to quarantine alone.
make_fixture
make_fake_session
queue_file "$FIXTURE" spare-me "true" "cluster-x"
HP="$(mktemp -d)"
(cd "$FIXTURE" && env HOME="$HP" PATH="$MINPATH" FAKE_CHILD=1 FAKE_COMMIT=1 "$MURM" next --session-command="$FAKE") >/dev/null 2>&1
wait_state "$FIXTURE" spare-me done
CHILD="$(cat "$FIXTURE/.aether/swarm/runs/spare-me/child-pid")"
ps -p "$CHILD" >/dev/null 2>&1 \
  && pass "a done session's surviving children are spared" \
  || fail "a done session's surviving children are spared"
kill "$CHILD" 2>/dev/null

# The handoff files never land on the branch: two items that each commit
# their own PR_BODY.md collide add/add at merge — the observed collision —
# so the session's `git add .` skips them via a git exclude scoped to the
# session's environment.
make_fixture
make_fake_session
queue_file "$FIXTURE" add-all "true" "cluster-a"
HP="$(mktemp -d)"
(cd "$FIXTURE" && env HOME="$HP" PATH="$MINPATH" FAKE_COMMIT=1 FAKE_ADDALL=1 "$MURM" next --session-command="$FAKE") >/dev/null 2>&1
wait_state "$FIXTURE" add-all done
LS="$(cat "$FIXTURE/.aether/swarm/runs/add-all/ls-files")"
assert_contains "$LS" "fix.txt" "the session's real work reaches the branch"
case "$LS" in
  *PR_BODY.md*|*PLAN.md*) fail "git add . skips the handoff files" "$(printf '%s' "$LS" | tr '\n' ' ')" ;;
  *) pass "git add . skips the handoff files" ;;
esac
git -C "$FIXTURE-origin.git" show swarm/add-all:fix.txt >/dev/null 2>&1 \
  && pass "the pushed branch carries the work, not the handoff" \
  || fail "the pushed branch carries the work, not the handoff"
git -C "$FIXTURE-origin.git" ls-tree --name-only swarm/add-all 2>/dev/null | grep -q "PR_BODY.md" \
  && fail "the pushed branch is free of PR_BODY.md" "PR_BODY.md landed on origin" \
  || pass "the pushed branch is free of PR_BODY.md"

# A live session must not read STALE: the state records the wrapper subshell's
# own PID ($BASHPID), not the parent's $$ — which exits right after `launched`
# and made every running item look dead to `status`.
make_fixture
make_fake_session
queue_file "$FIXTURE" live-one "true" "cluster-l"
HP="$(mktemp -d)"
(cd "$FIXTURE" && env HOME="$HP" PATH="$MINPATH" FAKE_SLEEP=3 "$MURM" next --session-command="$FAKE") >/dev/null 2>&1
wait_state "$FIXTURE" live-one running
assert_contains "$(cat "$FIXTURE/.aether/swarm/runs/live-one/handoff.md")" \
  "$FIXTURE/.aether/swarm/state/live-one.gen" "the handoff points at the generation token"
assert_contains "$(cat "$FIXTURE/.aether/swarm/runs/live-one/handoff.md")" \
  "a newer session has replaced you" "the handoff teaches the stand-down"
[ -f "$FIXTURE/.aether/swarm/state/live-one.gen" ] \
  && pass "a launched item has a generation token" \
  || fail "a launched item has a generation token"
murm "$FIXTURE" status
assert_exit 0 $? "status renders cleanly with a live session"
assert_contains "$OUT" "live-one" "a live session appears in the flock"
if printf '%s' "$OUT" | grep -q STALE; then
  fail "a live session reads STALE" "STALE is for a dead session — the state PID must be the subshell's"
else
  pass "a live session reads as running, not STALE"
fi
wait_state "$FIXTURE" live-one done
[ ! -f "$FIXTURE/.aether/swarm/state/live-one.gen" ] \
  && pass "a done item's generation token is removed" \
  || fail "a done item's generation token is removed"

# A default `vibe` lacking the launcher's flags is refused up front — not
# launched and quarantined with an argparse error nobody connects to the
# launcher. The probe names the missing flags and the way out.
make_fixture
queue_file "$FIXTURE" probe-me "true" "cluster-pr"
VIBEDIR="$(mktemp -d)"
printf '#!/bin/bash\nprintf "usage: vibe [-p prompt] [-c]\\n"\n' > "$VIBEDIR/vibe"
chmod +x "$VIBEDIR/vibe"
HP="$(mktemp -d)"
OUT="$(cd "$FIXTURE" && env HOME="$HP" PATH="$VIBEDIR:$MINPATH" "$MURM" next 2>&1)"
assert_exit 1 $? "a flagless session CLI refuses to launch"
assert_contains "$OUT" "lacks --prompt-file" "the refusal names the first missing flag"
assert_contains "$OUT" -- "--time-limit" "the refusal names every missing flag"
assert_contains "$OUT" "--session-command=<adapter>" "the refusal names the way out"
[ ! -f "$FIXTURE/.aether/swarm/state/probe-me" ] \
  && pass "a refused probe leaves the item ready (no state written)" \
  || fail "a refused probe leaves the item ready (no state written)"
[ ! -d "$(dirname "$FIXTURE")/$(basename "$FIXTURE")-probe-me" ] \
  && pass "a refused probe creates no worktree" \
  || fail "a refused probe creates no worktree"

# The same probe on a dry-run warns but exits 0 — dry-run plans, it does not
# launch — and a CLI with the flags passes silently.
OUT="$(cd "$FIXTURE" && env HOME="$HP" PATH="$VIBEDIR:$MINPATH" "$MURM" next --dry-run 2>&1)"
assert_exit 0 $? "dry-run still plans with a flagless session CLI"
assert_contains "$OUT" "warning: session CLI vibe lacks" "dry-run warns about the flagless CLI"
VIBEDIR2="$(mktemp -d)"
printf '#!/bin/bash\nprintf "  --prompt-file <PATH>\\n  --time-limit <SECONDS>\\n  --output-dir <DIR>\\n  --system-prompt-file <PATH>\\n"\n' > "$VIBEDIR2/vibe"
chmod +x "$VIBEDIR2/vibe"
OUT="$(cd "$FIXTURE" && env HOME="$HP" PATH="$VIBEDIR2:$MINPATH" "$MURM" next --dry-run 2>&1)"
assert_exit 0 $? "dry-run exits 0 with a capable session CLI"
if printf '%s' "$OUT" | grep -q "warning: session CLI"; then
  fail "a capable session CLI draws no warning" "$(printf '%s' "$OUT" | tail -1)"
else
  pass "a capable session CLI draws no warning"
fi
# --system-prompt-file must not satisfy the --prompt-file probe.
printf '#!/bin/bash\nprintf "  --system-prompt-file <PATH>\\n  --time-limit <SECONDS>\\n  --output-dir <DIR>\\n"\n' > "$VIBEDIR2/vibe"
OUT="$(cd "$FIXTURE" && env HOME="$HP" PATH="$VIBEDIR2:$MINPATH" "$MURM" next --dry-run 2>&1)"
assert_contains "$OUT" "lacks --prompt-file" "the probe does not match --system-prompt-file as --prompt-file"
# A custom session command is never probed: the documented contract is its
# own guarantee, and a --help probe there would give false negatives.
murm "$FIXTURE" next --dry-run --session-command=/nonexistent-command
assert_contains "$OUT" "would launch probe-me" "a custom session command is not probed"

# `session_command` is a config key, not a flag to retype at every launch:
# an aether on the PATH supplies it, and the flag overrides it once.
make_fixture
make_fake_session
queue_file "$FIXTURE" cfg-session "true" "cluster-c"
CFGDIR="$(mktemp -d)"
cat > "$CFGDIR/aether" <<'EOS'
#!/bin/bash
printf 'session_command: %s\n' "${FAKE_CFG_SESSION:-}"
EOS
chmod +x "$CFGDIR/aether"
HP="$(mktemp -d)"
OUT="$(cd "$FIXTURE" && env HOME="$HP" PATH="$CFGDIR:$MINPATH" FAKE_CFG_SESSION="$FAKE" "$MURM" next --dry-run 2>&1)"
assert_contains "$OUT" "session:   $FAKE" "the session_command key drives the launch"
OUT="$(cd "$FIXTURE" && env HOME="$HP" PATH="$CFGDIR:$MINPATH" FAKE_CFG_SESSION="$FAKE" "$MURM" next --dry-run --session-command=other-cmd 2>&1)"
assert_contains "$OUT" "session:   other-cmd" "the --session-command flag overrides the key"

# A checkout wreck and a live worktree both say "already exists" — the
# remedies differ radically (prune vs rm -rf), so the refusal names which.
make_fixture
make_fake_session
queue_file "$FIXTURE" wreck-me "true" "cluster-k"
mkdir -p "$(dirname "$FIXTURE")/$(basename "$FIXTURE")-wreck-me"
murm "$FIXTURE" next --slug=wreck-me
assert_exit 1 $? "a checkout wreck refuses the launch"
assert_contains "$OUT" "not a registered worktree" "the wreck is named as a wreck"
assert_contains "$OUT" "git worktree prune" "the wreck's remedy is named"
queue_file "$FIXTURE" live-wt "true" "cluster-k"
WT_REG="$(cd "$FIXTURE/.." && pwd)/$(basename "$FIXTURE")-live-wt"
git -C "$FIXTURE" worktree add "$WT_REG" -b swarm/live-wt >/dev/null 2>&1
murm "$FIXTURE" next --slug=live-wt
assert_exit 1 $? "a registered worktree refuses the launch"
assert_contains "$OUT" "already exists and is registered" "the live worktree is named as registered"

suite "murmuration — next: the exit contract"

# Clean exit, verify green → branch pushed to origin, state done, worktree kept.
make_fixture
make_fake_session
queue_file "$FIXTURE" happy "true" "cluster-h"
HP="$(mktemp -d)"
(cd "$FIXTURE" && env HOME="$HP" PATH="$MINPATH" FAKE_COMMIT=1 "$MURM" next --session-command="$FAKE") >/dev/null 2>&1
wait_state "$FIXTURE" happy done
assert_contains "$(head -1 "$FIXTURE/.aether/swarm/state/happy")" "done|swarm/happy" "a clean session ends in state done"
git -C "$FIXTURE-origin.git" rev-parse --verify -q refs/heads/swarm/happy >/dev/null \
  && pass "the wrapper pushed the branch to origin" \
  || fail "the wrapper pushed the branch to origin"
assert_contains "$(cat "$FIXTURE/.aether/swarm/state/happy")" "pushed, but the PR could not be opened" \
  "without gh, the done note says what is missing"

[ -f "$HP/.vibe/agents/swarm-worker.toml" ] \
  && pass "the launcher installs the session profile on first use" \
  || fail "the launcher installs the session profile on first use"
murm "$FIXTURE" status
assert_contains "$OUT" "worktree present — prune" "a done item with its worktree still present says so"
WT="$(cd "$FIXTURE/.." && pwd)/$(basename "$FIXTURE")-happy"
[ -d "$WT" ] && pass "a done item keeps its worktree for review" || fail "a done item keeps its worktree for review"
murm "$FIXTURE" prune --dry-run
assert_contains "$OUT" "would remove" "prune --dry-run only reports"
[ -d "$WT" ] && pass "prune --dry-run touches nothing" || fail "prune --dry-run touches nothing"
murm "$FIXTURE" prune
assert_contains "$OUT" "removed" "prune removes the done item's worktree"
[ -d "$WT" ] && fail "prune removed the worktree" || pass "prune removed the worktree"

# With gh available, the wrapper opens the PR as a draft.
make_fixture
make_fake_session
queue_file "$FIXTURE" drafted "true" "cluster-d"
GHDIR="$(mktemp -d)"; GHLOG="$GHDIR/gh.log"
printf '#!/bin/bash\nprintf "%%s\\n" "$@" >> "%s"\n' "$GHLOG" > "$GHDIR/gh"
chmod +x "$GHDIR/gh"
HP="$(mktemp -d)"
(cd "$FIXTURE" && env HOME="$HP" PATH="$GHDIR:$MINPATH" FAKE_COMMIT=1 "$MURM" next --session-command="$FAKE") >/dev/null 2>&1
wait_state "$FIXTURE" drafted done
grep -qx -- "--draft" "$GHLOG" && pass "the PR is opened as a draft" \
  || fail "the PR is opened as a draft" "gh arguments: $(tr '\n' ' ' < "$GHLOG")"
grep -qx -- "swarm/drafted" "$GHLOG" && pass "the PR targets the swarm branch" \
  || fail "the PR targets the swarm branch" "gh arguments: $(tr '\n' ' ' < "$GHLOG")"
head -1 "$FIXTURE/.aether/swarm/state/drafted" | grep -q '^done|' && [ "$(wc -l < "$FIXTURE/.aether/swarm/state/drafted" | tr -d ' ')" -eq 1 ] \
  && pass "an opened PR leaves no note on the done state" \
  || fail "an opened PR leaves no note on the done state" "$(cat "$FIXTURE/.aether/swarm/state/drafted")"

# Verify red on a clean exit → quarantined, worktree torn down.
make_fixture
make_fake_session
queue_file "$FIXTURE" verify-red "false" "cluster-v"
HP="$(mktemp -d)"
(cd "$FIXTURE" && env HOME="$HP" PATH="$MINPATH" FAKE_COMMIT=1 "$MURM" next --session-command="$FAKE") >/dev/null 2>&1
wait_state "$FIXTURE" verify-red quarantined
assert_contains "$(cat "$FIXTURE/.aether/swarm/state/verify-red")" "verify re-run failed" "a red verify quarantines the item"
WT="$(cd "$FIXTURE/.." && pwd)/$(basename "$FIXTURE")-verify-red"
[ -d "$WT" ] && fail "a quarantined item's worktree is torn down" || pass "a quarantined item's worktree is torn down"

# Stopped early (time or price limit, exit 3) → quarantined with the export facts.
make_fixture
make_fake_session
queue_file "$FIXTURE" budget "true" "cluster-b"
HP="$(mktemp -d)"
(cd "$FIXTURE" && env HOME="$HP" PATH="$MINPATH" FAKE_RC=3 "$MURM" next --session-command="$FAKE") >/dev/null 2>&1
wait_state "$FIXTURE" budget quarantined
assert_contains "$(cat "$FIXTURE/.aether/swarm/state/budget")" "time or price limit" "exit 3 quarantines as a budget stop"
assert_contains "$(cat "$FIXTURE/.aether/swarm/state/budget")" "cost: \$0.42" "the parking note carries the session cost"

# The budget is the wrapper's guarantee, not the session CLI's promise: a
# session command that ignores --time-limit outlives its budget silently —
# the watchdog terminates it, and the parking note says so.
make_fixture
make_fake_session
mkdir -p "$FIXTURE/.aether/swarm/queue"
printf '# watchdog-me\nRead docs.\n\nverify: true\nbudget_minutes: 0\n' > "$FIXTURE/.aether/swarm/queue/watchdog-me.md"
HP="$(mktemp -d)"
(cd "$FIXTURE" && env HOME="$HP" PATH="$MINPATH" FAKE_SLEEP=60 "$MURM" next --session-command="$FAKE") >/dev/null 2>&1
wait_state "$FIXTURE" watchdog-me quarantined
[ -f "$FIXTURE/.aether/swarm/runs/watchdog-me/watchdog.txt" ] \
  && pass "the watchdog writes its note file" \
  || fail "the watchdog writes its note file" "$(ls "$FIXTURE/.aether/swarm/runs/watchdog-me/" 2>&1)"
assert_contains "$(cat "$FIXTURE/.aether/swarm/state/watchdog-me")" "budget watchdog: the session outlived its budget" "the watchdog stops a session that ignores the time limit"
assert_contains "$(cat "$FIXTURE/.aether/swarm/state/watchdog-me")" "terminated" "the note says how the session was stopped"
WT="$(cd "$FIXTURE/.." && pwd)/$(basename "$FIXTURE")-watchdog-me"
[ -d "$WT" ] && fail "the watchdoged session's worktree is torn down" || pass "the watchdoged session's worktree is torn down"

# The parking note carries the tail of the session log: a quarantined item
# must say what killed it, not send the supervisor hunting for
# runs/<slug>/log.txt by hand.
make_fixture
make_fake_session
queue_file "$FIXTURE" rc-two "true" "cluster-r"
HP="$(mktemp -d)"
(cd "$FIXTURE" && env HOME="$HP" PATH="$MINPATH" FAKE_RC=2 "$MURM" next --session-command="$FAKE") >/dev/null 2>&1
wait_state "$FIXTURE" rc-two quarantined
assert_contains "$(cat "$FIXTURE/.aether/swarm/state/rc-two")" "session exited with status 2" "a status-2 exit quarantines with the reason"
assert_contains "$(cat "$FIXTURE/.aether/swarm/state/rc-two")" "last lines of" "the parking note announces its log tail"
assert_contains "$(cat "$FIXTURE/.aether/swarm/state/rc-two")" "fake-session stdout line" "the log tail carries the session's own output"
[ -f "$FIXTURE/.aether/swarm/state/rc-two.gen" ] \
  && pass "a quarantined item keeps its generation token (a retry must differ)" \
  || fail "a quarantined item keeps its generation token (a retry must differ)"
murm "$FIXTURE" status
assert_contains "$OUT" "fake-session stdout line" "status renders the log tail with the note"

# `retry` replaces the four-step relaunch ritual: archive the note, drop the
# state, remove the worktree, delete the branch — each step used to be a
# refusal naming none of the others.
make_fixture
make_fake_session
queue_file "$FIXTURE" retry-me "true" "cluster-y"
HP="$(mktemp -d)"
(cd "$FIXTURE" && env HOME="$HP" PATH="$MINPATH" FAKE_RC=2 "$MURM" next --session-command="$FAKE") >/dev/null 2>&1
wait_state "$FIXTURE" retry-me quarantined
GEN_BEFORE="$(cat "$FIXTURE/.aether/swarm/state/retry-me.gen")"
OUT="$(cd "$FIXTURE" && env HOME="$HP" PATH="$MINPATH" "$MURM" retry retry-me --session-command="$FAKE" 2>&1)"
assert_exit 0 $? "retry accepts a quarantined item"
assert_contains "$OUT" "retrying retry-me" "retry announces what it does"
assert_contains "$OUT" "parking/" "retry says where the note went"
wait_state "$FIXTURE" retry-me done
assert_contains "$(cat "$FIXTURE/.aether/swarm/state/retry-me")" "done|swarm/retry-me" "the retried item lands in done"
ls "$FIXTURE/.aether/swarm/state/parking/" | grep -q '^retry-me-' \
  && pass "the parking note is archived under state/parking/" \
  || fail "the parking note is archived under state/parking/"
GEN_AFTER=""
for i in $(seq 1 100); do
  GEN_AFTER="$(cat "$FIXTURE/.aether/swarm/state/retry-me.gen" 2>/dev/null)"
  [ -n "$GEN_AFTER" ] && [ "$GEN_AFTER" != "$GEN_BEFORE" ] && break
  sleep 0.1
done
[ "$GEN_AFTER" != "$GEN_BEFORE" ] \
  && pass "retry mints a new generation token" \
  || fail "retry mints a new generation token" "before=$GEN_BEFORE after=$GEN_AFTER"
grep -q "session exited with status 2" "$FIXTURE/.aether/swarm/state/parking/"retry-me-* \
  && pass "the archived note keeps the quarantine evidence" \
  || fail "the archived note keeps the quarantine evidence"
git -C "$FIXTURE-origin.git" rev-parse --verify -q refs/heads/swarm/retry-me >/dev/null \
  && pass "the retried item pushed its branch" \
  || fail "the retried item pushed its branch"
murm "$FIXTURE" status
assert_contains "$OUT" "0 quarantined" "the retried item no longer counts as quarantined"

# The load-bearing guard: a quarantined item whose branch has commits is work
# a human has not reviewed — retry refuses it, and the state stays untouched.
make_fixture
make_fake_session
queue_file "$FIXTURE" has-work "true" "cluster-w"
HP="$(mktemp -d)"
(cd "$FIXTURE" && env HOME="$HP" PATH="$MINPATH" FAKE_COMMIT=1 FAKE_RC=2 "$MURM" next --session-command="$FAKE") >/dev/null 2>&1
wait_state "$FIXTURE" has-work quarantined
OUT="$(cd "$FIXTURE" && env HOME="$HP" PATH="$MINPATH" "$MURM" retry has-work --session-command="$FAKE" 2>&1)"
assert_exit 1 $? "retry refuses a branch with commits"
assert_contains "$OUT" "has commits — that is work to review" "the refusal names the guard"
assert_contains "$(head -1 "$FIXTURE/.aether/swarm/state/has-work")" "quarantined" "the state is left in place"

# Retry is for quarantined items only — done, running and stateless items
# are refused, each with the state it is in.
make_fixture
make_fake_session
queue_file "$FIXTURE" clean-done "true" "cluster-d"
queue_file "$FIXTURE" no-state "true" "cluster-n"
state_file "$FIXTURE" clean-done "done|swarm/clean-done|/nonexistent-wt|1|1|90"
OUT="$(cd "$FIXTURE" && env HOME="$HP" PATH="$MINPATH" "$MURM" retry clean-done 2>&1)"
assert_exit 1 $? "retry refuses a done item"
assert_contains "$OUT" "is done, not quarantined" "the refusal names the state"
OUT="$(cd "$FIXTURE" && env HOME="$HP" PATH="$MINPATH" "$MURM" retry no-state 2>&1)"
assert_exit 1 $? "retry refuses an item with no state"
assert_contains "$OUT" "no session state" "the refusal says there is nothing to retry"

# A user-edited profile wins — the launch refuses and the item stays ready.
make_fixture
make_fake_session
queue_file "$FIXTURE" profile-edit "true" "cluster-p"
HP="$(mktemp -d)"
mkdir -p "$HP/.vibe/agents"
printf 'display_name = "Mine"\n' > "$HP/.vibe/agents/swarm-worker.toml"
(cd "$FIXTURE" && env HOME="$HP" PATH="$MINPATH" "$MURM" next --session-command="$FAKE") >/dev/null 2>&1
[ ! -f "$FIXTURE/.aether/swarm/state/profile-edit" ] \
  && pass "a refused launch leaves the item ready (no state written)" \
  || fail "a refused launch leaves the item ready (no state written)"
assert_contains "$(cat "$HP/.vibe/agents/swarm-worker.toml")" 'Mine' "the user's profile edit is left untouched"

summary
