#!/usr/bin/env bash
# tests/lib.sh — minimal assertion helpers.
#
# Deliberately dependency-free rather than bats: aether is pure shell and its
# selling point is "clone and run", so the test suite must not require a
# package install to execute here or in CI.

TESTS_RUN=0
TESTS_FAILED=0
CURRENT_SUITE=""

RED=$'\033[31m'; GREEN=$'\033[32m'; DIM=$'\033[2m'; RESET=$'\033[0m'
[ -t 1 ] || { RED=""; GREEN=""; DIM=""; RESET=""; }

suite() {
  CURRENT_SUITE="$1"
  printf '\n%s── %s ──%s\n' "$DIM" "$1" "$RESET"
}

pass() {
  TESTS_RUN=$((TESTS_RUN + 1))
  printf '  %s✓%s %s\n' "$GREEN" "$RESET" "$1"
}

fail() {
  TESTS_RUN=$((TESTS_RUN + 1))
  TESTS_FAILED=$((TESTS_FAILED + 1))
  printf '  %s✗%s %s\n' "$RED" "$RESET" "$1"
  shift
  for line in "$@"; do printf '      %s\n' "$line"; done
}

assert_eq() {
  local expected="$1" actual="$2" msg="$3"
  if [ "$expected" = "$actual" ]; then
    pass "$msg"
  else
    fail "$msg" "expected: $expected" "actual:   $actual"
  fi
}

assert_exit() {
  local expected="$1" actual="$2" msg="$3"
  if [ "$expected" -eq "$actual" ]; then
    pass "$msg"
  else
    fail "$msg" "expected exit $expected, got $actual"
  fi
}

assert_contains() {
  local haystack="$1" needle="$2" msg="$3"
  case "$haystack" in
    *"$needle"*) pass "$msg" ;;
    *) fail "$msg" "expected output to contain: $needle" "actual: ${haystack:0:200}" ;;
  esac
}

# ── Capture/diff helpers ─────────────────────────────────────────────────────
# The BEFORE/AFTER byte-identity pattern the lib refactor improvised by hand:
# capture a command's output once, run it again after whatever is under test,
# and require not one byte of drift. stdout only — stderr carries timing and
# progress noise no byte-identity gate should have to predict.

capture_out() { # <name> <command...> — store the command's stdout under <name>
  local name="$1"; shift
  if [ -z "${CAPTURE_DIR:-}" ]; then
    CAPTURE_DIR=$(mktemp -d "${TMPDIR:-/tmp}/aether-capture.XXXXXXXX")
    CLEANUP_DIRS+=("$CAPTURE_DIR")
  fi
  "$@" > "$CAPTURE_DIR/$name"
}

assert_same_out() { # <name> <command...> — rerun and demand byte-identical stdout
  local name="$1" again; shift
  if [ -z "${CAPTURE_DIR:-}" ] || [ ! -f "$CAPTURE_DIR/$name" ]; then
    fail "$name: no earlier capture to compare against" "call capture_out $name first"
    return 0
  fi
  again="$CAPTURE_DIR/$name.again"
  "$@" > "$again"
  if cmp -s "$CAPTURE_DIR/$name" "$again"; then
    pass "$name: output is byte-identical across runs"
  else
    fail "$name: output drifted from the earlier capture" \
         "diff of the two captures:" \
         "$(diff "$CAPTURE_DIR/$name" "$again" | head -5)"
  fi
  rm -f "$again"
}

