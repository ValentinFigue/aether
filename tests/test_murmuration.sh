#!/usr/bin/env bash
# tests/test_murmuration.sh — the flock: the session policy, the engine
# install/uninstall, the status render, and every refusal before launch.
# The exit contract lives in test_murmuration_launch.sh — the split exists so
# the parallel runner is not walled by one long file. The fixtures live in
# tests/lib.sh.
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
assert_contains "$OUT" "1 running, 0 waiting, 1 quarantined, 1 done, 0 blocked, 1 ready" "the summary counts every state"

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

summary
