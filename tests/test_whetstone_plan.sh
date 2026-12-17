#!/usr/bin/env bash
# tests/test_whetstone_plan.sh — plans, their critiques, and the gate that reads them.
#
# Order matters. The fallback guard comes first, because the safety argument for all of
# this is "a project that has not recorded a plan behaves exactly as it did". Then the
# regression that started it: the gate could not see a plan written by plan mode.

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
. "$REPO/tests/lib.sh"

CLI="$REPO/bin/aether"
LIB="$REPO/hooks/aether-config.sh"
GATE="$REPO/plugins/whetstone/hooks/enforce-whetstone.sh"
POST="$REPO/plugins/whetstone/hooks/post-whetstone.sh"

TMPS=()
mk() { local d; d=$(mktemp -d); TMPS+=("$d"); printf '%s' "$d"; }
cleanup() { for d in "${TMPS[@]:-}"; do [ -n "$d" ] && rm -rf "$d"; done; }
trap cleanup EXIT

# A project with a git repo, since the commit gate needs one.
newproj() {
  local d; d=$(mk); mkdir -p "$d/src"
  ( cd "$d" && git init -q . && git config user.email t@t && git config user.name t )
  printf '%s' "$d"
}
# <home> <proj> <label> <payload>  → "exit<TAB>first line of output"
fire() {
  local h="$1" p="$2" payload="$3" out rc
  out=$( cd "$p" && printf '%s' "$payload" | env HOME="$h" bash "$GATE" 2>&1 ); rc=$?
  printf '%s\t%s' "$rc" "$(printf '%s' "$out" | head -1)"
}
record() { ( cd "$2" && printf '{"tool_name":"Write","tool_input":{"file_path":"%s"}}' "$3" \
             | env HOME="$1" bash "$POST" >/dev/null 2>&1 ); }
critique() {  # <plan file> [blockers]
  local f="$1" h; h=$( . "$LIB"; aether_plan_hash "$f" )
  printf '\n<!-- aether:critique sha=%s date=2026-07-30 blockers=%s -->\n' "$h" "${2:-0}" >> "$f"
  printf '## Critique\n\nNothing to flag.\n<!-- /aether:critique -->\n' >> "$f"
}
PUSH='{"tool_name":"Bash","tool_input":{"command":"git commit -m wip"}}'
EXITPM='{"tool_name":"ExitPlanMode","tool_input":{}}'

# ── 1. the fallback: a project that has recorded no plan is unaffected ───────
suite "a project with no recorded plan behaves as before"
H=$(mk); P=$(newproj); mkdir -p "$H/.aether" "$P/.claude/plans"
printf '# old plan\nbody\n' > "$P/.claude/plans/old.md"
r=$(fire "$H" "$P" "$PUSH")
assert_eq "1" "${r%%	*}" "an uncritiqued project plan still nudges at commit"

# The pre-1.4 arrangement: no in-plan marker, but a CRITIQUE.md newer than the plan.
mkdir -p "$P/.aether/out"; printf '# Critique\nfine\n' > "$P/.aether/out/CRITIQUE.md"
r=$(fire "$H" "$P" "$PUSH")
assert_eq "0" "${r%%	*}" "a project critiqued the old way is not told to do it again"

# ── 2. the regression: a plan written by plan mode ──────────────────────────
# The gate globbed ./.claude/plans/*.md, and plan mode writes to ~/.claude/plans/ —
# so it never saw the plan at all and judged whatever stale file was in the project.
suite "the gate sees a plan in the global plans directory"
H=$(mk); P=$(newproj); mkdir -p "$H/.claude/plans"
PLAN="$H/.claude/plans/feature.md"
printf '# A plan\n\nDo the thing.\n' > "$PLAN"
record "$H" "$P" "$PLAN"
assert_eq "$PLAN" "$( cd "$P" && env HOME="$H" bash "$CLI" plan path )" \
  "the recorded plan is the one plan mode wrote"
r=$(fire "$H" "$P" "$PUSH")
assert_eq "1" "${r%%	*}" "…and an uncritiqued one nudges at commit"
assert_contains "${r#*	}" "not been critiqued" "…saying so"

critique "$PLAN"
r=$(fire "$H" "$P" "$PUSH")
assert_eq "0" "${r%%	*}" "a critique inside the plan satisfies the gate"

# ── 3. content hashing, not mtime ───────────────────────────────────────────
suite "staleness is content, not timestamps"
touch "$PLAN"
r=$(fire "$H" "$P" "$PUSH")
assert_eq "0" "${r%%	*}" "touching the plan does not invalidate its critique"

