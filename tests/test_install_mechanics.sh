#!/usr/bin/env bash
# tests/test_install_mechanics.sh — the engine at work: plugin updates that
# cannot resurrect old command files, MCP registration, hook registration
# idempotence, replacement by rename, and adding a plugin with no installer.
# Split out of test_install.sh so the parallel runner is not walled by one
# long file; same assertions, regrouped. The shared fixtures live in
# tests/lib.sh.

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
. "$REPO/tests/lib.sh"

# ── per-plugin update must not resurrect old command names ───────────────────
# cairn/temper/whetstone used to re-download command files by name from the
# pre-monorepo repos. Those are archived but still serve content, so this would
# have written the old files straight back after the prune.
suite "plugin update cannot resurrect old commands"
# Comment lines are excluded: each CLI keeps a note explaining why the old
# network fetch was removed, and that note is worth keeping.
hits=$(grep -n 'raw.githubusercontent' "$REPO"/plugins/*/bin/* 2>/dev/null \
       | grep -vE ':[0-9]+: *#' || true)
if [ -z "$hits" ]; then
  pass "no plugin CLI fetches command files over the network"
else
  fail "no plugin CLI fetches command files over the network" "$hits"
fi

HR=$(new_home)
mkdir -p "$HR/.claude/commands"
env HOME="$HR" bash "$REPO/install.sh" --claude --global --no-bonsai >/dev/null 2>&1
for c in autocritic.md temper.md cairn-commit.md; do
  printf 'resurrected\n' > "$HR/.claude/commands/$c"
done
for p in cairn temper whetstone; do
  env HOME="$HR" bash "$REPO/plugins/$p/bin/$p" update >/dev/null 2>&1 || true
done
resurrected=""
for c in autocritic.md temper.md cairn-commit.md cairn-pr.md cairn-changelog.md cairn-summary.md; do
  [ -f "$HR/.claude/commands/$c" ] && resurrected="$resurrected $c"
done
if [ -z "$resurrected" ]; then
  pass "running every plugin's update leaves no pre-rename command behind"
else
  fail "running every plugin's update leaves no pre-rename command behind" "found:$resurrected"
fi

# ── bonsai's MCP servers ─────────────────────────────────────────────────────
# This was written once with the spec on a pipe and the python program on a
# heredoc. `python3 -` reads its program from stdin, so the heredoc claimed
# stdin, sys.stdin.read() returned nothing, and the engine wrote an empty
# mcpServers map and reported success. Registration is asserted directly because
# a full bonsai install needs uv and npm and a minute of build time.
suite "MCP registration"
HM=$(new_home)
# AETHER_REPO is what makes this testable without a real install: sourcing the
# engine out of an eval leaves BASH_SOURCE pointing at the eval, so _repo_root
# cannot find the clone on its own.
mcp_sync() {
  HOME="$HM" AETHER_REPO="$REPO" bash -c '
    . "'"$REPO"'/hooks/aether-config.sh" 2>/dev/null
    for _m in "'"$REPO"'/lib/"*.sh; do . "$_m"; done
    _json_mcp_sync bonsai "'"$REPO"'/plugins/bonsai" "$1"' _ "$1" 2>&1
}
mcp_sync add
got=$(python3 - "$HM/.claude.json" <<'PYEOF'
import json, sys
try: d = json.load(open(sys.argv[1]))
except Exception: print("no file"); raise SystemExit
s = d.get("mcpServers", {})
print(" ".join(sorted(s)) or "EMPTY")
PYEOF
)
assert_eq "bonsai-py bonsai-ts" "$got" "both MCP servers are registered"

for srv in bonsai-py bonsai-ts; do
  a=$(python3 - "$HM/.claude.json" "$srv" <<'PYEOF'
import json, sys
d = json.load(open(sys.argv[1]))["mcpServers"][sys.argv[2]]
print(" ".join(d["args"]))
PYEOF
)
  case "$a" in
    /*|*" /"*) pass "$srv args point at an absolute in-clone path" ;;
    *) fail "$srv args point at an absolute in-clone path" "args: $a" ;;
  esac
  case "$a" in
    *'${PLUGIN_ROOT}'*) fail "$srv has PLUGIN_ROOT interpolated" "left literal: $a" ;;
    *) pass "$srv has PLUGIN_ROOT interpolated" ;;
  esac
done

# And the guard against writing one that cannot launch: with no clone to resolve
# against, an entry with an empty command is worse than no entry, because Claude
# Code would try to run it. The lib copy is sourced from outside the clone, with
# no manifest and no AETHER_REPO, so _repo_root genuinely cannot resolve.
HM2=$(new_home)
NOCLONE=$(mktemp -d)
cp -R "$REPO/lib" "$NOCLONE/lib"
out=$(HOME="$HM2" bash -c '
  for _m in "'"$NOCLONE"'/lib/"*.sh; do . "$_m"; done
  _json_mcp_sync bonsai "'"$REPO"'/plugins/bonsai" add || true' 2>&1)
rm -rf "$NOCLONE"
assert_contains "$out" "not registered" "an unresolvable server is refused, not half-written"
if [ -f "$HM2/.claude.json" ]; then
  bad=$(python3 - "$HM2/.claude.json" <<'PYEOF'
import json, sys
d = json.load(open(sys.argv[1])).get("mcpServers", {})
print(" ".join(n for n, c in d.items() if not c.get("command")))
PYEOF
)
  [ -z "$bad" ] && pass "no server with an empty command was written" \
                || fail "no server with an empty command was written" "$bad"
else
  pass "no server with an empty command was written"
fi

mcp_sync remove
got=$(python3 - "$HM/.claude.json" <<'PYEOF'
import json, sys
print(" ".join(sorted(json.load(open(sys.argv[1])).get("mcpServers", {}))) or "EMPTY")
PYEOF
)
assert_eq "EMPTY" "$got" "uninstall deregisters both"

# The servers themselves, when the build output is already there. Skipped rather
# than built, so the suite does not depend on uv and npm.
if [ -f "$REPO/plugins/bonsai/ts/dist/server.js" ] && command -v node >/dev/null 2>&1; then
  n=$(printf '%s
' \
    '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}' \
    '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
    '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' \
    | node "$REPO/plugins/bonsai/ts/dist/server.js" 2>/dev/null \
    | python3 -c "
import sys, json
for l in sys.stdin:
    try: m = json.loads(l)
    except Exception: continue
    if m.get('id') == 2: print(len(m['result']['tools'])); break
")
  [ "${n:-0}" -ge 5 ] \
    && pass "bonsai-ts answers a handshake ($n tools)" \
    || fail "bonsai-ts answers a handshake" "got: ${n:-no response}"
fi

# ── the hook stays cheap ─────────────────────────────────────────────────────
# It runs on every Bash, Write and Edit. Resolving each key separately meant one
# awk per key — twelve per tool call once the installer started seeding a config,
# which took the hook from 81ms to 105ms. Counting processes rather than timing
# keeps this stable on a loaded CI machine.
suite "the PreToolUse hook does not spawn a process per key"
HK=$(new_home)
env HOME="$HK" bash "$REPO/install.sh" --claude --global --no-bonsai >/dev/null 2>&1
n=$(printf '%s' '{"tool_name":"Bash","tool_input":{"command":"ls"}}' \
    | env HOME="$HK" bash -x "$HK/.aether/hooks/enforce-suite.sh" 2>&1 >/dev/null \
    | grep -c '+ awk' || true)
[ "$n" -le 3 ] \
  && pass "at most 3 awk processes per invocation (saw $n)" \
  || fail "at most 3 awk processes per invocation" "saw $n — the per-key path is back"

# ── the CLAUDE.md splice is idempotent ───────────────────────────────────────
# Removing the block took the block but not the blank line that separated it,
# and the re-append added a fresh one — so every install grew CLAUDE.md by
# exactly one line, forever. 295, 296, 297…
suite "CLAUDE.md splice is idempotent"
HB=$(new_home)
mkdir -p "$HB/.claude"
printf '# My own rules\n\nDo the thing.\n' > "$HB/.claude/CLAUDE.md"
for _ in 1 2 3; do
  env HOME="$HB" bash "$REPO/install.sh" --claude --global --claude-md --no-bonsai >/dev/null 2>&1
done
first=$(env HOME="$HB" bash -c 'wc -l < "$HOME/.claude/CLAUDE.md"' | tr -d ' ')
env HOME="$HB" bash "$REPO/install.sh" --claude --global --claude-md --no-bonsai >/dev/null 2>&1
again=$(env HOME="$HB" bash -c 'wc -l < "$HOME/.claude/CLAUDE.md"' | tr -d ' ')
assert_eq "$first" "$again" "a fourth install does not grow CLAUDE.md"
n=$(grep -c 'aether:start' "$HB/.claude/CLAUDE.md" || true)
assert_eq "1" "$n" "the block still appears exactly once"
assert_contains "$(cat "$HB/.claude/CLAUDE.md")" "Do the thing." "the user's own content survives"
head -1 "$HB/.claude/CLAUDE.md" | grep -q '^# My own rules$' \
  && pass "…and stays at the top of the file" \
  || fail "…and stays at the top of the file" "$(head -1 "$HB/.claude/CLAUDE.md")"

# ── a script may overwrite itself ────────────────────────────────────────────
# `aether update` runs from ~/.local/bin/aether and copies a new bin/aether over
# it. `cp` truncates and rewrites in place, and bash reads a script incrementally
# as it executes — so the byte offsets shifted under the interpreter and it
# resumed mid-token: `syntax error near unexpected token ';;'`, from the
# dispatcher's case, after the install had otherwise reported success.
suite "install replaces files by rename"
HX=$(new_home)
mkdir -p "$HX/bin"
printf 'echo old\n' > "$HX/bin/target"
before=$(ls -i "$HX/bin/target" | awk '{print $1}')
AETHER_REPO="$REPO" bash -c '
  . "'"$REPO"'/hooks/aether-config.sh" 2>/dev/null
  for _m in "'"$REPO"'/lib/"*.sh; do . "$_m"; done
  _op_copy "'"$REPO"'/bin/aether" "'"$HX"'/bin/target"' >/dev/null 2>&1
after=$(ls -i "$HX/bin/target" | awk '{print $1}')
[ "$before" != "$after" ] \
  && pass "_op_copy replaces the directory entry, not the file contents" \
  || fail "_op_copy replaces the directory entry, not the file contents" \
         "inode unchanged ($before) — a running script would be corrupted"
[ -z "$(ls "$HX/bin/" | grep aether-tmp)" ] \
  && pass "no temp file is left behind" \
  || fail "no temp file is left behind" "$(ls "$HX/bin/")"

# The real thing: a script that overwrites itself mid-run must still finish.
SELF=$(mktemp -d)
cat > "$SELF/grow.sh" <<'GROWEOF'
#!/usr/bin/env bash
. "$AE_LIB" 2>/dev/null
for _m in "$(dirname "$AE_CLI")/../lib"/*.sh; do . "$_m" 2>/dev/null; done
eval "$(sed '/^# ── runtime/,$d' "$AE_CLI")"
_op_copy "$AE_BIG" "$0"
case ok in ok) printf 'survived
' ;; esac
GROWEOF
chmod +x "$SELF/grow.sh"
out=$(AE_LIB="$REPO/hooks/aether-config.sh" AE_CLI="$REPO/bin/aether" \
      AE_BIG="$REPO/bin/aether" AETHER_REPO="$REPO" bash "$SELF/grow.sh" 2>&1)
# Assert the output is *exactly* the expected line. Matching only on "syntax
# error" was too weak: mid-token resumption can also surface as
# `lear: command not found`, which is the same corruption wearing another hat.
assert_eq "survived" "$out" "a script that overwrites itself runs to completion, silently"
rm -rf "$SELF"

# ── a relocated hook is registered once ──────────────────────────────────────
# cairn used to install standalone into ~/.local/share/cairn/. A machine that had
# done that ended up with post-cairn.sh registered twice — the old path and the
# new one — so it fired twice on every Bash, Write and Edit. Keying the dedupe on
# the script's basename covers every past and future location without a list.
suite "hook registration is idempotent across a move"
HR=$(new_home)
mkdir -p "$HR/.claude" "$HR/.local/share/cairn"
printf 'exit 0\n' > "$HR/.local/share/cairn/post-cairn.sh"
python3 - "$HR" <<'PYEOF'
import json, sys
h = sys.argv[1]
json.dump({"hooks": {"PostToolUse": [{"matcher": "Bash|Write|Edit", "hooks": [
    {"type": "command", "command": h + "/.local/share/cairn/post-cairn.sh"}]}]}},
    open(h + "/.claude/settings.json", "w"), indent=2)
PYEOF
env HOME="$HR" bash "$REPO/install.sh" --claude --global --no-bonsai >/dev/null 2>&1
n=$(python3 - "$HR/.claude/settings.json" <<'PYEOF'
import json, sys
d = json.load(open(sys.argv[1]))
print(sum(1 for e in d.get("hooks", {}).get("PostToolUse", [])
            for h in e.get("hooks", [])
            if h.get("command", "").endswith("post-cairn.sh")))
PYEOF
)
assert_eq "1" "$n" "post-cairn.sh is registered exactly once after a relocation"

# Installing twice must not add a second copy either.
env HOME="$HR" bash "$REPO/install.sh" --claude --global --no-bonsai >/dev/null 2>&1
n=$(python3 - "$HR/.claude/settings.json" <<'PYEOF'
import json, sys
d = json.load(open(sys.argv[1]))
print(sum(1 for e in d.get("hooks", {}).get("PostToolUse", [])
            for h in e.get("hooks", [])
            if h.get("command", "").endswith("post-cairn.sh")))
PYEOF
)
assert_eq "1" "$n" "…and still once after a second install"

# ── a plugin is a manifest plus assets ───────────────────────────────────────
# trellis exists to prove this: it ships no install.sh and no uninstall.sh, so if
# the engine needs one, trellis cannot be installed at all.
suite "adding a plugin needs no installer"
[ -f "$REPO/plugins/trellis/install.sh" ] \
  && fail "trellis ships no installer" "install.sh exists — the proof is void" \
  || pass "trellis ships no installer"
[ -f "$REPO/plugins/trellis/uninstall.sh" ] \
  && fail "trellis ships no uninstaller" "uninstall.sh exists" \
  || pass "trellis ships no uninstaller"

HP=$(new_home)
env HOME="$HP" bash "$REPO/bin/aether" install trellis global >/dev/null 2>&1
[ -f "$HP/.claude/commands/draft-config.md" ] \
  && pass "aether install trellis installs its command" \
  || fail "aether install trellis installs its command"
assert_contains "$(env HOME="$HP" bash "$REPO/bin/aether" status 2>&1)" "trellis" \
  "a new plugin appears in status because it exists"
assert_contains "$(env HOME="$HP" bash "$REPO/bin/aether" config show trellis 2>&1)" "enabled" \
  "…and its schema is read from the same manifest"

env HOME="$HP" bash "$REPO/bin/aether" uninstall trellis global >/dev/null 2>&1
[ -f "$HP/.claude/commands/draft-config.md" ] \
  && fail "aether uninstall trellis removes its command" \
  || pass "aether uninstall trellis removes its command"

# Its command must not tell a critic to run something that never terminates.
DC="$REPO/plugins/trellis/.claude/commands/draft-config.md"
for forbidden in watch serve deploy; do
  grep -qi "never select" "$DC" && grep -qi "$forbidden" "$DC" \
    && pass "draft-config forbids '$forbidden' commands" \
    || fail "draft-config forbids '$forbidden' commands"
done

# splice repeats the proof for a plugin that drives git rather than config:
# same shape — manifest and command file, nothing else — same install path.
HP=$(new_home)
env HOME="$HP" bash "$REPO/bin/aether" install splice global >/dev/null 2>&1
[ -f "$HP/.claude/commands/sync-main.md" ] \
  && pass "aether install splice installs its command" \
  || fail "aether install splice installs its command"
assert_contains "$(env HOME="$HP" bash "$REPO/bin/aether" status 2>&1)" "splice" \
  "splice appears in status because it exists"
assert_contains "$(env HOME="$HP" bash "$REPO/bin/aether" config show splice 2>&1)" "enabled" \
  "…and its schema is read from the same manifest"
env HOME="$HP" bash "$REPO/bin/aether" uninstall splice global >/dev/null 2>&1
[ -f "$HP/.claude/commands/sync-main.md" ] \
  && fail "aether uninstall splice removes its command" \
  || pass "aether uninstall splice removes its command"

summary
