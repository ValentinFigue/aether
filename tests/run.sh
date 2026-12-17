#!/usr/bin/env bash
# tests/run.sh — run the aether test suite.
#
#   bash tests/run.sh              # everything, test files run in parallel
#   bash tests/run.sh gates        # only tests/test_gates.sh
#   bash tests/run.sh --repeat 5   # everything, five times — intermittents
#                                   named per file at the end
#   AETHER_TEST_JOBS=1 bash tests/run.sh   # serial: one file at a time, streamed
#
# No external dependencies: python3 (already required by every hook) and bash.
#
# The files are independent — each builds its own throwaway HOME and fixture
# repos, and the repo itself is only read — so they are safe to run side by
# side. That matters because the suite's cost is process spawns (thousands of
# short-lived bash/awk/python3), not memory or network: wall time scales with
# concurrency until the slowest single file is the floor. Parallelism is
# bounded by core count. Each file's output is captured to a temp file and
# replayed in glob order once the run ends, with one progress line printed as
# each file finishes; AETHER_TEST_JOBS=1 restores the old serial streaming.

set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
cd "$REPO" || exit 1

# A local install inside the repo silently corrupts every test. _manifest_get
# prefers the local manifest and resolves it against CWD, not $HOME, so a stray
# .aether/manifest here overrides each test's throwaway HOME — which is
# how `aether status` and `aether update` assertions started reading the
# developer's own install. Fail loudly rather than produce quiet nonsense.
for stray in .aether/manifest .bin/aether .aether/hooks/enforce-suite.sh; do
  if [ -e "$stray" ]; then
    printf '\033[31mrefusing to run: %s exists\033[0m\n' "$stray" >&2
    printf 'A local aether install in this repo overrides the tests fake HOME.\n' >&2
    printf 'Remove it first:  rm -rf .bin .aether/manifest .claude/hooks\n' >&2
    exit 1
  fi
done

# --repeat N hunts intermittents by re-running the whole selection N times.
# Bounded on purpose: the runner is spawn-bound, so an unbounded repeat count
# is a job scheduler, not a flag; anything outside 1–10 is refused outright.
repeat=1
filter=""
while [ $# -gt 0 ]; do
  case "$1" in
    --repeat)
      [ "$#" -ge 2 ] || { printf 'Usage: bash tests/run.sh [--repeat N] [test-name]\n' >&2; exit 1; }
      repeat="$2"; shift 2 ;;
    --repeat=*)
      repeat="${1#--repeat=}"; shift ;;
    -*)
      printf 'Unknown option: %s\n' "$1" >&2; exit 1 ;;
    *)
      [ -z "$filter" ] || { printf 'One test name at a time, not %s and %s\n' "$filter" "$1" >&2; exit 1; }
      filter="$1"; shift ;;
  esac
done
case "$repeat" in
  # 0* as well as 0: "00" would otherwise run zero loops and report success.
  ''|*[!0-9]*|0*) printf -- '--repeat takes a count between 1 and 10, got "%s"\n' "$repeat" >&2; exit 1 ;;
esac
if [ "$repeat" -gt 10 ]; then
  printf -- '--repeat takes a count between 1 and 10, got "%s"\n' "$repeat" >&2
  exit 1
fi

