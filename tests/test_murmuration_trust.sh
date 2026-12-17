#!/usr/bin/env bash
# tests/test_murmuration_trust.sh — the trust modes: per-item profile
# selection, the swarm-gated install, the manual attached launch, and the
# no-TTY refusal. The waiting clock — wait/resume, the interval records, the
# suspended elapsed, and the max_parallel slot rule — is asserted here too.
#
# A manual launch is attached, so these tests give `murmuration next` a real
# terminal through tests/pty.py; everything else runs on the fixtures the
# other murmuration files use.
set -u

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
. "$REPO/tests/lib.sh"

suite "murmuration trust — profile prints both modes"

murm "$REPO" profile
assert_exit 0 $? "profile prints cleanly"
assert_contains "$OUT" "swarm-worker — trust: full" "profile names the full-trust profile"
assert_contains "$OUT" "swarm-gated — trust: manual" "profile names the manual-trust profile"
assert_contains "$OUT" 'permission = "always"' "the full profile never prompts"
assert_contains "$OUT" 'permission = "ask"' "the manual profile asks the terminal"
assert_contains "$OUT" 'display_name = "Swarm Gated"' "the gated profile is installed under its own name"
n_push="$(printf '%s\n' "$OUT" | grep -c '"git push",' || true)"
[ "$n_push" = 2 ] && pass "the denylist holds in both modes (git push)" \
  || fail "the denylist holds in both modes (git push)" "found $n_push denylist entries, expected 2"
n_pr="$(printf '%s\n' "$OUT" | grep -c '"gh pr",' || true)"
[ "$n_pr" = 2 ] && pass "the denylist holds in both modes (gh pr)" \
  || fail "the denylist holds in both modes (gh pr)" "found $n_pr denylist entries, expected 2"
if printf '%s' "$OUT" | grep -q '"git commit"'; then
  fail "neither profile denies git commit" 'expected no "git commit" denylist entry'
else
  pass "neither profile denies git commit"
fi
assert_contains "$OUT" 'always allow" at one prompt degrades this item' "the gated profile names the always-allow degradation"

suite "murmuration trust — the queue header drives the launch"

# `trust:` is read per item: full when absent, manual when stated, and a
# typo is an error before anything is created — a misspelled mode would
# silently launch an approval-needing item unattended.
make_fixture
make_fake_session
queue_file "$FIXTURE" dry-full "true" "cluster-t"
murm "$FIXTURE" next --dry-run
assert_contains "$OUT" "trust:     full" "a queue file without trust: launches as full"
queue_file "$FIXTURE" dry-manual "true" "cluster-t"
queue_trust "$FIXTURE" dry-manual manual
murm "$FIXTURE" next --dry-run --slug=dry-manual
assert_contains "$OUT" "trust:     manual" "dry-run shows the item's trust mode"
murm "$FIXTURE" next --dry-run
assert_contains "$OUT" "would launch dry-full" "dry-run is exempt from the manual TTY refusal"

queue_file "$FIXTURE" bogus-trust "true" "cluster-t"
queue_trust "$FIXTURE" bogus-trust bogus
murm "$FIXTURE" next --slug=bogus-trust
assert_exit 1 $? "a misspelled trust mode is an error"
assert_contains "$OUT" "trust is not full or manual: bogus" "the error names the bad value"
[ ! -f "$FIXTURE/.aether/swarm/state/bogus-trust" ] \
  && pass "a refused trust value leaves no state" \
  || fail "a refused trust value leaves no state"

# Per-item selection: a full item launches headless behind swarm-worker, and
# only that profile is installed; a manual item launches attached behind
# swarm-gated, and only that one is installed.
make_fixture
make_fake_session
queue_file "$FIXTURE" full-one "true" "cluster-t"
HP="$(mktemp -d)"
(cd "$FIXTURE" && env HOME="$HP" PATH="$MINPATH" FAKE_COMMIT=1 "$MURM" next --session-command="$FAKE") >/dev/null 2>&1
wait_state "$FIXTURE" full-one done
assert_contains "$(cat "$FIXTURE/.aether/swarm/runs/full-one/args")" "--agent swarm-worker" \
  "a full item launches with the swarm-worker agent"
