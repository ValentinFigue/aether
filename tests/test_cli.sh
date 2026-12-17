#!/usr/bin/env bash
# tests/test_cli.sh — the CLI surface: basics, plugin config subcommands,
# native plugin forwarding, status, enable/disable. The update and uninstall
# paths live in test_cli_update.sh; the fixtures live in tests/lib.sh.

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
. "$REPO/tests/lib.sh"

CLI="$REPO/bin/aether"
# The version read, the fake-HOME registry and jsonq come from tests/lib.sh.

# ── basics ───────────────────────────────────────────────────────────────────
suite "basics"
out=$(bash "$CLI" version 2>&1); e=$?
assert_exit 0 "$e" "aether version exits 0"
assert_contains "$out" "$VER" "aether version reports $VER"

out=$(bash "$CLI" help 2>&1); e=$?
assert_exit 0 "$e" "aether help exits 0"
assert_contains "$out" "aether update" "help documents update"
assert_contains "$out" "aether version" "help documents version"

out=$(bash "$CLI" nonsense 2>&1); e=$?
assert_exit 1 "$e" "unknown subcommand exits 1"

# ── version staleness ─────────────────────────────────────────────────────────
# The version string says nothing about whether the installed CLI still matches
# this clone — that is the omission the staleness line closes. A fabricated
# install stands in for `install.sh --global`: manifest plus a copy of bin/aether
# in the CLI dir.
suite "version staleness"
HV=$(new_home)
mkdir -p "$HV/.aether" "$HV/.local/bin"
printf 'version=%s\nscope=global\nrepo=%s\n' "$VER" "$REPO" > "$HV/.aether/manifest"
cp "$CLI" "$HV/.local/bin/aether"
out=$(env HOME="$HV" bash "$CLI" version 2>&1); e=$?
assert_exit 0 "$e" "version exits 0 when the install matches"
expected=$(printf 'aether %s (CLI)\naether %s (installed)' "$VER" "$VER")
assert_eq "$expected" "$(printf '%s' "$out")" "matching install prints the same output as before"

printf '# a stale edit\n' >> "$HV/.local/bin/aether"
out=$(env HOME="$HV" bash "$CLI" version 2>&1); e=$?
assert_exit 0 "$e" "version exits 0 when the install differs"
assert_contains "$out" "installed CLI differs from the clone" "a differing install is named"
assert_contains "$out" "re-run install.sh or aether update" "the staleness line names both cures"

# ── plugin config subcommands ────────────────────────────────────────────────
# `temper config set auto_nudge_lines 300` used to reach `cmd_config show` with the rest
# as trailing arguments, which ignores them: it printed the config and exited 0 having
# changed nothing. The regression assertion is the first one, because a silent success is
# the failure mode this project exists to catch, and it was in its own CLI.
suite "plugin config subcommands"

PC_HOME=$(new_home)
PC_DIR=$(mktemp -d); FAKE_HOMES+=("$PC_DIR")
( cd "$PC_DIR" && git init -q . && mkdir -p .aether )

pc() { ( cd "$PC_DIR" && env HOME="$PC_HOME" AETHER_REPO="$REPO" bash "$CLI" "$@" 2>&1 ); }
pc_cfg() { cat "$PC_DIR/.aether/config" 2>/dev/null; }

out=$(pc temper config set auto_nudge_lines 300); e=$?
assert_exit 0 "$e" "temper config set exits 0"
assert_contains "$(pc_cfg)" "auto_nudge_lines: 300" "…and actually writes the value"
assert_contains "$out" "temper.auto_nudge_lines" "…naming the resolved section.key"

# cairn declares `trailers` under [git], not [cairn] — the shim has to read the schema
# rather than assume the plugin's own section.
pc cairn config set trailers Signed-off-by >/dev/null
assert_contains "$(pc_cfg)" "[git]" "a key declared under [git] lands in [git]"

# `_split_key` splits on the first dot, so a bare `pr.base` would resolve to section
# `pr`. Prefixing is what makes dotted keys work.
pc cairn config set pr.base develop >/dev/null
assert_contains "$(pc_cfg)" "pr.base: develop" "a dotted key keeps its dots"
case "$(pc_cfg)" in
  *"[pr]"*) fail "a dotted key does not invent a [pr] section" "found [pr]" ;;
  *) pass "a dotted key does not invent a [pr] section" ;;
esac

# Already qualified: prefixing again would write temper.temper.auto_nudge_lines.
pc temper config set temper.auto_nudge_lines 400 >/dev/null
case "$(pc_cfg)" in
  *temper.temper*) fail "an already-qualified key is not prefixed twice" "found temper.temper" ;;
  *) pass "an already-qualified key is not prefixed twice" ;;
esac
assert_eq "400" "$(pc temper config get auto_nudge_lines)" "get reads the value back"

pc temper config unset auto_nudge_lines >/dev/null
case "$(pc_cfg)" in
  *auto_nudge_lines*) fail "unset removes the key" "still present" ;;
  *) pass "unset removes the key" ;;
esac

# Scope still resolves through cmd_config, which the shim now actually reaches.
pc temper config set auto_nudge_lines 500 global >/dev/null
assert_contains "$(cat "$PC_HOME/.aether/config" 2>/dev/null)" "auto_nudge_lines: 500" \
  "the global scope argument still works"

out=$(pc temper config); e=$?
assert_exit 0 "$e" 'bare temper config still shows'
assert_contains "$out" "[temper]" "…the plugin's own section"

out=$(pc temper config bogus); e=$?
assert_exit 1 "$e" "an unknown config subcommand exits 1"
assert_contains "$out" "Try: show" "…and names the real ones"

