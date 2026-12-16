#!/usr/bin/env bash
# tests/test_doctor.sh — `aether doctor` against the states of real bugs from
# v1.1.0: missing scripts, duplicate hooks, unregistered MCP servers, a moved
# clone, stale palette entries, the pre-1.0 layout, failing gates, missing
# permissions, trust. The --fix and backend-equivalence suites live in
# test_doctor_fix.sh. Every check here is tested against the state of an
# actual bug, not a synthetic stand-in: the point of the command is that all
# of those states were invisible.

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
hook_paths() {  # <home> — one per line, prefixed OK/GONE
  python3 - "$1" <<'PYEOF'
import json, os, sys
d = json.load(open(sys.argv[1] + "/.claude/settings.json"))
for p in ("PreToolUse", "PostToolUse"):
    for e in d.get("hooks", {}).get(p, []):
        for h in e.get("hooks", []):
            c = h.get("command", "")
            print(("OK " if os.path.exists(c) else "GONE") + " " + c)
PYEOF
}

# ── the baseline that stops this becoming noise ───────────────────────────────
suite "a clean install reports nothing"
H=$(fresh)
out=$(dr "$H"); e=$?
assert_exit 0 "$e" "doctor exits 0 on a clean install"
assert_contains "$out" "No problems found." "…and says so"
case "$out" in *"✗"*) fail "no ✗ on a clean install" "$out" ;; *) pass "no ✗ on a clean install" ;; esac
case "$out" in *"!"*) fail "no ! on a clean install" "$out" ;; *) pass "no ! on a clean install" ;; esac

# ── the upgrade bug: a hook registered at a path that no longer exists ────────
# The stale-hook cleanup only ever handled PreToolUse, so upgrading left a
# PostToolUse entry aimed at ~/.local/share/aether/ and Claude Code tried to run a
# deleted script on every Bash, Write and Edit.
suite "a hook whose script is gone"
H=$(fresh)
mkdir -p "$H/.local/share/cairn"
printf 'exit 0\n' > "$H/.local/share/cairn/post-cairn.sh"
add_hook "$H" PostToolUse "$H/.local/share/cairn/post-cairn.sh"
rm "$H/.local/share/cairn/post-cairn.sh"
out=$(dr "$H" --install); e=$?
assert_exit 1 "$e" "doctor exits 1 when something is wrong"
assert_contains "$out" "is registered but does not exist" "the dangling hook is reported"
assert_contains "$out" "every matching tool call" "…with why it matters"

# The same fixture is a duplicate too, which is how it looked in the wild.
assert_contains "$out" "registered more than once" "…and the duplicate is reported"

out=$(dr "$H" --fix)
assert_contains "$out" "deregistered" "--fix deregisters it"
out=$(dr "$H" --install); e=$?
assert_exit 0 "$e" "the re-run is clean"
assert_eq "1" "$(hook_paths "$H" | grep -c 'post-cairn.sh')" "post-cairn.sh is registered exactly once"
assert_eq "0" "$(hook_paths "$H" | grep -c '^GONE')" "no hook points at a missing file"

# ── the duplicate where BOTH files exist ─────────────────────────────────────
# cairn used to install standalone into ~/.local/share/cairn/, so a machine that
# had done that ran post-cairn.sh twice — both copies present, both firing.
suite "a duplicate where both files exist"
H=$(fresh)
mkdir -p "$H/.local/share/cairn"
printf 'exit 0\n' > "$H/.local/share/cairn/post-cairn.sh"; chmod +x "$H/.local/share/cairn/post-cairn.sh"
add_hook "$H" PostToolUse "$H/.local/share/cairn/post-cairn.sh"
out=$(dr "$H" --install)
assert_contains "$out" "registered more than once" "the duplicate is reported"
out=$(dr "$H" --fix)
assert_contains "$out" "deregistered the duplicate" "--fix drops one of them"
assert_eq "1" "$(hook_paths "$H" | grep -c 'post-cairn.sh')" "one registration survives"
# The one under <root>/hooks/ is the one the engine installed, so it is the keeper.
hook_paths "$H" | grep -q "$H/.aether/hooks/plugin-hooks/post-cairn.sh" \
  && pass "--fix keeps the copy the engine installed" \
  || fail "--fix keeps the copy the engine installed" "$(hook_paths "$H")"

# ── the engine registering no MCP servers at all ─────────────────────────────
# `python3 -` reads its program from stdin, so the heredoc claimed stdin and the
# server spec never arrived: {"mcpServers": {}} and a green tick.
suite "MCP servers declared but not registered"
H=$(fresh)
sed 's/^plugins=.*/plugins=bonsai cairn temper whetstone/' "$H/.aether/manifest" > "$H/.aether/manifest.new"
mv "$H/.aether/manifest.new" "$H/.aether/manifest"
printf '{\n  "mcpServers": {}\n}\n' > "$H/.claude.json"
out=$(dr "$H" --install)
assert_contains "$out" "bonsai-py is not registered" "an unregistered server is reported"
assert_contains "$out" "bonsai-ts is not registered" "…both of them"
assert_contains "$out" "but bonsai is installed"     "…and why that is wrong"

# A server registered with an empty command is worse than none — Claude Code
# would try to launch it.
H=$(fresh)
sed 's/^plugins=.*/plugins=bonsai cairn temper whetstone/' "$H/.aether/manifest" > "$H/.aether/manifest.new"
mv "$H/.aether/manifest.new" "$H/.aether/manifest"
printf '{"mcpServers":{"bonsai-py":{"type":"stdio","command":"","args":[]},"bonsai-ts":{"type":"stdio","command":"","args":[]}}}\n' > "$H/.claude.json"
assert_contains "$(dr "$H" --install)" "empty command" "an empty command is reported"


summary
