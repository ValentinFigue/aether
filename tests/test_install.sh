#!/usr/bin/env bash
# tests/test_install.sh — the root installer.
#
# Every case runs against a throwaway HOME passed via `env` for that one
# command. Never `export HOME` here: it would silently redirect the rest of the
# suite, and anything else reading ~/.claude, at the real home directory.
#
# bonsai is excluded from most cases (--no-bonsai) because its uv/npm build
# takes minutes; its skip path is covered separately at the end.

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
. "$REPO/tests/lib.sh"

# The upgrade paths live in test_install_update.sh, the engine mechanics in
# test_install_mechanics.sh and the command-file prose contracts in
# test_install_commands.sh — the split exists so the parallel runner is not
# walled by one long file. The shared fixtures live in tests/lib.sh.

# ── a clean global install ───────────────────────────────────────────────────
suite "global install"
H=$(new_home)
if env HOME="$H" bash "$REPO/install.sh" --claude --global --claude-md --no-bonsai >"$H/out.log" 2>&1; then
  pass "install exits 0"
else
  fail "install exits 0" "$(tail -5 "$H/out.log")"
fi

for c in draft-commit.md draft-pr.md draft-changelog.md draft-summary.md critique-diff.md critique-plan.md; do
  [ -f "$H/.claude/commands/$c" ] && pass "command installed: $c" || fail "command installed: $c"
done
# None of the pre-1.0.0 names may appear on a fresh install.
for c in autocritic.md temper.md cairn-commit.md cairn-pr.md cairn-changelog.md cairn-summary.md; do
  [ -f "$H/.claude/commands/$c" ] && fail "old command absent: $c" || pass "old command absent: $c"
done

[ -x "$H/.aether/hooks/enforce-suite.sh" ] \
  && pass "enforce-suite.sh installed and executable" \
  || fail "enforce-suite.sh installed and executable"

for g in cairn whetstone temper; do
  [ -f "$H/.aether/hooks/gates/enforce-$g.sh" ] \
    && pass "gate installed: enforce-$g.sh" || fail "gate installed: enforce-$g.sh"
done
# bonsai was skipped, so its gate must not be there — the suite should never
# advise MCP tools the user has not installed.
[ -f "$H/.aether/hooks/gates/enforce-bonsai.sh" ] \
  && fail "no bonsai gate when bonsai is skipped" \
  || pass "no bonsai gate when bonsai is skipped"

[ -x "$H/.local/bin/aether" ] && pass "aether CLI installed" || fail "aether CLI installed"
[ -f "$H/.aether/lib/engine.sh" ] \
  && pass "lib modules installed beside the config reader" \
  || fail "lib modules installed beside the config reader"

# ── hook wiring ──────────────────────────────────────────────────────────────
suite "hook wiring"
S="$H/.claude/settings.json"
pre=$(jsonq "$S" '
import json,sys
s=json.load(open(sys.argv[1]))
print("\n".join(h.get("command","") for e in s.get("hooks",{}).get("PreToolUse",[]) for h in e.get("hooks",[])))')
n=$(printf '%s' "$pre" | grep -c 'enforce-suite.sh' || true)
assert_eq "1" "$n" "exactly one enforce-suite.sh PreToolUse hook"
for dead in enforce-cairn enforce-temper enforce-whetstone enforce-bonsai; do
  case "$pre" in
    *"$dead"*) fail "no leftover $dead PreToolUse hook" ;;
    *) pass "no leftover $dead PreToolUse hook" ;;
  esac
done

post=$(jsonq "$S" '
import json,sys
s=json.load(open(sys.argv[1]))
print("\n".join(h.get("command","") for e in s.get("hooks",{}).get("PostToolUse",[]) for h in e.get("hooks",[])))')
assert_contains "$post" "post-cairn.sh" "post-cairn.sh PostToolUse hook survives the install"

# ── permissions ──────────────────────────────────────────────────────────────
suite "permissions"
allow=$(jsonq "$S" '
import json,sys
print(" ".join(json.load(open(sys.argv[1])).get("permissions",{}).get("allow",[])))')
# Permissions come from the manifests of the plugins that actually installed.
# This run used --no-bonsai, so bonsai's MCP permissions must be absent — the
# old installer granted them unconditionally, for a plugin that was not there.
case "$allow" in
  *mcp__bonsai-py__*) fail "no MCP permission when bonsai is skipped" "granted anyway: $allow" ;;
  *) pass "no MCP permission when bonsai is skipped" ;;