printf '\n## A section added after the critique\n' >> "$PLAN"
r=$(fire "$H" "$P" "$PUSH")
assert_eq "1" "${r%%	*}" "appending to the plan does invalidate it"
assert_contains "${r#*	}" "changed after its last critique" "…and says why"

# Editing only the critique text must not invalidate the plan.
H2=$(mk); P2=$(newproj); mkdir -p "$H2/.claude/plans"
PL2="$H2/.claude/plans/x.md"; printf '# P\nbody\n' > "$PL2"; record "$H2" "$P2" "$PL2"
critique "$PL2"
( cd "$P2" && env HOME="$H2" bash -c ". '$LIB'; aether_plan_state '$PL2'" ) >/dev/null
printf 'a further remark inside the critique\n' >> "$PL2"   # still inside? no — after the close tag
assert_eq "stale" "$( . "$LIB"; aether_plan_state "$PL2" )" \
  "text after the closing tag counts as plan content"

# ── 4. per plan, not per project ────────────────────────────────────────────
# One CRITIQUE.md for a whole project meant critiquing plan A satisfied the gate for
# plan B. A critique that lives in its plan cannot do that.
suite "a critique covers one plan"
H=$(mk); P=$(newproj); mkdir -p "$H/.claude/plans"
A="$H/.claude/plans/a.md"; B="$H/.claude/plans/b.md"
printf '# A\nbody\n' > "$A"; printf '# B\nbody\n' > "$B"
record "$H" "$P" "$A"; critique "$A"
r=$(fire "$H" "$P" "$PUSH"); assert_eq "0" "${r%%	*}" "plan A critiqued → silent"
record "$H" "$P" "$B"
r=$(fire "$H" "$P" "$PUSH"); assert_eq "1" "${r%%	*}" "switching to uncritiqued plan B → nudges"

# ── 5. the source-write nudge fires once per plan version ───────────────────
# The old sentinel was one empty file per project, so after the first nudge this gate
# was decorative — silent for every later plan.
suite "the source-write nudge is per plan version"
H=$(mk); P=$(newproj); mkdir -p "$H/.claude/plans"
A="$H/.claude/plans/a.md"; printf '# A\nbody\n' > "$A"; record "$H" "$P" "$A"
W='{"tool_name":"Write","tool_input":{"file_path":"src/x.py"}}'
r=$(fire "$H" "$P" "$W"); assert_eq "1" "${r%%	*}" "the first source write nudges"
r=$(fire "$H" "$P" '{"tool_name":"Write","tool_input":{"file_path":"src/y.py"}}')
assert_eq "0" "${r%%	*}" "…and not again for the same plan"
B="$H/.claude/plans/b.md"; printf '# B\nbody\n' > "$B"; record "$H" "$P" "$B"
r=$(fire "$H" "$P" "$W"); assert_eq "1" "${r%%	*}" "…but does for a different uncritiqued plan"

# A non-source file never nudges.
r=$(fire "$H" "$P" '{"tool_name":"Write","tool_input":{"file_path":"README.md"}}')
assert_eq "0" "${r%%	*}" "a non-source write never nudges"

# ── 6. ExitPlanMode ─────────────────────────────────────────────────────────
# Returns 0 unconditionally. Whether Claude Code delivers PreToolUse for this tool, or
# what it does with a non-zero exit, could not be determined from outside — and a nudge
# that trapped you in plan mode while intercepting the calls the critique needs would
# be far worse than no nudge. So it prints and never gates.
suite "ExitPlanMode prints but never gates"
H=$(mk); P=$(newproj); mkdir -p "$H/.claude/plans"
A="$H/.claude/plans/a.md"; printf '# A\nbody\n' > "$A"; record "$H" "$P" "$A"
r=$(fire "$H" "$P" "$EXITPM")
assert_eq "0" "${r%%	*}" "exit 0 even when uncritiqued — it must never block plan mode"
assert_contains "${r#*	}" "no critique on record" "…while still saying so"
critique "$A"
r=$(fire "$H" "$P" "$EXITPM")
assert_eq "0	" "$r" "silent once the plan is critiqued"
[ -f "$P/.aether/out/.exitplanmode-seen" ] \
  && pass "the gate records having seen an ExitPlanMode payload" \
  || fail "the gate records having seen an ExitPlanMode payload"

# The other three gates receive this payload too, since the matcher is shared.
suite "the other gates stay silent on ExitPlanMode"
for g in cairn temper bonsai; do
  out=$( cd "$P" && printf '%s' "$EXITPM" \
         | env HOME="$H" bash "$REPO/plugins/$g/hooks/enforce-$g.sh" 2>&1 ); rc=$?
  if [ "$rc" -eq 0 ] && [ -z "$out" ]; then pass "$g is silent on ExitPlanMode"
  else fail "$g is silent on ExitPlanMode" "exit=$rc out=${out:0:60}"; fi
