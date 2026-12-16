#!/usr/bin/env bash
# tests/test_config_layers.sh — layer precedence across the four config
# layers, dump invalidation, stderr discipline, the self-configuration
# suites, and the single-reader contract. Split out of
# test_config_migration.sh so the parallel runner is not walled by one long
# file; same assertions, regrouped. The fixtures live in tests/lib.sh.

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
. "$REPO/tests/lib.sh"

CLI="$REPO/bin/aether"
LIB="$REPO/hooks/aether-config.sh"

# ── layer precedence, all four layers ────────────────────────────────────────
# There used to be two resolvers — a cached one and an uncached one — each
# implementing precedence and the [project] trust gate separately. They are now
# one path over a dump of every layer, so this is what needs protecting: the
# order, and the fact that a duplicated key inside one file still takes the first
# occurrence, which is what `head -1` used to give.
suite "layer precedence"
HQ=$(mk); PQ=$(mk); mkdir -p "$HQ/.aether" "$HQ/.claude" "$PQ/.aether"
q() { ( cd "$PQ" && HOME="$HQ" bash -c ". '$LIB'; aether_cfg_get \"\$1\" \"\$2\"" _ "$1" "$2" ); }

printf 'severity: legacy-global\nauto_nudge_lines: 111\n' > "$HQ/.claude/temper.config"
assert_eq "legacy-global" "$(q temper severity)" "a pre-1.0 global file still resolves"

printf 'severity: legacy-project\n' > "$PQ/temper.config"
assert_eq "legacy-project" "$(q temper severity)" "…and a pre-1.0 project file beats it"

printf '[temper]\nseverity: global\n' > "$HQ/.aether/config"
assert_eq "global" "$(q temper severity)" "…and the new global file beats both"

printf '[temper]\nseverity: project\n' > "$PQ/.aether/config"
assert_eq "project" "$(q temper severity)" "…and the new project file wins outright"

assert_eq "111" "$(q temper auto_nudge_lines)" "a key only the pre-1.0 file sets still resolves"

printf '[temper]\ndiff: first\ndiff: second\n' > "$PQ/.aether/config"
assert_eq "first" "$(q temper diff)" "a duplicated key in one file takes the first occurrence"

# The dump is built once per process, so a write has to invalidate it or a caller
# that sets a key and reads it back in the same run sees the old value.
suite "a write invalidates the dump"
HR=$(mk); PR_=$(mk); mkdir -p "$HR/.aether" "$PR_/.aether"
printf '[temper]\nseverity: before\n' > "$PR_/.aether/config"
got=$( cd "$PR_" && env HOME="$HR" bash -c '
  . "'"$LIB"'"
  for _m in "'"$REPO"'/lib/"*.sh; do . "$_m"; done
  aether_cfg_resolve temper severity          # preloads
  _cfg_set .aether/config temper severity after
  aether_cfg_resolve temper severity
  printf "%s" "$AETHER_CFG_VALUE"' 2>/dev/null )
assert_eq "after" "$got" "a key set in-process reads back as the new value"

# ── nothing chatters on stderr ───────────────────────────────────────────────
# `_schema_all | awk '... exit'` closed the pipe mid-write, and bash on Linux
# reports the EPIPE as `printf: write error: Broken pipe`. The tests capture with
# 2>&1, so the message became part of the value and four assertions failed — on
# CI only, because macOS dies from SIGPIPE silently. Assert the absence directly
# rather than relying on a value comparison to notice it.
suite "no stray stderr"
HE=$(mk); PE=$(mk); mkdir -p "$HE/.aether" "$PE/.aether"
printf '[temper]\nauto_nudge_line: 400\nseverity: red\n\n[project]\ntest: true\n' > "$PE/.aether/config"
printf 'Some prose.\n' > "$PE/.aether/rules.md"
for c in "config show" "config show temper" "config show temper --raw" \
         "config get temper.auto_nudge_lines" "config explain temper.severity" \
         "config doctor" "config set temper.severity green" "config unset temper.severity" \
         "trust status" "rules" "status"; do
  # shellcheck disable=SC2086
  err=$( cd "$PE" && env HOME="$HE" bash "$CLI" $c 2>&1 >/dev/null )
  [ -z "$err" ] \
    && pass "aether $c writes nothing to stderr" \
    || fail "aether $c writes nothing to stderr" "$err"
done

# ── aether uses its own config ───────────────────────────────────────────────
# The suite shipped without one, so its own critics could not run its own tests —
# the tool did not eat its own dog food, and nothing noticed.
suite "aether configures itself"
[ -f "$REPO/.aether/config" ] \
  && pass "the repo has a .aether/config" \
  || fail "the repo has a .aether/config"
c=$(cat "$REPO/.aether/config" 2>/dev/null)
assert_contains "$c" "[project]"          "…with a [project] section"
assert_contains "$c" "bash tests/run.sh"  "…whose test command is the real one"
assert_contains "$c" "[git]"              "…and the git conventions in use"
[ -f "$REPO/.aether/rules.md" ] \
  && pass "the repo has a .aether/rules.md" \
  || fail "the repo has a .aether/rules.md"

# It has to be committed, or a colleague cloning the repo gets none of it.
( cd "$REPO" && git check-ignore -q .aether/config ) \
  && fail ".aether/config is not gitignored" "it is ignored, so it would never be shared" \
  || pass ".aether/config is not gitignored"
( cd "$REPO" && git check-ignore -q .aether/rules.md ) \
  && fail ".aether/rules.md is not gitignored" "it is ignored" \
  || pass ".aether/rules.md is not gitignored"
# …while the per-developer parts stay out.
for pd in .aether/out/x .aether/manifest .aether/hooks/x; do
  ( cd "$REPO" && git check-ignore -q "$pd" ) \
    && pass "$pd stays ignored" \
    || fail "$pd stays ignored" "it would be committed"
done

# Every command it names must be one the doctor can vouch for, and every key must
# be one a plugin declares — this file is the worked example in the README.
out=$( cd "$REPO" && env HOME="$HOME" bash "$CLI" config doctor 2>&1 )
case "$out" in
  *"unknown key"*) fail "the repo's own config has no unknown keys" "$out" ;;
  *) pass "the repo's own config has no unknown keys" ;;
esac

# ── one reader, not six ──────────────────────────────────────────────────────
# The gates and the CLI must not carry separate parsers again.
suite "single config reader"
for f in "$REPO/hooks/enforce-suite.sh" \
         "$REPO/plugins/temper/hooks/enforce-temper.sh"; do
  n=$(grep -c 'grep "\^\$key:"\|grep "\^enabled:"' "$f" 2>/dev/null || true)
  [ "$n" -eq 0 ] \
    && pass "$(basename "$f") has no parser of its own" \
    || fail "$(basename "$f") has no parser of its own" "$n hand-rolled read(s) remain"
done
grep -q 'aether_cfg_get' "$REPO/hooks/enforce-suite.sh" \
  && pass "the dispatcher reads config through the shared library" \
  || fail "the dispatcher reads config through the shared library"

# The library has to work with nothing else sourced — that is how a gate uses it.
out=$(bash -c ". '$LIB'; aether_cfg_get temper severity; printf 'ok'" 2>&1)
assert_contains "$out" "ok" "the library is sourceable on its own"

summary