[ -f "$HP/.vibe/agents/swarm-worker.toml" ] \
  && pass "a full item installs the swarm-worker profile" \
  || fail "a full item installs the swarm-worker profile"
[ ! -f "$HP/.vibe/agents/swarm-gated.toml" ] \
  && pass "a full item installs no gated profile" \
  || fail "a full item installs no gated profile"

make_fixture
make_fake_session
queue_file "$FIXTURE" gated-one "true" "cluster-t"
queue_trust "$FIXTURE" gated-one manual
HP="$(mktemp -d)"
pty_murm_next "$HP" FAKE_COMMIT=1
wait_state "$FIXTURE" gated-one done
wait "$PTY_PID"
assert_contains "$(cat "$FIXTURE/.aether/swarm/runs/gated-one/args")" "--agent swarm-gated" \
  "a manual item launches with the swarm-gated agent"
[ -f "$HP/.vibe/agents/swarm-gated.toml" ] \
  && pass "a manual item installs the swarm-gated profile" \
  || fail "a manual item installs the swarm-gated profile"
[ ! -f "$HP/.vibe/agents/swarm-worker.toml" ] \
  && pass "a manual item installs no worker profile" \
  || fail "a manual item installs no worker profile"
assert_contains "$(cat "$FIXTURE/.aether/swarm/state/gated-one")" "done|swarm/gated-one" \
  "an attached manual item runs the same exit contract"
assert_contains "$(cat "$FIXTURE/.aether/swarm/runs/gated-one/handoff.md")" "manual trust" \
  "the manual handoff tells the session a human approves"

# A manual launch without a TTY is refused before anything is created —
# never launched to park on its first unanswered prompt.
make_fixture
make_fake_session
queue_file "$FIXTURE" notty-one "true" "cluster-t"
queue_trust "$FIXTURE" notty-one manual
OUT="$(cd "$FIXTURE" && env HOME="$HP" PATH="$MINPATH" "$MURM" next --slug=notty-one --session-command="$FAKE" </dev/null 2>&1)"
assert_exit 0 $? "a no-TTY refusal is a refusal, not an error"
assert_contains "$OUT" "refusing: notty-one runs in manual trust" "the refusal names the item and the mode"
assert_contains "$OUT" "no TTY" "the refusal names the reason"
assert_contains "$OUT" "interactive terminal" "the refusal names the way out"
[ ! -f "$FIXTURE/.aether/swarm/state/notty-one" ] \
  && pass "a no-TTY refusal leaves the item ready (no state written)" \
  || fail "a no-TTY refusal leaves the item ready (no state written)"
[ ! -d "$(dirname "$FIXTURE")/$(basename "$FIXTURE")-notty-one" ] \
  && pass "a no-TTY refusal creates no worktree" \
  || fail "a no-TTY refusal creates no worktree"

# The never-overwrite rule covers the gated profile too: a user edit wins and
# the launch refuses, leaving the item ready.
make_fixture
make_fake_session
queue_file "$FIXTURE" gated-edit "true" "cluster-t"
queue_trust "$FIXTURE" gated-edit manual
HP2="$(mktemp -d)"
mkdir -p "$HP2/.vibe/agents"
printf 'display_name = "Mine"\n' > "$HP2/.vibe/agents/swarm-gated.toml"
pty_murm_next "$HP2"
wait "$PTY_PID"
[ ! -f "$FIXTURE/.aether/swarm/state/gated-edit" ] \
  && pass "a refused manual launch leaves the item ready (no state written)" \
  || fail "a refused manual launch leaves the item ready (no state written)"
assert_contains "$(cat "$HP2/.vibe/agents/swarm-gated.toml")" 'Mine' "the user's gated profile edit is left untouched"

suite "murmuration trust — wait/resume round-trip"