done

# The dispatcher must route the tool, not only the matcher admit it. Widening the
# matcher alone left the hook invoked and dispatching nothing — it looked wired up and
# was not.
suite "the dispatcher routes ExitPlanMode"
grep -q 'ExitPlanMode)' "$REPO/hooks/enforce-suite.sh" \
  && pass "enforce-suite.sh has an ExitPlanMode branch" \
  || fail "enforce-suite.sh has an ExitPlanMode branch" "matcher widened but nothing dispatched"
HD=$(mk); PD=$(newproj); mkdir -p "$HD/.claude/plans"
AD="$HD/.claude/plans/a.md"; printf '# A\nbody\n' > "$AD"; record "$HD" "$PD" "$AD"
mkdir -p "$PD/.aether/hooks/gates"
cp "$REPO/hooks/aether-config.sh" "$PD/.aether/hooks/"
cp "$GATE" "$PD/.aether/hooks/gates/enforce-whetstone.sh"
out=$( cd "$PD" && printf '%s' "$EXITPM" \
       | env HOME="$HD" AETHER_GATE_DIR="$PD/.aether/hooks/gates" \
         bash "$REPO/hooks/enforce-suite.sh" 2>&1 ); rc=$?
assert_eq "0" "$rc" "the suite hook exits 0 on ExitPlanMode"
assert_contains "$out" "no critique on record" "…and the nudge reaches the user through it"

# ── 7. the suite matcher is derived, not hardcoded ──────────────────────────
# It was a literal in _json_register_suite_hook, so widening a plugin's matcher in its
# manifest did nothing — suite_owned hooks are replaced by the suite hook.
suite "the suite matcher comes from the manifests"
m=$( AETHER_REPO="$REPO" bash -c ". '$LIB'; for _m in '$REPO/lib/'*.sh; do . \"\$_m\"; done; _suite_matcher" )
assert_eq "Bash|Write|Edit|MultiEdit|ExitPlanMode" "$m" "the union of every suite_owned matcher"
HM=$(mk)
env HOME="$HM" bash "$REPO/install.sh" --claude --global --no-bonsai >/dev/null 2>&1
got=$(python3 - "$HM" <<'PYEOF'
import json, sys
d = json.load(open(sys.argv[1] + "/.claude/settings.json"))
print(next((e["matcher"] for e in d["hooks"]["PreToolUse"]
            if any("enforce-suite" in h.get("command","") for h in e.get("hooks",[]))), ""))
PYEOF
)
assert_eq "$m" "$got" "…and that is what install registers"

# ── 8. malformed markers read as uncritiqued, never as passing ──────────────
suite "malformed critique markers"
D=$(mk)
printf '# P\nbody\n<!-- aether:critique date=x blockers=0 -->\nno sha\n<!-- /aether:critique -->\n' > "$D/nosha.md"
assert_eq "uncritiqued" "$( . "$LIB"; aether_plan_state "$D/nosha.md" )" "a marker with no sha= does not pass"
printf '# P\nbody\n' > "$D/two.md"; critique "$D/two.md"; critique "$D/two.md"
s=$( . "$LIB"; aether_plan_state "$D/two.md" )
case "$s" in critiqued|stale) pass "two markers resolve to a state, not a crash ($s)" ;;
             *) fail "two markers resolve to a state" "$s" ;; esac
printf '<!-- aether:critique sha=deadbeef -->\nonly a critique\n<!-- /aether:critique -->\n' > "$D/only.md"
s=$( . "$LIB"; aether_plan_state "$D/only.md" )
assert_eq "stale" "$s" "a file that is only a critique is stale, not current"
assert_eq "none" "$( . "$LIB"; aether_plan_state "$D/absent.md" )" "a missing file is 'none'"

# ── 9. fail-open, as every gate must ────────────────────────────────────────
# Exit 2 blocks the tool call, so a gate that dies on bad input locks the user out.
suite "fail-open"
H=$(mk); P=$(newproj)
for payload in 'not json' '' '{}' '{"tool_name":"Bash"}' \
    '{"tool_name":"Bash","tool_input":{"command":null}}' \
    '{"tool_name":"Write","tool_input":{"file_path":"src/日本.py"}}'; do
  err=$(mk)/err
  ( cd "$P" && printf '%s' "$payload" | env HOME="$H" bash "$GATE" >/dev/null 2>"$err" ); rc=$?
  if [ "$rc" = 2 ]; then fail "no payload exits 2" "payload: ${payload:0:40}"
  elif [ -s "$err" ]; then fail "no payload writes to stderr" "$(head -1 "$err")"
  fi