out=$(pc temper config set); e=$?
assert_exit 1 "$e" "set with no key exits 1"
assert_contains "$out" "Usage" "…with a usage line"

# The shim's section lookup pipes _schema_all into awk, which is the shape that
# produced `printf: write error: Broken pipe` once before: an `exit` in the awk closes
# the pipe mid-write and bash on Linux reports the EPIPE into whatever the caller
# captured. macOS dies from SIGPIPE silently, so this must be asserted directly rather
# than left for a value comparison to notice — it passed locally and failed in CI.
for c in "temper config set auto_nudge_lines 300" "temper config get auto_nudge_lines" \
         "temper config unset auto_nudge_lines" "cairn config set trailers Signed-off-by" \
         "cairn config explain pr.base" "temper config"; do
  # shellcheck disable=SC2086
  err=$( cd "$PC_DIR" && env HOME="$PC_HOME" AETHER_REPO="$REPO" bash "$CLI" $c 2>&1 >/dev/null )
  if [ -z "$err" ]; then pass "no stderr from: $c"
  else fail "no stderr from: $c" "${err%%$'\n'*}"; fi
done

# ── native plugin forwarding ────────────────────────────────────────────────
# murmuration declares cli.native: its CLI owns subcommands the generic plugin
# dispatch never defined, so `aether murmuration prune` used to die on
# "Unknown murmuration subcommand". Forwarding must reach the clone's binary
# end to end, while the shim plugins keep the old surface exactly.
suite "native plugin forwarding"
NF_HOME=$(new_home)
NF_DIR=$(mktemp -d); FAKE_HOMES+=("$NF_DIR")
( cd "$NF_DIR" && git init -q . && mkdir -p .aether )

nf() { ( cd "$NF_DIR" && env HOME="$NF_HOME" AETHER_REPO="$REPO" bash "$CLI" murmuration "$@" 2>&1 ); }

out=$(nf profile); e=$?
assert_exit 0 "$e" "aether murmuration profile forwards and exits 0"
assert_contains "$out" "swarm-worker" "…running the plugin's own CLI"

out=$(nf help); e=$?
assert_exit 0 "$e" "aether murmuration help forwards and exits 0"
assert_contains "$out" "murmuration prune" "…printing murmuration's usage"
case "$out" in
  *"aether update"*) fail "murmuration help no longer prints aether's usage" "found aether's usage" ;;
  *) pass "murmuration help no longer prints aether's usage" ;;
esac

out=$(nf prune); e=$?
assert_exit 0 "$e" "aether murmuration prune forwards and exits 0"

# The suite surface stays on aether's dispatch — no behavior change.
out=$(nf status); e=$?
assert_exit 0 "$e" "aether murmuration status stays on aether's dispatch"
assert_contains "$out" "murmuration" "…and reports the plugin"

# The shim plugins do not set cli.native: an unknown subcommand still errors
# rather than being forwarded to a CLI that would exec aether again.
out=$(pc cairn prune); e=$?
assert_exit 1 "$e" "unknown subcommand on a shim plugin still exits 1"
assert_contains "$out" "Unknown cairn subcommand: prune" "…with the generic error"

# ── status against a real install ────────────────────────────────────────────
suite "status"
H=$(new_home)
env HOME="$H" bash "$REPO/install.sh" --claude --global --no-bonsai >/dev/null 2>&1
out=$(env HOME="$H" bash "$CLI" status 2>&1); e=$?
assert_exit 0 "$e" "status exits 0"
assert_contains "$out" "enforce-suite.sh registered" "status sees the registered hook"
assert_contains "$out" "Gates:" "status reports the gates directory"
assert_contains "$out" "3 loaded" "status counts the three installed gates"
assert_contains "$out" "Clone:" "status reports the clone path"
assert_contains "$out" "$REPO" "status resolves the clone to this checkout"
assert_contains "$out" "Installed version: $VER" "status reports the installed version"

# ── enable / disable ─────────────────────────────────────────────────────────
suite "enable / disable"
# Counted from the manifests rather than written down, so adding a plugin does
# not fail a test about enable/disable.
NPLUGINS=$(ls -d "$REPO"/plugins/*/aether.plugin 2>/dev/null | wc -l | tr -d ' ')
env HOME="$H" bash "$CLI" disable global >/dev/null 2>&1
out=$(env HOME="$H" bash "$CLI" status 2>&1)
n=$(printf '%s' "$out" | grep -c 'disabled' || true)
assert_eq "$NPLUGINS" "$n" "disable global marks every plugin disabled"

# a disabled plugin's gate must actually stop firing
FIX=$(mktemp -d); cd "$FIX" || exit 1
git init -q .; git config user.email t@t; git config user.name t
printf 'x\n' > f.txt; git add f.txt; git commit -qm init
out=$(payload Bash 'git commit -m wip' | env HOME="$H" bash "$H/.aether/hooks/enforce-suite.sh" 2>&1); e=$?
case "$out" in
  *"Cairn nudge"*) fail "disabling cairn silences its gate at runtime" "cairn still fired" ;;
  *) pass "disabling cairn silences its gate at runtime" ;;
esac
cd "$REPO" || exit 1; rm -rf "$FIX"

env HOME="$H" bash "$CLI" enable global >/dev/null 2>&1
out=$(env HOME="$H" bash "$CLI" status 2>&1)
n=$(printf '%s' "$out" | grep -c 'enabled' || true)
assert_eq "$NPLUGINS" "$n" "enable global marks every plugin enabled"

summary