# wait flips a running manual item to waiting and opens an interval record;
# resume flips it back and closes the record. The session lives long enough
# for both to happen while it runs.
make_fixture
make_fake_session
queue_file "$FIXTURE" clock-one "true" "cluster-c"
queue_trust "$FIXTURE" clock-one manual
HP="$(mktemp -d)"
pty_murm_next "$HP" FAKE_COMMIT=1 FAKE_SLEEP=8
wait_state "$FIXTURE" clock-one running
murm "$FIXTURE" wait clock-one
assert_contains "$(head -1 "$FIXTURE/.aether/swarm/state/clock-one")" "waiting|swarm/clock-one" \
  "wait flips a running item to waiting"
grep -q '^wait|[0-9]*$' "$FIXTURE/.aether/swarm/state/clock-one" \
  && pass "wait records an open interval" \
  || fail "wait records an open interval" "$(cat "$FIXTURE/.aether/swarm/state/clock-one")"
murm "$FIXTURE" status
assert_contains "$OUT" "waiting     clock-one" "status renders the waiting item"
assert_contains "$OUT" "approval pending" "the waiting render says an approval is pending"
assert_contains "$OUT" "worktree held:" "the waiting render shows the held worktree"
assert_contains "$OUT" "murmuration resume clock-one" "the waiting render names the way back"
murm "$FIXTURE" resume clock-one
assert_contains "$(head -1 "$FIXTURE/.aether/swarm/state/clock-one")" "running|swarm/clock-one" \
  "resume flips the item back to running"
grep -q '^wait|[0-9]*|[0-9]*$' "$FIXTURE/.aether/swarm/state/clock-one" \
  && pass "resume closes the interval record" \
  || fail "resume closes the interval record" "$(cat "$FIXTURE/.aether/swarm/state/clock-one")"
if grep -q '^wait|[0-9]*$' "$FIXTURE/.aether/swarm/state/clock-one"; then
  fail "no interval stays open after resume" "an open record remains"
else
  pass "no interval stays open after resume"
fi
assert_contains "$OUT" "waited" "resume reports how long the item waited"
wait "$PTY_PID"
wait_state "$FIXTURE" clock-one done
grep -q '^wait|[0-9]*|[0-9]*$' "$FIXTURE/.aether/swarm/state/clock-one" \
  && pass "the closed interval survives into the done state" \
  || fail "the closed interval survives into the done state"

# Teardown closes an open interval: a session that ends while its item is
# waiting leaves a complete record, never an open one — a killed item must
# not overstate its elapsed.
make_fixture
make_fake_session
queue_file "$FIXTURE" clock-two "true" "cluster-c"
queue_trust "$FIXTURE" clock-two manual
HP="$(mktemp -d)"
pty_murm_next "$HP" FAKE_COMMIT=1 FAKE_SLEEP=3
wait_state "$FIXTURE" clock-two running
murm "$FIXTURE" wait clock-two
wait "$PTY_PID"
wait_state "$FIXTURE" clock-two done
grep -q '^wait|[0-9]*|[0-9]*$' "$FIXTURE/.aether/swarm/state/clock-two" \
  && pass "teardown closes an open wait interval" \
  || fail "teardown closes an open wait interval" "$(cat "$FIXTURE/.aether/swarm/state/clock-two")"
if grep -q '^wait|[0-9]*$' "$FIXTURE/.aether/swarm/state/clock-two"; then
  fail "no interval stays open after teardown" "an open record remains"
else
  pass "no interval stays open after teardown"
fi

# The elapsed computation, asserted directly on recorded intervals: a state
# 10 minutes old with a 4-minute closed wait shows 6m; add a 2-minute open
# wait and the waiting item shows 4m with 6m waited. Live pids keep the
# lines off the STALE branch, which does not render elapsed.
make_fixture
NOW="$(date +%s)"
queue_file "$FIXTURE" calc-one "true" "cluster-c"
queue_file "$FIXTURE" calc-two "true" "cluster-c"
state_file "$FIXTURE" calc-one "running|swarm/calc-one|/nowhere|$$|$((NOW - 600))|90" \
  "wait|$((NOW - 540))|$((NOW - 300))"