# aether_functions <repo> — define the CLI's full function surface in this
# shell: the config reader, every lib module, and whatever still lives in
# bin/aether above the runtime marker. For tests that call engine internals
# (_op_copy, _json_mcp_sync) directly rather than through the CLI.
aether_functions() {
  local _repo="$1" _m
  . "$_repo/hooks/aether-config.sh" 2>/dev/null
  for _m in "$_repo"/lib/*.sh; do [ -f "$_m" ] && . "$_m"; done
  eval "$(sed '/^# ── runtime/,$d' "$_repo/bin/aether")"
}

summary() {
  printf '\n'
  if [ "$TESTS_FAILED" -eq 0 ]; then
    printf '%s%d passed%s\n' "$GREEN" "$TESTS_RUN" "$RESET"
    return 0
  fi
  printf '%s%d of %d failed%s\n' "$RED" "$TESTS_FAILED" "$TESTS_RUN" "$RESET"
  return 1
}

# ── Hook helpers ─────────────────────────────────────────────────────────────

# payload <tool_name> <command-or-path>  → the JSON Claude Code sends a hook
payload() {
  python3 -c '
import json, sys
tool, val = sys.argv[1], sys.argv[2]
key = "command" if tool == "Bash" else "file_path"
print(json.dumps({"tool_name": tool, "tool_input": {key: val}}))
' "$1" "$2"
}

# run_standalone <hook-file> <tool_name> <value>
# Invokes the hook the way Claude Code does: JSON on stdin, exit code out.
# Sets $OUT and returns the hook's exit code.
#
# Note for callers: do NOT wrap these in $( ). They communicate via the global
# $OUT precisely so the exit code survives — a command substitution would run
# them in a subshell and discard it.
run_standalone() {
  local hook="$1" tool="$2" val="$3"
  OUT=$(payload "$tool" "$val" | bash "$hook" 2>&1)
  return $?
}

# run_suite <hook-file> <gate-fn> <tool_name> <value>
# Invokes the same gate the way enforce-suite.sh does: sourced with SUITE_MODE=1
# and pre-parsed variables. Sets $OUT and returns the gate's exit code.
run_suite() {
  local hook="$1" fn="$2" tool="$3" val="$4" repo
  repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
  OUT=$(
    payload "$tool" "$val" | SUITE_MODE=1 bash -c '
      . "$3/hooks/aether-config.sh"
      # Exactly what enforce-suite.sh does before it dispatches: one parse, which
      # sets tool_name, cmd_or_path and the AETHER_* the gates read. Setting those
      # by hand here would have made the equivalence assertion vacuous — the whole
      # point is that both modes go through this same function.
      aether_parse_command "$(cat)"
      . "$1"
      "$2"
    ' _ "$hook" "$fn" "$repo" 2>&1
  )
  return $?
}

# assert_dual_mode <hook> <gate-fn> <tool> <value> <label>
# The core Phase 5 guarantee: a gate must behave identically whether the plugin
# hook runs standalone or is sourced by the suite dispatcher.
assert_dual_mode() {
  local hook="$1" fn="$2" tool="$3" val="$4" label="$5"
  local so su se ue
  run_standalone "$hook" "$tool" "$val"; se=$?; so="$OUT"
  run_suite "$hook" "$fn" "$tool" "$val"; ue=$?; su="$OUT"
  # Identical output, and the same verdict — but not necessarily the same number.
  # A gate returns 2 for a block and 1 for a nudge so the dispatcher's budget can
  # tell them apart; standalone, the entrypoint clamps both to 1 because the hook
  # contract is exit 0 or 1 and never 2. assert_severity pins the distinction the
  # clamp erases.
  local sv uv
  sv=$([ "$se" -eq 0 ] && echo silent || echo speaks)
  uv=$([ "$ue" -eq 0 ] && echo silent || echo speaks)
  if [ "$so" = "$su" ] && [ "$sv" = "$uv" ]; then
    pass "$label ($sv, identical in both modes)"
  else
    fail "$label" \
      "standalone: exit=$se output=${so:0:90}" \
      "suite:      exit=$ue output=${su:0:90}"
  fi
}

# assert_severity <hook> <gate-fn> <tool> <value> <expected-rc> <label>
# The gate's return code in suite mode: 0 silent, 1 nudge, 2 block. The budget in
# enforce-suite.sh suppresses nudges and never suppresses blocks, so a gate that
# returns the wrong number is a guardrail that silently stops guarding.
assert_severity() {
  local hook="$1" fn="$2" tool="$3" val="$4" want="$5" label="$6" got
  run_suite "$hook" "$fn" "$tool" "$val"; got=$?
  if [ "$got" -eq "$want" ]; then
    pass "$label (rc=$got)"
  else
    fail "$label" "expected rc=$want, got rc=$got"
  fi
}

# ── Shared fixtures ───────────────────────────────────────────────────────────
# Every test file defines REPO before sourcing this, so REPO-derived values are
# safe to compute here.

# Throwaway HOME. Tests never `export HOME`: it would silently redirect the
# rest of the suite at the real home directory. Each fake HOME is registered
# here and removed by the trap on exit. The ${arr+...} form keeps cleanup valid
# under `set -u` with an empty array on bash 3.2. CLEANUP_DIRS holds the
# capture_out throwaway, removed the same way; it is a sibling registry rather
# than a second fake HOME.
FAKE_HOMES=()
CLEANUP_DIRS=()
new_home() {
  local h; h=$(mktemp -d)
  FAKE_HOMES+=("$h")
  printf '%s' "$h"
}
cleanup() {
  for h in ${FAKE_HOMES[@]+"${FAKE_HOMES[@]}"} ${CLEANUP_DIRS[@]+"${CLEANUP_DIRS[@]}"}; do rm -rf "$h"; done
}
trap cleanup EXIT

# jq-free JSON probe.
jsonq() { python3 -c "$2" "$1" 2>/dev/null; }

# Read the version from the source rather than restated, so a release does not
# fail the tests.
VER=$(sed -n 's/^VERSION="\(.*\)"/\1/p' "$REPO/bin/aether")

# ── murmuration test fixtures ─────────────────────────────────────────────────
# A git repo with queue plan files and a bare origin, plus a fake headless
# session — the real one costs money and minutes. Pure definitions, inert in
# every file that never calls them. The CLI runs with a minimal PATH — no
# aether on it — which is its documented degradation path, so the tests pin
# the fallback defaults as well as the behaviour.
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
all_args="$*"
wd="" od=""
while [ $# -gt 0 ]; do
  case "$1" in
    --workdir) wd="$2"; shift 2 ;;
    --output-dir) od="${2%/}"; shift 2 ;;
    *) shift ;;
  esac
done
cd "$wd" || exit 9
printf '%s\n' "$all_args" > "$od/args"
echo "fake-session stdout line"
if [ -n "${FAKE_CHILD:-}" ]; then ( sleep 60 ) & printf '%s\n' "$!" > "$od/child-pid"; fi
[ -n "${FAKE_SLEEP:-}" ] && {
  sleep "$FAKE_SLEEP" &
  _sl=$!
  trap 'kill "$_sl" 2>/dev/null; exit 143' TERM
  wait "$_sl"
}
if [ -n "${FAKE_COMMIT}" ]; then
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

queue_trust() { # <repo> <slug> <full|manual> — set the trust header on a queue file
  printf 'trust: %s\n' "$3" >> "$1/.aether/swarm/queue/$2.md"
}

queue_plan() { # <repo> <slug> <plan-file>#<section-anchor> — the plan anchor
  printf 'plan: %s\n' "$3" >> "$1/.aether/swarm/queue/$2.md"
}

pr_record() { # <repo> <slug> <pr-url> — the exit contract's handoff record
  mkdir -p "$1/.aether/swarm/runs/$2"
  printf '%s\n' "$3" > "$1/.aether/swarm/runs/$2/pr"
}

land_branch() { # <repo> <branch> — advance the default branch over the branch,
                # as a merged PR leaves the checkout
  local def
  def="$(git -C "$1" symbolic-ref --short HEAD)"
  git -C "$1" checkout -q -b "$2"
  git -C "$1" commit -q --allow-empty -m "item work"
  git -C "$1" checkout -q "$def"
  git -C "$1" merge -q --ff-only "$2"
}

# pty_murm_next <home> [VAR=VAL ...] — `murmuration next` under a pty in
# $FIXTURE, backgrounded: a manual launch is attached, so `next` blocks until
# the session's exit contract is done, and the test polls the state meanwhile.
# Sets PTY_PID; the caller reaps it with `wait "$PTY_PID"`.
pty_murm_next() {
  local hp="$1"; shift
  ( cd "$FIXTURE" && exec python3 "$REPO/tests/pty_run.py" "HOME=$hp" "PATH=$MINPATH" "$@" -- "$MURM" next --session-command="$FAKE" ) &
  PTY_PID=$!
}

# mk — the same throwaway directory as new_home, under the short name the
# config and doctor test files use for their fixtures.
mk() { new_home; }
