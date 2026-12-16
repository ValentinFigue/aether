#!/usr/bin/env bash
# tests/test_install_update.sh — the upgrade and dry-run paths: upgrade
# deregisters retired directories and prunes superseded commands, prune
# preserves user edits and is scope-limited, CLAUDE.md refresh, and the JSON
# backend equivalence across python3/node/jq. Split out of test_install.sh so
# the parallel runner is not walled by one long file; same assertions,
# regrouped.

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
. "$REPO/tests/lib.sh"

# ── --dry-run ────────────────────────────────────────────────────────────────
# A documented flag that has now regressed twice: once when the installers
# became wrappers, and once when the config seeding and migration were added.
# "Creates nothing" includes empty directories, since a stray .aether/ changes
# where output lands.
suite "--dry-run writes nothing"
HD=$(new_home)
mkdir -p "$HD/.claude"
printf 'auto_nudge_lines: 999\n' > "$HD/.claude/temper.config"   # something to migrate
snapshot() { ( cd "$HD" && find . | sort ); }
before=$(snapshot)
out=$(env HOME="$HD" bash "$REPO/install.sh" --claude --global --claude-md --dry-run 2>&1); e=$?
assert_exit 0 "$e" "--dry-run exits 0"
assert_contains "$out" "dry-run" "--dry-run says so"
assert_eq "$before" "$(snapshot)" "--dry-run creates no files and no directories"
# …and does not claim it did. "✓ hook registered" in a dry run is untrue, and the
# earlier dry-run bugs were the same failure one level down: doing the work.
case "$out" in
  *"✓"*) fail "--dry-run never prints a ✓" "output contains a completed-step mark" ;;
  *) pass "--dry-run never prints a ✓" ;;
esac
assert_contains "$out" "not applied" "--dry-run marks each step as not applied"
[ -f "$HD/.claude/temper.config" ] \
  && pass "--dry-run does not migrate the old config" \
  || fail "--dry-run does not migrate the old config"

# ── upgrading from the pre-1.0 layout ────────────────────────────────────────
# The old layout put the global hook in ~/.local/share/aether/. Moving it means
# settings.json has to stop pointing at the old path — in BOTH phases. The
# stale-hook cleanup only ever handled PreToolUse, so an upgrade left a
# PostToolUse entry aimed at a directory that no longer exists, which Claude Code
# would then try to run on every Bash, Write and Edit call.
suite "upgrade deregisters the retired hook directory"
for backend in python3 node jq; do
  command -v "$backend" >/dev/null 2>&1 || continue
  HL=$(new_home)
  mkdir -p "$HL/.claude" "$HL/.local/share/aether/gates" "$HL/.local/share/aether/plugin-hooks"
  printf 'exit 0\n' > "$HL/.local/share/aether/enforce-suite.sh"
  printf 'exit 0\n' > "$HL/.local/share/aether/plugin-hooks/post-cairn.sh"
  python3 - "$HL" <<'PYEOF'
import json, sys
h = sys.argv[1]
old = h + "/.local/share/aether"
json.dump({"hooks": {
    "PreToolUse":  [{"matcher": "Bash|Write|Edit|MultiEdit",
                     "hooks": [{"type": "command", "command": old + "/enforce-suite.sh"}]}],
    "PostToolUse": [{"matcher": "Bash|Write|Edit",
                     "hooks": [{"type": "command", "command": old + "/plugin-hooks/post-cairn.sh"}]}],
}}, open(h + "/.claude/settings.json", "w"), indent=2)
PYEOF
  env HOME="$HL" AETHER_JSON_BACKEND="$backend" bash "$REPO/install.sh" --claude --global --no-bonsai >/dev/null 2>&1
  dangling=$(python3 - "$HL" <<'PYEOF'
import json, os, sys
h = sys.argv[1]
d = json.load(open(h + "/.claude/settings.json"))
bad = [p + ":" + hk["command"]
       for p in ("PreToolUse", "PostToolUse")
       for e in d.get("hooks", {}).get(p, [])
       for hk in e.get("hooks", [])
       if not os.path.exists(hk["command"])]
print(" ".join(bad))
PYEOF
)
  [ -z "$dangling" ]     && pass "$backend: upgrade leaves no hook pointing at a missing script"     || fail "$backend: upgrade leaves no hook pointing at a missing script" "$dangling"
  [ -e "$HL/.local/share/aether" ]     && fail "$backend: the retired directory is gone"     || pass "$backend: the retired directory is gone"
  [ -f "$HL/.local/share/aether.bak/enforce-suite.sh" ]     && pass "$backend: …and backed up first"     || fail "$backend: …and backed up first"
done