esac
case "$allow" in
  *mcp__bonsai_py__*) fail "underscore MCP permission is not written" "found in: $allow" ;;
  *) pass "underscore MCP permission is not written" ;;
esac

# ── CLAUDE.md ────────────────────────────────────────────────────────────────
suite "CLAUDE.md"
C="$H/.claude/CLAUDE.md"
n=$(grep -c '<!-- aether:start -->' "$C" 2>/dev/null || true)
assert_eq "1" "$n" "exactly one aether block"
for m in cairn temper whetstone bonsai; do
  n=$(grep -c "<!-- ${m}:start -->" "$C" 2>/dev/null || true)
  assert_eq "0" "$n" "no standalone $m block (superseded by the aether block)"
done

# ── manifest ─────────────────────────────────────────────────────────────────
suite "manifest"
M="$H/.aether/manifest"
assert_contains "$(cat "$M")" "version=$VER" "manifest records the version"
assert_contains "$(cat "$M")" "repo=$REPO"    "manifest records the clone path"
assert_contains "$(cat "$M")" "gates="        "manifest records the gates directory"

# ── backups ──────────────────────────────────────────────────────────────────
suite "backups"
[ -f "$S.bak" ] && pass "settings.json.bak written before mutation" \
                || fail "settings.json.bak written before mutation"

