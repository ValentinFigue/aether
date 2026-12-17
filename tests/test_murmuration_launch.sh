#!/usr/bin/env bash
# tests/test_murmuration_launch.sh — the launcher's exit contract: clean exit
# with verify green pushes and opens the PR, every other exit quarantines with
# a parking note. Split out of test_murmuration.sh so the parallel runner is
# not walled by one long file; same assertions, regrouped. The fixtures live
# in tests/lib.sh.
set -u

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
. "$REPO/tests/lib.sh"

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
printf '#!/bin/bash\nprintf "%%s\\n" "$@" >> "%s"\nprintf "https://github.com/swarm/test/pull/21\\n"\n' "$GHLOG" > "$GHDIR/gh"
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
assert_contains "$(cat "$FIXTURE/.aether/swarm/runs/drafted/pr" 2>/dev/null)" \
  "pull/21" "the handoff records the PR URL for the trace"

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