suite "MCP tool-name spelling"
offenders=$(grep -rln 'mcp__bonsai_py__\|mcp__bonsai_ts__' "$REPO" 2>/dev/null \
  | grep -v '/\.git/' \
  | grep -vE '/(__pycache__|node_modules|\.venv|dist)/' \
  | grep -vE '/(tests|\.claude/plans|\.aether/out)/' \
  | grep -vE '/(install|uninstall)\.sh$' \
  | grep -vE '/bin/(bonsai|aether)$' \
  | grep -vE '/__main__\.py$' \
  | grep -vE '/CHANGELOG\.md$' \
  | grep -vE '/aether\.plugin$' || true)
if [ -z "$offenders" ]; then
  pass "no underscore MCP spellings outside cleanup paths"
else
  fail "no underscore MCP spellings outside cleanup paths" $offenders
fi

# A manifest may name the old spelling only under legacy_permissions, which is the
# declaration that it should be *removed*. Anywhere else in a manifest is a bug.
for m in "$REPO"/plugins/*/aether.plugin; do
  bad=$(grep -n 'mcp__bonsai_py__\|mcp__bonsai_ts__' "$m" 2>/dev/null | grep -vc '^[0-9]*:legacy_permissions:' || true)
  assert_eq "0" "$bad" "$(basename "$(dirname "$m")")/aether.plugin names the old spelling only as legacy_permissions"
done

# Files that legitimately mention the old spelling must only remove it, never add it.
for f in "$REPO/install.sh" "$REPO/plugins/bonsai/install.sh"; do
  adds=$(grep -n 'allow.append("mcp__bonsai_\|"mcp__bonsai_py__\*", "mcp__bonsai_ts__\*"\]' "$f" 2>/dev/null \
         | grep -v 'dead\|remove\|filter\|select' | wc -l | tr -d ' ')
  assert_eq "0" "$adds" "$(basename "$(dirname "$f")")/$(basename "$f") never writes the underscore spelling"
done

# ── upgrading from the pre-rename command names ──────────────────────────────
# The case that decides whether the rename is safe to ship. An orphaned command
# file is not inert: it stays in the palette and still runs the stale copy.
suite "upgrade prunes superseded commands"
HU=$(new_home)
mkdir -p "$HU/.claude/commands"
OLD_NAMES="autocritic.md temper.md cairn-commit.md cairn-pr.md cairn-changelog.md cairn-summary.md"
for c in $OLD_NAMES; do printf 'stale copy of %s\n' "$c" > "$HU/.claude/commands/$c"; done
# A 0.1.0 manifest has no commands= line, so the installer must fall back to the
# known pre-rename set rather than finding nothing to prune.
mkdir -p "$HU/.aether"
printf 'version=0.1.0\nscope=global\n' > "$HU/.aether/manifest"

env HOME="$HU" bash "$REPO/install.sh" --claude --global --no-bonsai >"$HU/out.log" 2>&1
e=$?
assert_exit 0 "$e" "upgrade over a 0.1.0 install exits 0"
for c in $OLD_NAMES; do
  [ -f "$HU/.claude/commands/$c" ] && fail "pruned $c" || pass "pruned $c"
done
for c in critique-plan.md critique-diff.md draft-commit.md; do
  [ -f "$HU/.claude/commands/$c" ] && pass "installed $c" || fail "installed $c"
done
assert_contains "$(cat "$HU/.aether/manifest")" "commands=" \
  "the manifest now records what it shipped"

# A hand-edited command must not vanish silently.
suite "prune preserves user edits"
HE=$(new_home)
mkdir -p "$HE/.claude/commands"
printf 'MY OWN HEAVILY EDITED VERSION\n' > "$HE/.claude/commands/cairn-commit.md"
cp "$REPO/plugins/cairn/.claude/commands/draft-pr.md" "$HE/.claude/commands/cairn-pr.md" 2>/dev/null || true
mkdir -p "$HE/.aether"
printf 'version=0.1.0\nscope=global\n' > "$HE/.aether/manifest"
env HOME="$HE" bash "$REPO/install.sh" --claude --global --no-bonsai >/dev/null 2>&1
[ -f "$HE/.claude/commands/cairn-commit.md.bak" ] \
  && pass "an edited command is backed up before removal" \
  || fail "an edited command is backed up before removal"
assert_contains "$(cat "$HE/.claude/commands/cairn-commit.md.bak" 2>/dev/null)" \
  "MY OWN HEAVILY EDITED" "the backup holds the user's content"

# ── a global install must not touch the current project ──────────────────────
# The prune loops over $COMMANDS_DIR only. Sweeping both scopes would mean
# installing globally from inside some unrelated repo deletes that repo's
# commands.
suite "prune is scope-limited"
HS=$(new_home)
PROJ_S=$(mktemp -d)
mkdir -p "$PROJ_S/.claude/commands"
printf 'a project-local command\n' > "$PROJ_S/.claude/commands/cairn-commit.md"
cd "$PROJ_S" || exit 1
env HOME="$HS" bash "$REPO/install.sh" --claude --global --no-bonsai >/dev/null 2>&1
[ -f "$PROJ_S/.claude/commands/cairn-commit.md" ] \
  && pass "a --global install leaves the project's commands alone" \
  || fail "a --global install leaves the project's commands alone"
cd "$REPO" || exit 1
rm -rf "$PROJ_S"

# ── CLAUDE.md is refreshed, not skipped ──────────────────────────────────────
# Skipping froze the injected rules at whatever version wrote them first, so the
# block would keep naming commands the rename deleted.
suite "CLAUDE.md refresh"
HC=$(new_home)
mkdir -p "$HC/.claude"
printf 'my own notes\n\n<!-- aether:start -->\nRun /autocritic and /cairn-commit.\n<!-- aether:end -->\n' \
  > "$HC/.claude/CLAUDE.md"
env HOME="$HC" bash "$REPO/install.sh" --claude --global --claude-md --no-bonsai >/dev/null 2>&1
C="$HC/.claude/CLAUDE.md"
assert_contains "$(cat "$C")" "/critique-plan" "the block is refreshed to the new names"
case "$(cat "$C")" in
  *"/autocritic"*) fail "the stale block is gone" "still names /autocritic" ;;
  *) pass "the stale block is gone" ;;
esac
n=$(grep -c '<!-- aether:start -->' "$C")
assert_eq "1" "$n" "refresh leaves exactly one aether block"
assert_contains "$(cat "$C")" "my own notes" "content outside the sentinels is preserved"
[ -f "$C.bak" ] && pass "CLAUDE.md is backed up before refresh" || fail "CLAUDE.md is backed up before refresh"

# ── JSON backend equivalence ─────────────────────────────────────────────────
# install.sh rewrites settings.json with python3, node or jq, whichever is
# present. python3 always wins in practice, so the other two branches would
# never run on a developer machine — AETHER_JSON_BACKEND pins each one so all
# three are exercised and compared. Seeded with hooks and permissions that must
# be migrated, so the comparison covers removal as well as insertion.
suite "JSON backend equivalence"
SEED='{
  "hooks": {
    "PreToolUse": [
      {"matcher": "Bash", "hooks": [{"type": "command", "command": "/old/enforce-cairn.sh"}]},
      {"matcher": "Other", "hooks": [{"type": "command", "command": "/keep/me.sh"}]}
    ],
    "PostToolUse": [
      {"matcher": "Bash|Write|Edit", "hooks": [{"type": "command", "command": "/old/post-cairn.sh"}]}
    ]
  },
  "permissions": {"allow": ["Bash", "mcp__bonsai_py__*", "SomethingElse"]}
}'

RESULTS=()
for backend in python3 node jq; do
  if ! command -v "$backend" >/dev/null 2>&1; then
    pass "$backend not installed — branch skipped"
    continue
  fi
  HB=$(new_home)
  mkdir -p "$HB/.claude"
  printf '%s\n' "$SEED" > "$HB/.claude/settings.json"
  env HOME="$HB" AETHER_JSON_BACKEND="$backend" \
    bash "$REPO/install.sh" --claude --global --no-bonsai >"$HB/out.log" 2>&1
  e=$?
  assert_exit 0 "$e" "install succeeds with the $backend backend"
  # Normalise: hook paths embed the throwaway HOME.
  norm=$(python3 -c '
import json, sys
s = json.load(open(sys.argv[1]))
print(json.dumps(s, indent=2, sort_keys=True).replace(sys.argv[2], "<HOME>"))
' "$HB/.claude/settings.json" "$HB" 2>/dev/null)
  RESULTS+=("$backend:$norm")
done

if [ "${#RESULTS[@]}" -ge 2 ]; then
  first_name="${RESULTS[0]%%:*}"; first_val="${RESULTS[0]#*:}"
  for r in "${RESULTS[@]:1}"; do
    name="${r%%:*}"; val="${r#*:}"
    if [ "$first_val" = "$val" ]; then
      pass "$name backend produces the same settings.json as $first_name"
    else
      fail "$name backend produces the same settings.json as $first_name" \
        "$(diff <(printf '%s' "$first_val") <(printf '%s' "$val") | head -12)"
    fi
  done
  # And the shared result must actually be correct, not merely consistent.
  assert_contains "$first_val" "enforce-suite.sh"  "all backends register the suite hook"
  assert_contains "$first_val" "post-cairn.sh"     "all backends preserve the PostToolUse hook"
  assert_contains "$first_val" "\"Bash\"" "all backends write the base permissions"
  assert_contains "$first_val" "/keep/me.sh"       "all backends leave unrelated hooks alone"
  case "$first_val" in
    *enforce-cairn*) fail "all backends strip the superseded PreToolUse hook" ;;
    *) pass "all backends strip the superseded PreToolUse hook" ;;
  esac
  case "$first_val" in
    *mcp__bonsai_py__*) fail "all backends drop the underscore permission" ;;
    *) pass "all backends drop the underscore permission" ;;
  esac
fi

summary