# ── idempotence ──────────────────────────────────────────────────────────────
suite "idempotence"
env HOME="$H" bash "$REPO/install.sh" --claude --global --claude-md --no-bonsai >"$H/out2.log" 2>&1
e=$?
assert_exit 0 "$e" "second install exits 0"
pre=$(jsonq "$S" '
import json,sys
s=json.load(open(sys.argv[1]))
print("\n".join(h.get("command","") for e in s.get("hooks",{}).get("PreToolUse",[]) for h in e.get("hooks",[])))')
n=$(printf '%s' "$pre" | grep -c 'enforce-suite.sh' || true)
assert_eq "1" "$n" "still exactly one enforce-suite.sh hook after re-install"
n=$(grep -c '<!-- aether:start -->' "$C" 2>/dev/null || true)
assert_eq "1" "$n" "still exactly one aether CLAUDE.md block after re-install"
allow=$(jsonq "$S" '
import json,sys
print(" ".join(json.load(open(sys.argv[1])).get("permissions",{}).get("allow",[])))')
n=$(printf '%s' "$allow" | tr ' ' '\n' | grep -c '^Bash$' || true)
assert_eq "1" "$n" "permissions are not duplicated on re-install"

# ── migration from a pre-suite install ───────────────────────────────────────
# A machine upgrading from standalone plugins carries per-plugin PreToolUse
# hooks (superseded) and PostToolUse hooks (still needed).
suite "migration from standalone plugins"
H2=$(new_home)
mkdir -p "$H2/.claude"
cat > "$H2/.claude/settings.json" <<'JSON'
{
  "hooks": {
    "PreToolUse": [
      {"matcher": "Bash", "hooks": [{"type": "command", "command": "/old/enforce-cairn.sh"}]},
      {"matcher": "Bash", "hooks": [{"type": "command", "command": "/old/enforce-temper.sh"}]}
    ],
    "PostToolUse": [
      {"matcher": "Bash|Write|Edit", "hooks": [{"type": "command", "command": "/old/post-cairn.sh"}]},
      {"matcher": "Write|Edit|MultiEdit", "hooks": [{"type": "command", "command": "/old/post-bonsai.sh"}]}
    ]
  },
  "permissions": {"allow": ["Bash", "mcp__bonsai_py__*"]}
}
JSON
env HOME="$H2" bash "$REPO/install.sh" --claude --global --no-bonsai >"$H2/out.log" 2>&1
S2="$H2/.claude/settings.json"
pre=$(jsonq "$S2" '
import json,sys
s=json.load(open(sys.argv[1]))
print("\n".join(h.get("command","") for e in s.get("hooks",{}).get("PreToolUse",[]) for h in e.get("hooks",[])))')
case "$pre" in
  *enforce-cairn*|*enforce-temper*) fail "old per-plugin PreToolUse hooks removed" "still present: $pre" ;;
  *) pass "old per-plugin PreToolUse hooks removed" ;;
esac
post=$(jsonq "$S2" '
import json,sys
s=json.load(open(sys.argv[1]))
print("\n".join(h.get("command","") for e in s.get("hooks",{}).get("PostToolUse",[]) for h in e.get("hooks",[])))')
assert_contains "$post" "post-cairn.sh"  "existing post-cairn hook is preserved"
assert_contains "$post" "post-bonsai.sh" "existing post-bonsai hook is preserved"
allow=$(jsonq "$S2" '
import json,sys
print(" ".join(json.load(open(sys.argv[1])).get("permissions",{}).get("allow",[])))')
case "$allow" in
  *mcp__bonsai_py__*) fail "stale underscore permission is cleaned up" "still present: $allow" ;;
  *) pass "stale underscore permission is cleaned up" ;;
esac

# ── failure is reported, not swallowed ───────────────────────────────────────
# Installs used to print a green tick unconditionally, so a total failure still
# looked like success.
suite "failure reporting"
H3=$(new_home)
# The clone is shared read-only state for every parallel test file, so the
# missing-asset case is built on a throwaway copy of it. The window while
# cairn's CLI is absent spans a whole install, and a parallel file copying the
# same source in that window fails with the same missing-asset error — which
# is how `aether status` tests elsewhere flaked on "2 gates installed".
T3=$(mktemp -d); FAKE_HOMES+=("$T3")
cp -R "$REPO/bin" "$REPO/hooks" "$REPO/lib" "$REPO/plugins" "$REPO/templates" "$T3/"
cp "$REPO/install.sh" "$T3/"
mv "$T3/plugins/cairn/bin/cairn" "$T3/plugins/cairn/bin/cairn.bak"
env HOME="$H3" bash "$T3/install.sh" --claude --global --no-bonsai >"$H3/out.log" 2>&1
e=$?
assert_exit 1 "$e" "install exits non-zero when a plugin fails"
assert_contains "$(cat "$H3/out.log")" "✗ cairn" "the failing plugin is named"

# ── bonsai prerequisite handling ─────────────────────────────────────────────
suite "bonsai prerequisites"
H4=$(new_home)
# A PATH without uv/node/npm must skip bonsai with instructions, not fail.
env HOME="$H4" PATH="/usr/bin:/bin" bash "$REPO/install.sh" --claude --global >"$H4/out.log" 2>&1
e=$?
assert_exit 0 "$e" "missing uv/node/npm skips bonsai without failing the suite"
assert_contains "$(cat "$H4/out.log")" "bonsai: skipped" "the skip is reported"
assert_contains "$(cat "$H4/out.log")" "aether install bonsai" "the skip explains how to finish later"

# ── no network ───────────────────────────────────────────────────────────────
suite "offline"
hits=$(grep -rn 'raw.githubusercontent' "$REPO/install.sh" "$REPO/bin/aether" \
         "$REPO"/plugins/*/install.sh 2>/dev/null | grep -v '^\s*#' | wc -l | tr -d ' ')
assert_eq "0" "$hits" "no raw.githubusercontent fetches in any installer"

# ── MCP tool-name spelling ───────────────────────────────────────────────────
# The servers register as bonsai-py / bonsai-ts, so tools are mcp__bonsai-py__*.
# The underscore spelling reads as correct but matches nothing, and it had been
# copied into six files. Everything that writes or matches it must use hyphens;
# the only permitted underscore references are the cleanup lists that strip the
# old spelling from existing configs.
# ── prune failure must not abort the install ─────────────────────────────────
# The prune runs under `set -e` after the plugins are installed but before the
# hook, gates, permissions and manifest are written. An unremovable file used to
# abort there, leaving a half-configured machine and no error explaining it.
# The old command is made unreadable rather than the directory unwritable, so
# only the prune fails and the rest of the install proceeds normally.
suite "prune failure is not fatal"
HG=$(new_home)
mkdir -p "$HG/.claude/commands"
printf 'old\n' > "$HG/.claude/commands/cairn-commit.md"
chmod 000 "$HG/.claude/commands/cairn-commit.md"
mkdir -p "$HG/.aether"
printf 'version=0.1.0\nscope=global\n' > "$HG/.aether/manifest"
env HOME="$HG" bash "$REPO/install.sh" --claude --global --no-bonsai >"$HG/out.log" 2>&1
e=$?
chmod 644 "$HG/.claude/commands/cairn-commit.md" 2>/dev/null || true
assert_exit 0 "$e" "an unremovable superseded command does not fail the install"
assert_contains "$(cat "$HG/out.log")" "Could not remove superseded" "the failure is reported, not swallowed"
grep -q '^commands=' "$HG/.aether/manifest" \
  && pass "the manifest is still written after a prune failure" \
  || fail "the manifest is still written after a prune failure"
[ -x "$HG/.aether/hooks/enforce-suite.sh" ] \
  && pass "the hook is still installed after a prune failure" \
  || fail "the hook is still installed after a prune failure"

# ── the lib tree is a suite asset ──────────────────────────────────────────────
# The CLI sources lib/ at startup: install ships it beside the config reader,
# the suite uninstall removes it with the CLI, and nothing short of the suite
# uninstall may take it — a named-plugin uninstall leaves the suite standing.
suite "lib tree lifecycle"
HL=$(new_home)
env HOME="$HL" bash "$REPO/install.sh" --claude --global --no-bonsai >/dev/null 2>&1
[ -f "$HL/.aether/lib/engine.sh" ] \
  && pass "global install ships the lib tree" \
  || fail "global install ships the lib tree"

# A pre-refactor install is exactly this state: everything except lib/. The
# installer run over it must restore the tree — the update path.
rm -rf "$HL/.aether/lib"
env HOME="$HL" bash "$REPO/install.sh" --claude --global --no-bonsai >/dev/null 2>&1
[ -f "$HL/.aether/lib/engine.sh" ] \
  && pass "install over a pre-lib layout restores the tree" \
  || fail "install over a pre-lib layout restores the tree"

# Version skew: an installed CLI whose lib tree is gone must say so once,
# clearly — never a stream of source errors.
rm -rf "$HL/.aether/lib"
out=$(cd "$HL" && env HOME="$HL" bash "$HL/.local/bin/aether" status 2>&1); e=$?
assert_exit 1 "$e" "installed CLI without its lib tree exits 1"
assert_contains "$out" "lib/ not found" "…with one clear line, not source errors"

# A named-plugin uninstall leaves the suite — and its lib tree — standing.
env HOME="$HL" bash "$REPO/install.sh" --claude --global --no-bonsai >/dev/null 2>&1
env HOME="$HL" bash "$HL/.local/bin/aether" uninstall murmuration global >/dev/null 2>&1
out=$(cd "$HL" && env HOME="$HL" bash "$HL/.local/bin/aether" version 2>&1); e=$?
assert_exit 0 "$e" "named-plugin uninstall leaves the installed CLI working"
[ -f "$HL/.aether/lib/engine.sh" ] \
  && pass "named-plugin uninstall leaves the lib tree in place" \
  || fail "named-plugin uninstall leaves the lib tree in place"

# And the suite uninstall takes it with the CLI.
env HOME="$HL" bash "$REPO/uninstall.sh" --claude --global >/dev/null 2>&1
[ -e "$HL/.aether/lib" ] \
  && fail "suite uninstall removes the lib tree" \
  || pass "suite uninstall removes the lib tree"
[ -e "$HL/.local/bin/aether" ] \
  && fail "suite uninstall removes the CLI" \
  || pass "suite uninstall removes the CLI"

summary