files=()
names=()
for f in tests/test_*.sh; do
  [ -f "$f" ] || continue
  name=$(basename "$f" .sh); name=${name#test_}
  if [ -n "$filter" ] && [ "$name" != "$filter" ]; then continue; fi
  files+=("$f")
  names+=("$name")
done

if [ "${#files[@]}" -eq 0 ]; then
  printf 'No test files matched %s\n' "${filter:-*}" >&2
  exit 1
fi

# Both runners set RUN_FAILED — the file names that failed this run — so the
# repeat loop can name intermittents without reaching inside them.
run_serial() {
  local i
  RUN_FAILED=""
  for ((i = 0; i < ${#files[@]}; i++)); do
    printf '\n\033[1m═══ %s ═══\033[0m\n' "${names[$i]}"
    if ! bash "${files[$i]}"; then failed=$((failed + 1)); RUN_FAILED="$RUN_FAILED $(basename "${files[$i]}")"; fi
  done
}

run_parallel() { # <concurrency>
  local j="$1" i b rc tmp
  RUN_FAILED=""
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/aether-run.XXXXXXXX")
  trap "rm -rf '$tmp'" EXIT
  trap "rm -rf '$tmp'; exit 130" INT TERM
  printf '%s\n' "${files[@]}" | xargs -P "$j" -n 1 bash -c '
    tmp="$1"; f="$2"; b="${f##*/}"
    s=$SECONDS
    if bash "$f" > "$tmp/$b.log" 2>&1; then rc=0; else rc=1; fi
    printf "%s\n" "$rc" > "$tmp/$b.rc"
    if [ "$rc" -eq 0 ]; then
      printf "\033[32m  ✓ %s (%ss)\033[0m\n" "$b" "$((SECONDS - s))"
    else
      printf "\033[31m  ✗ %s (%ss)\033[0m\n" "$b" "$((SECONDS - s))"
    fi
  ' _ "$tmp"
  for ((i = 0; i < ${#files[@]}; i++)); do
    b=$(basename "${files[$i]}")
    rc=$(cat "$tmp/$b.rc" 2>/dev/null || echo 1)
    printf '\n\033[1m═══ %s ═══\033[0m\n' "${names[$i]}"
    cat "$tmp/$b.log"
    [ "$rc" = "0" ] || { failed=$((failed + 1)); RUN_FAILED="$RUN_FAILED $b"; }
  done
  rm -rf "$tmp"
}

cores=$(sysctl -n hw.ncpu 2>/dev/null || nproc 2>/dev/null || echo 4)
jobs=${AETHER_TEST_JOBS:-$cores}
case "$jobs" in (*[!0-9]*|"") jobs=$cores ;; esac
[ "$jobs" -ge 1 ] 2>/dev/null || jobs=1
if [ "$jobs" -gt "${#files[@]}" ]; then jobs=${#files[@]}; fi

# The repeat loop wraps the runners rather than living inside them: the cost
# is process spawns and the parallelism is per file, so a nested loop would
# change what run_parallel parallelises. FAILS collects one "run file" record
# per failed file per run; awk folds it into the intermittents summary.
FAILS=()
overall=0
for run in $(seq 1 "$repeat"); do
  [ "$repeat" -eq 1 ] || printf '\n\033[1m── run %d of %d ──\033[0m\n' "$run" "$repeat"
  failed=0
  if [ "$jobs" -eq 1 ]; then
    run_serial
  else
    run_parallel "$jobs"
  fi
  printf '\n'
  if [ "$failed" -eq 0 ]; then
    printf '\033[32mAll %d test file(s) passed.\033[0m\n' "${#files[@]}"
  else
    overall=1
    printf '\033[31m%d of %d test file(s) failed.\033[0m\n' "$failed" "${#files[@]}"
    for f in $RUN_FAILED; do FAILS+=("$run $f"); done
  fi
done

if [ "$repeat" -gt 1 ]; then
  printf '\n\033[1m── failures over %d runs ──\033[0m\n' "$repeat"
  if [ "${#FAILS[@]}" -eq 0 ]; then
    printf '\033[32mnone — every file passed every run\033[0m\n'
  else
    printf '%s\n' "${FAILS[@]}" | awk -v total="$repeat" '
      { if (!n[$2]++) order[++o] = $2; runs[$2] = runs[$2] ", " $1 }
      END {
        for (i = 1; i <= o; i++) {
          f = order[i]
          if (n[f] == total)
            printf "  %s failed on every run (%d of %d)\n", f, n[f], total
          else
            printf "  %s failed on run%s%s of %d\n", f, (n[f] > 1 ? "s " : " "), substr(runs[f], 3), total
        }
      }'
  fi
fi
exit "$overall"
