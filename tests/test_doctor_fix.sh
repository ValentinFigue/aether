#!/usr/bin/env bash
# tests/test_doctor_fix.sh — `aether doctor --fix`, the config-doctor half,
# and the backend equivalence across python3/node/jq. Split out of
# test_doctor.sh so the parallel runner is not walled by one long file; same
# assertions, regrouped. The fixtures live in tests/lib.sh.

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
. "$REPO/tests/lib.sh"

CLI="$REPO/bin/aether"

# The doctor reports on the current directory as well as HOME, so every run needs a
# neutral one — inside the repo it would see the repo's own .aether/.
NEUTRAL=$(mk)
dr() { local h="$1"; shift; ( cd "$NEUTRAL" && env HOME="$h" bash "$CLI" doctor "$@" 2>&1 ); }
at() { local h="$1"; shift; ( cd "$NEUTRAL" && env HOME="$h" bash "$CLI" "$@" 2>&1 ); }
fresh() { local h; h=$(mk); ( cd "$NEUTRAL" && env HOME="$h" bash "$CLI" install global --no-bonsai >/dev/null 2>&1 ); printf '%s' "$h"; }

# settings.json surgery, since every fixture needs some.
add_hook() {   # <home> <phase> <command>
  python3 - "$1" "$2" "$3" <<'PYEOF'
import json, sys
h, phase, cmd = sys.argv[1:4]
f = h + "/.claude/settings.json"
d = json.load(open(f))
d.setdefault("hooks", {}).setdefault(phase, []).append(
    {"matcher": "Bash", "hooks": [{"type": "command", "command": cmd}]})
json.dump(d, open(f, "w"), indent=2)
PYEOF
}

# ── --fix must be inert when there is nothing to fix ─────────────────────────
# It used to back up settings.json unconditionally, so every run left a new .bak.
suite "--fix changes nothing when there is nothing to fix"
H=$(fresh)
snap() { ( cd "$H" && find . | sort | while IFS= read -r f; do
  if [ -f "$f" ]; then printf '%s %s\n' "$( (md5 -q "$f" 2>/dev/null || md5sum "$f" | cut -d' ' -f1) )" "$f"
  else printf 'dir %s\n' "$f"; fi; done ); }
before=$(snap)
out=$(dr "$H" --fix)
assert_contains "$out" "nothing to fix" "it says there is nothing to do"
assert_eq "$before" "$(snap)" "the home directory is byte-identical, .bak included"

# ── `aether config doctor` still works, as the config half ──────────────────
# It shipped one release ago and is documented, so it must keep working — but as a
# call into the same implementation, not a second copy.
suite "config doctor is the config half"
H=$(fresh); PJ=$(mk); mkdir -p "$PJ/.aether"
printf '[temper]\nauto_nudge_line: 400\n' > "$PJ/.aether/config"
out=$( cd "$PJ" && env HOME="$H" bash "$CLI" config doctor 2>&1 )
assert_contains "$out" "unknown key" "config doctor still reports a typo"
case "$out" in
  *"suite hook"*|*"manifest entries"*) fail "config doctor does not check the install" "$out" ;;
  *) pass "config doctor does not check the install" ;;
esac
out=$( cd "$PJ" && env HOME="$H" bash "$CLI" doctor 2>&1 )
assert_contains "$out" "unknown key"        "doctor includes the config checks"
assert_contains "$out" "manifest entries"   "…and the install checks"
n=$(printf '%s' "$out" | grep -c 'unknown key' || true)
assert_eq "1" "$n" "the config check runs once, not once per half"

# ── all three JSON backends agree ────────────────────────────────────────────
suite "backend equivalence"
H=$(fresh)
mkdir -p "$H/.local/share/cairn"
add_hook "$H" PostToolUse "$H/.local/share/cairn/post-cairn.sh"
ref=""
for b in python3 node jq; do
  command -v "$b" >/dev/null 2>&1 || continue
  got=$( cd "$NEUTRAL" && env HOME="$H" AETHER_JSON_BACKEND="$b" bash "$CLI" doctor --install 2>&1 \
         | grep -cE '^  (✗|!)' || true )
  if [ -z "$ref" ]; then ref="$got"; pass "$b: $got finding(s)"
  else assert_eq "$ref" "$got" "$b reports the same count as python3"; fi
done

summary