done
pass "6 hostile payloads: none exits 2, none writes to stderr"

# ── 10. aether plan status ──────────────────────────────────────────────────
suite "aether plan status"
H=$(mk); P=$(newproj)
out=$( cd "$P" && env HOME="$H" bash "$CLI" plan status )
assert_contains "$out" "no plan recorded" "says so when nothing is recorded"
mkdir -p "$H/.claude/plans"; A="$H/.claude/plans/a.md"; printf '# A\nbody\n' > "$A"
record "$H" "$P" "$A"
out=$( cd "$P" && env HOME="$H" bash "$CLI" plan status )
assert_contains "$out" "no critique on record" "reports uncritiqued"
assert_contains "$out" "not yet observed" "reports whether ExitPlanMode has ever fired"
critique "$A"
out=$( cd "$P" && env HOME="$H" bash "$CLI" plan status )
assert_contains "$out" "critiqued, and current" "reports critiqued"
printf '\nmore\n' >> "$A"
out=$( cd "$P" && env HOME="$H" bash "$CLI" plan status )
assert_contains "$out" "changed after its last critique" "reports stale"

# ── 11. the recorder ────────────────────────────────────────────────────────
suite "the recorder only records plans"
H=$(mk); P=$(newproj); mkdir -p "$H/.claude/plans" "$P/.claude/plans"
record "$H" "$P" "$H/.claude/plans/g.md"
[ -f "$P/.aether/out/.plan" ] && pass "a global plan is recorded" || fail "a global plan is recorded"
rm -f "$P/.aether/out/.plan"
record "$H" "$P" ".claude/plans/l.md"
[ -f "$P/.aether/out/.plan" ] && pass "a project plan is recorded" || fail "a project plan is recorded"
for path in "README.md" "src/x.py" ".claude/plans/CRITIQUE.md" ".claude/plans/TEMPER.md"; do
  rm -f "$P/.aether/out/.plan"; record "$H" "$P" "$path"
  [ -f "$P/.aether/out/.plan" ] && fail "$path is not recorded as a plan" \
                               || pass "$path is not recorded as a plan"
done
# It is project-relative, never global — the .nudged bug of v1.1.0.
[ -f "$H/.aether/out/.plan" ] && fail "the pointer never lands in HOME" \
                             || pass "the pointer never lands in HOME"
# The default directory is recorded too, and only plans.
for path in ".aether/plans/d.md" ".aether/plans/CRITIQUE.md" ".aether/plans/.hidden.md"; do
  rm -f "$P/.aether/out/.plan"; record "$H" "$P" "$path"
  case "$path" in
    .aether/plans/d.md) [ -f "$P/.aether/out/.plan" ] \
      && pass "$path is recorded" || fail "$path is recorded" ;;
    *) [ -f "$P/.aether/out/.plan" ] && fail "$path is not recorded as a plan" \
      || pass "$path is not recorded as a plan" ;;
  esac
done

# ── 12. .aether/plans/ is the default discovery location ───────────────────
# Agents without a plan mode (Vibe Code, Codex) have no .claude/plans/ to write,
# so discovery read "no plan recorded" everywhere aether was used without Claude
# Code. The default must also outrank a stale legacy directory when both exist,
# and never outrank the pointer.
suite "discovery: .aether/plans/ is the default"
H=$(mk); P=$(newproj)
mkdir -p "$P/.aether/plans"
# Explicit mtimes, not write order: on CI filesystems the two writes land in the
# same mtime tick and `ls -t` breaks the tie by name — one.md before two.md — so
# the "newest" assertion flipped. The suite avoids sleeps, so order is pinned
# with touch instead. one < two < CRITIQUE proves the generated file is skipped
# despite being the newest thing in the directory.
printf '# Default\nbody\n' > "$P/.aether/plans/one.md"
touch -t 202601010001 "$P/.aether/plans/one.md"
printf '# Default, newer\nbody\n' > "$P/.aether/plans/two.md"
touch -t 202601010002 "$P/.aether/plans/two.md"
printf '# Generated\n' > "$P/.aether/plans/CRITIQUE.md"
touch -t 202601010003 "$P/.aether/plans/CRITIQUE.md"
assert_eq ".aether/plans/two.md" "$( cd "$P" && env HOME="$H" bash "$CLI" plan path )" \
  "the newest plan in .aether/plans/ is found, generated files skipped"