state_file "$FIXTURE" calc-two "waiting|swarm/calc-two|/nowhere-held|$$|$((NOW - 600))|90" \
  "wait|$((NOW - 540))|$((NOW - 300))" "wait|$((NOW - 120))"
murm "$FIXTURE" status
assert_contains "$OUT" "6m/90m" "elapsed subtracts a closed wait interval"
assert_contains "$OUT" "4m/90m" "elapsed subtracts closed and open intervals alike"
assert_contains "$OUT" "waited 6m" "the waiting render shows the total waited"
assert_contains "$OUT" "worktree held: /nowhere-held" "the waiting render shows the held worktree"
assert_contains "$OUT" "1 running, 1 waiting, 0 quarantined, 0 done, 0 blocked, 0 ready" \
  "the summary counts waiting items"

# The intervals are bookkeeping, not note text: a quarantined item's note
# render skips them.
make_fixture
state_file "$FIXTURE" note-one "quarantined|swarm/note-one|/nowhere|1|$((NOW - 600))|90" \
  "wait|$((NOW - 540))|$((NOW - 300))" "session exited with status 2"
murm "$FIXTURE" status
assert_contains "$OUT" "session exited with status 2" "the note still renders"
if printf '%s' "$OUT" | grep -q '^ *wait|'; then
  fail "the note render skips interval records" "a wait| line leaked into the note"
else
  pass "the note render skips interval records"
fi

# The slot rule: waiting items do not count toward max_parallel, so a ready
# item launches over them — and the refusal at a genuinely full flock names
# the counting rule.
make_fixture
make_fake_session
queue_file "$FIXTURE" slot-a "true" "cluster-s"
queue_file "$FIXTURE" slot-b "true" "cluster-s"
queue_file "$FIXTURE" slot-ready "true" "cluster-s"
state_file "$FIXTURE" slot-a "waiting|swarm/slot-a|/nowhere|$$|$((NOW - 60))|90" "wait|$NOW"
state_file "$FIXTURE" slot-b "waiting|swarm/slot-b|/nowhere|$$|$((NOW - 60))|90" "wait|$NOW"
HP="$(mktemp -d)"
(cd "$FIXTURE" && env HOME="$HP" PATH="$MINPATH" FAKE_COMMIT=1 "$MURM" next --session-command="$FAKE") >/dev/null 2>&1
wait_state "$FIXTURE" slot-ready done
pass "a waiting item does not block a launch at max_parallel"

make_fixture
queue_file "$FIXTURE" full-a "true" "cluster-s"
queue_file "$FIXTURE" full-b "true" "cluster-s"
queue_file "$FIXTURE" full-c "true" "cluster-s"
state_file "$FIXTURE" full-a "running|swarm/full-a|/nowhere|$$|$((NOW - 60))|90"
state_file "$FIXTURE" full-b "running|swarm/full-b|/nowhere|$$|$((NOW - 60))|90"
murm "$FIXTURE" next
assert_contains "$OUT" "refusing: 2 running session(s) is the maximum" "a full flock still refuses"
assert_contains "$OUT" "waiting items free their slot and do not count" "the refusal names the counting rule"

# The clock commands refuse what they are not: wait is for running manual
# items only, resume for waiting ones.
murm "$FIXTURE" wait full-a
assert_contains "$OUT" "runs in full trust" "wait refuses a full-trust item"
murm "$FIXTURE" resume full-a
assert_contains "$OUT" "is running, not waiting" "resume refuses a running item"
state_file "$FIXTURE" full-a "done|swarm/full-a|/nowhere|1|1|90"
murm "$FIXTURE" wait full-a
assert_contains "$OUT" "is done, not running" "wait refuses a done item"
murm "$FIXTURE" wait ghost-item
assert_contains "$OUT" "has no session state" "wait refuses an item with no state"

summary
