#!/usr/bin/env bash
# tests/test_doctor_state.sh — the doctor against install drift: a moved
# clone, stale palette entries, the pre-1.0 layout, a gate that fails to
# parse, missing permissions, and the trust list. Split out of
# test_doctor.sh so the parallel runner is not walled by one long file;
# same assertions, regrouped. The fixtures live in tests/lib.sh.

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

# ── a moved clone ────────────────────────────────────────────────────────────
# bonsai's MCP servers reference the clone by absolute path, and `aether update`
# re-runs from it, so a moved clone breaks both — silently.
suite "a moved clone"
H=$(fresh)
sed 's|^repo=.*|repo=/nonexistent/aether-clone|' "$H/.aether/manifest" > "$H/.aether/manifest.new"
mv "$H/.aether/manifest.new" "$H/.aether/manifest"
out=$(dr "$H" --install); e=$?
assert_exit 1 "$e" "a missing clone is a problem, not a warning"
assert_contains "$out" "the recorded clone is gone" "the missing clone is reported"
assert_contains "$out" "aether update needs it"     "…with what it breaks"

# ── a command from before the rename, still in the palette ───────────────────
suite "a stale command still in the palette"
H=$(fresh)
printf 'stale\n' > "$H/.claude/commands/autocritic.md"
printf 'stale\n' > "$H/.claude/commands/cairn-commit.md"
out=$(dr "$H" --install)
assert_contains "$out" "still in the palette" "stale commands are reported"
assert_contains "$out" "autocritic.md"        "…by name"

# ── a machine that never migrated ────────────────────────────────────────────
suite "the pre-1.0 layout still on disk"
H=$(fresh)
mkdir -p "$H/.local/share/aether"
printf 'auto_nudge_lines: 400\n' > "$H/.claude/temper.config"
out=$(dr "$H" --install)
assert_contains "$out" "pre-1.0 layout is still on disk" "leftovers are reported"
assert_contains "$out" "aether migrate"                  "…pointing at the fix"

# ── a gate that does not parse ───────────────────────────────────────────────
# A corrupt gate is silently skipped by the dispatcher, by design — the
# alternative locks the user out of every tool call. So something has to say so.
suite "a gate that fails to parse"
H=$(fresh)
printf 'gate_cairn() { if [ \n' > "$H/.aether/hooks/gates/enforce-cairn.sh"
out=$(dr "$H" --install)
assert_contains "$out" "fail to parse" "the broken gate is reported"
assert_contains "$out" "enforce-cairn.sh" "…by name"

# ── permissions ──────────────────────────────────────────────────────────────
suite "permissions missing from settings.json"
H=$(fresh)
python3 - "$H" <<'PYEOF'
import json, sys
f = sys.argv[1] + "/.claude/settings.json"
d = json.load(open(f))
d.setdefault("permissions", {})["allow"] = ["Read"]
json.dump(d, open(f, "w"), indent=2)
PYEOF
out=$(dr "$H" --install)
assert_contains "$out" "permissions missing" "missing permissions are reported"
assert_contains "$out" "Bash" "…naming which"

# ── trust ────────────────────────────────────────────────────────────────────
# Entries accumulated for every project ever trusted and nothing pruned them, so a
# path deleted months ago still granted consent if a directory reappeared there.
suite "trust list and prune"
H=$(fresh)
P1=$(mk); P2=$(mk); P3=$(mk)
for d in "$P1" "$P2" "$P3"; do
  mkdir -p "$d/.aether"; printf '[project]\ntest: echo hi\n' > "$d/.aether/config"
  ( cd "$d" && env HOME="$H" bash "$CLI" trust >/dev/null 2>&1 )
done
printf 'lint: edited by hand\n' >> "$P2/.aether/config"     # → changed
rm -rf "$P3"                                                # → dead

out=$(at "$H" trust list)
assert_contains "$out" "ok " "trust list shows an unchanged project"
assert_contains "$out" "changed" "…one edited since"
assert_contains "$out" "dead"    "…and one whose directory is gone"

out=$(dr "$H" --config)
assert_contains "$out" "no longer exists" "doctor reports the dead entry"
assert_contains "$out" "aether trust prune" "…with the fix"
assert_contains "$out" "edited since being trusted" "…and the changed one separately"

out=$(at "$H" trust prune)
assert_contains "$out" "removed 1" "prune removes exactly the dead one"
out=$(at "$H" trust list)
case "$out" in *dead*) fail "the dead entry is gone" "$out" ;; *) pass "the dead entry is gone" ;; esac
assert_contains "$out" "$P1" "the unchanged project survives"
assert_contains "$out" "$P2" "…and so does the edited one"
# Trust still functions after pruning.
assert_eq "echo hi" "$( cd "$P1" && env HOME="$H" bash "$CLI" config get project.test )" \
  "a surviving entry still grants trust"

out=$(at "$H" trust prune)
assert_contains "$out" "nothing to prune" "pruning twice is a no-op"


summary