# It outranks the legacy directory when both exist — by directory, not mtime:
# newer.md carries the newest timestamp of all and still loses.
mkdir -p "$P/.claude/plans"; printf '# Legacy\nbody\n' > "$P/.claude/plans/old.md"
touch -t 202601010004 "$P/.claude/plans/old.md"
printf '# Legacy, newest of all\nbody\n' > "$P/.claude/plans/newer.md"
touch -t 202601010005 "$P/.claude/plans/newer.md"
assert_eq ".aether/plans/two.md" "$( cd "$P" && env HOME="$H" bash "$CLI" plan path )" \
  ".aether/plans/ outranks a populated .claude/plans/"

# A project with only the legacy directory behaves as before.
H=$(mk); P=$(newproj); mkdir -p "$P/.claude/plans"
printf '# Legacy only\nbody\n' > "$P/.claude/plans/solo.md"
assert_eq ".claude/plans/solo.md" "$( cd "$P" && env HOME="$H" bash "$CLI" plan path )" \
  "the legacy directory is still read when it is all there is"

# The pointer outranks both directories, and a dangling pointer falls through.
H=$(mk); P=$(newproj); mkdir -p "$P/.aether/plans" "$P/.claude/plans"
printf '# Dir plan\nbody\n' > "$P/.aether/plans/dir.md"
printf '# Legacy\nbody\n' > "$P/.claude/plans/leg.md"
mkdir -p "$P/.aether/out"; printf '%s\n' "$P/.claude/plans/leg.md" > "$P/.aether/out/.plan"
assert_eq "$P/.claude/plans/leg.md" "$( cd "$P" && env HOME="$H" bash "$CLI" plan path )" \
  "the pointer outranks both directories"
printf '%s\n' "$P/gone.md" > "$P/.aether/out/.plan"
assert_eq ".aether/plans/dir.md" "$( cd "$P" && env HOME="$H" bash "$CLI" plan path )" \
  "a dangling pointer falls through to .aether/plans/"

# And the gate judges what discovery finds, end to end.
H=$(mk); P=$(newproj); mkdir -p "$P/.aether/plans"
printf '# A plan\n\nDo the thing.\n' > "$P/.aether/plans/feature.md"
r=$(fire "$H" "$P" "$PUSH")
assert_eq "1" "${r%%	*}" "an uncritiqued plan in .aether/plans/ nudges at commit"
critique "$P/.aether/plans/feature.md"
r=$(fire "$H" "$P" "$PUSH")
assert_eq "0" "${r%%	*}" "…and a critique inside it satisfies the gate"

# ── 13. the closing state ───────────────────────────────────────────────────
# A review whose plan-coverage pass found every section landed appends one line.
# It must not read as a plan edit, or the very review that closes a plan would
# flip it back to stale on the spot.
suite "the plan closing state"
D=$(mk)
printf '# P\nbody\n' > "$D/p.md"; critique "$D/p.md"
assert_eq "critiqued" "$( . "$LIB"; aether_plan_state "$D/p.md" )" "baseline: critiqued"
printf '<!-- aether:plan-state done date=2026-12-20T10:00Z -->\n' >> "$D/p.md"
assert_eq "critiqued" "$( . "$LIB"; aether_plan_state "$D/p.md" )" \
  "closing a plan does not reopen its critique"
assert_eq "2026-12-20T10:00Z" "$( . "$LIB"; aether_plan_done "$D/p.md" )" \
  "the closing date is read back"
printf '# P\nbody\n' > "$D/open.md"
assert_eq "" "$( . "$LIB"; aether_plan_done "$D/open.md" )" "an open plan has no closing date"
printf '<!-- aether:plan-state done -->\n' > "$D/nodate.md"
assert_eq "" "$( . "$LIB"; aether_plan_done "$D/nodate.md" )" \
  "a marker with no date reads as open"

# And status renders what the marker says — no line while the plan is open.
H=$(mk); P=$(newproj); mkdir -p "$H/.claude/plans"
A="$H/.claude/plans/closed.md"; printf '# A\nbody\n' > "$A"
record "$H" "$P" "$A"; critique "$A"
out=$( cd "$P" && env HOME="$H" bash "$CLI" plan status )
case "$out" in
  *"every section landed"*) fail "an open plan renders no closing line" "$out" ;;
  *) pass "an open plan renders no closing line" ;;
esac
printf '<!-- aether:plan-state done date=2026-12-20T10:00Z -->\n' >> "$A"
out=$( cd "$P" && env HOME="$H" bash "$CLI" plan status )
assert_contains "$out" "done — every section landed (2026-12-20T10:00Z)" \
  "plan status renders the plan done"

summary
