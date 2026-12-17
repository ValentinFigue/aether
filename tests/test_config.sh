#!/usr/bin/env bash
# tests/test_config.sh — the sectioned config: per-key resolution, parser edge
# cases, the schema, show/set/unset. The migration, trust and precedence
# suites live in test_config_migration.sh; the fixtures live in tests/lib.sh.

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
. "$REPO/tests/lib.sh"

CLI="$REPO/bin/aether"
LIB="$REPO/hooks/aether-config.sh"

# ── per-key resolution ───────────────────────────────────────────────────────
# The property worth protecting: a project file overrides only the keys it names.
# Setting one key in a repo must not discard the global value of its neighbours.
suite "per-key merge across sections"
H=$(mk); P=$(mk)
mkdir -p "$H/.aether" "$P/.aether"
cat > "$H/.aether/config" <<'EOF'
enabled: true

[temper]
auto_nudge_lines: 200
severity: red, yellow

[cairn]
style: conventional
changelog.fragments: dir
changelog.fragments_dir: changelog.d/
EOF
cat > "$P/.aether/config" <<'EOF'
[temper]
auto_nudge_lines: 400
EOF

cfg() { ( cd "$P" && HOME="$H" bash -c ". '$LIB'; aether_cfg_get \"\$1\" \"\$2\"" _ "$1" "$2" ); }
assert_eq "400"         "$(cfg temper auto_nudge_lines)" "project overrides the key it names"
assert_eq "red, yellow" "$(cfg temper severity)"         "a sibling key keeps its global value"
assert_eq "conventional" "$(cfg cairn style)"            "another section is untouched"
assert_eq "dir"          "$(cfg cairn changelog.fragments)" "a typed enum key resolves its value"
assert_eq "changelog.d/" "$(cfg cairn changelog.fragments_dir)" "the fragments directory resolves"
assert_eq "true"        "$(cfg '' enabled)"              "a key outside any section resolves"
assert_eq ""            "$(cfg temper nope)"             "an undeclared key resolves empty"

# A duplicated key must yield one line. Two of the four pre-1.0 parsers were
# missing `head -1`, so half the suite saw a multi-line value here.
printf '\n[temper]\ndiff: all\ndiff: staged\n' >> "$P/.aether/config"
assert_eq "all" "$(cfg temper diff)" "a duplicated key yields exactly one value"

# ── hostile config files ─────────────────────────────────────────────────────
suite "config parser edge cases"
HZ=$(mk); PZ=$(mk); mkdir -p "$HZ/.aether" "$PZ/.aether"
z() { ( cd "$PZ" && HOME="$HZ" bash -c ". '$LIB'; aether_cfg_get \"\$1\" \"\$2\"" _ "$1" "$2" ); }

# A CRLF file used to read as an EMPTY one: "[temper]\r" fails /^\[.*\]$/, so the
# section was never entered and every key in the file silently did nothing —
# including `enabled: false`, which meant `aether disable` appeared not to work.
printf '[temper]\r\nseverity: red\r\nenabled: false\r\n' > "$PZ/.aether/config"
assert_eq "red"   "$(z temper severity)" "a CRLF file is not read as an empty one"
assert_eq "false" "$(z temper enabled)"  "…and enabled: false still disables"

printf '[temper]\nseverity: red' > "$PZ/.aether/config"          # no trailing newline
assert_eq "red" "$(z temper severity)" "a file with no trailing newline resolves"

printf '[temper]\n\tseverity:\tred\n' > "$PZ/.aether/config"
assert_eq "red" "$(z temper severity)" "tabs around the key and value are stripped"

printf '[cairn]\npr.base: main\nbase: WRONG\n' > "$PZ/.aether/config"
assert_eq "main" "$(z cairn pr.base)" "a dotted key is not confused with its suffix"

printf '[temper]\ncritical_paths: *a*|\\.sql|x\n' > "$PZ/.aether/config"
assert_eq '*a*|\.sql|x' "$(z temper critical_paths)" "a backslash survives being read"

printf 'enabled: true\n[temper]\nenabled: false\n' > "$PZ/.aether/config"
assert_eq "true"  "$(z '' enabled)"      "a sectionless key is not shadowed by a section"
assert_eq "false" "$(z temper enabled)"  "…and the section's own key resolves separately"

# ── values that awk would mangle ─────────────────────────────────────────────
# `awk -v v="$value"` performs escape processing on its argument, so a value with
# a backslash was silently rewritten: critical_paths lost the backslash from
# `\.sql` and `\.env`, and a regex like `\d+` became `d+`. Migration used the same
# writer, so an upgrade quietly corrupted the pre-1.0 critical_paths too.
suite "config set preserves the value verbatim"
HY=$(mk); PY_=$(mk); mkdir -p "$HY/.aether" "$PY_/.aether"
y() { ( cd "$PY_" && env HOME="$HY" bash "$CLI" "$@" 2>/dev/null ); }
for v in '*auth*|\.sql|\.env|migrations/' 'TK-\d+' 'red, yellow' 'printf "a\tb"' 'a: b'; do
  y config set temper.critical_paths "$v" >/dev/null
  assert_eq "$v" "$(y config get temper.critical_paths)" "round-trips: $v"
done

# ── config show ──────────────────────────────────────────────────────────────
suite "config show"
out=$( cd "$P" && env HOME="$H" bash "$CLI" config show temper 2>&1 )
assert_contains "$out" "auto_nudge_lines"      "show lists the key"
assert_contains "$out" "project · .aether/config" "show names the project as the source"
assert_contains "$out" "global ·"              "show names global for the inherited key"
assert_contains "$out" "default"               "show marks unset keys as default"
assert_contains "$out" "Nudge before a commit" "show prints the doc line"
assert_contains "$out" "used by:"              "show prints what consumes the key"

out=$( cd "$P" && env HOME="$H" bash "$CLI" config show temper --values 2>&1 )
case "$out" in
  *"Nudge before a commit"*) fail "--values drops the prose" "doc line still printed" ;;
  *) pass "--values drops the prose" ;;
esac

# ── strict_verify — the whetstone key ────────────────────────────────────────
# The key is declared in the manifest like every other, so it must be
# discoverable the same way: listed with its default and doc, and settable
# without a doctor complaint.
suite "strict_verify — the plan-time verify key"
out=$( cd "$P" && env HOME="$H" bash "$CLI" config show whetstone 2>&1 )
assert_contains "$out" "strict_verify" "show lists strict_verify"
assert_contains "$out" "false"          "…with the false default"
assert_contains "$out" "production-repos" "…and its doc line"
( cd "$P" && env HOME="$H" bash "$CLI" config set whetstone.strict_verify true ) >/dev/null 2>&1
assert_eq "true" "$( cd "$P" && env HOME="$H" bash "$CLI" config get whetstone.strict_verify 2>&1 )" \
  "strict_verify set/get round-trips"
( cd "$P" && env HOME="$H" bash "$CLI" config unset whetstone.strict_verify ) >/dev/null 2>&1

# The capture pair from tests/lib.sh: the byte-identity gate the config
# refactor improvised by hand, now one call. Whatever touches the reader
# next, this output must not drift by a byte.
cd "$P"
capture_out show_temper env HOME="$H" bash "$CLI" config show temper
assert_same_out show_temper env HOME="$H" bash "$CLI" config show temper
cd "$REPO"

# ── every key is documented ──────────────────────────────────────────────────
# A key with no doc and no used_by is a key nobody can discover: it appears in
# `config show` as a bare name, and there is nothing to grep for.
suite "schema completeness"
undocumented=""
for m in "$REPO"/plugins/*/aether.plugin; do
  plugin=$(basename "$(dirname "$m")")
  while IFS= read -r key; do
    [ -n "$key" ] || continue
    grep -q "^config\.$key\.used_by:" "$m" || undocumented="$undocumented $plugin.$key(used_by)"
    d=$(sed -n "s/^config\.$key\.doc: *//p" "$m")
    [ -n "$d" ] || undocumented="$undocumented $plugin.$key(doc)"
  done <<EOF
$(sed -n 's/^config\.\(.*\)\.doc:.*/\1/p' "$m")
EOF
done
[ -z "$undocumented" ] \
  && pass "every declared key has a doc and a used_by" \
  || fail "every declared key has a doc and a used_by" "missing:$undocumented"

n=$( for m in "$REPO"/plugins/*/aether.plugin; do sed -n 's/^config\..*\.doc:.*/x/p' "$m"; done | wc -l | tr -d ' ')
[ "$n" -ge 30 ] \
  && pass "the schema covers $n keys" \
  || fail "the schema covers enough keys" "only $n declared"

# ── config doctor ────────────────────────────────────────────────────────────
suite "config doctor"
H2=$(mk); P2=$(mk); mkdir -p "$H2/.aether" "$P2/.aether"
cat > "$P2/.aether/config" <<'EOF'
[temper]
auto_nudge_line: 400

[cairn]
styl: plain

[project]
typecheck: definitely-not-a-real-binary --check
EOF
out=$( cd "$P2" && env HOME="$H2" bash "$CLI" config doctor 2>&1 )
assert_contains "$out" "auto_nudge_line — unknown key"  "doctor reports an unknown key"
assert_contains "$out" "did you mean auto_nudge_lines?" "doctor suggests the intended key"
assert_contains "$out" "did you mean style?"            "doctor suggests across sections"
assert_contains "$out" "untrusted"                      "doctor reports an untrusted project"

# The PATH check can only run once [project] is in effect, which needs trust.
( cd "$P2" && env HOME="$H2" bash "$CLI" trust >/dev/null 2>&1 )
out=$( cd "$P2" && env HOME="$H2" bash "$CLI" config doctor 2>&1 )
assert_contains "$out" "not on PATH"                    "doctor flags a command that cannot run"

# The point of catching typos: the value silently does nothing today.
got=$( cd "$P2" && env HOME="$H2" bash "$CLI" config get temper.auto_nudge_lines 2>&1 )
assert_eq "200" "$got" "the typo'd key really was being ignored (default still applies)"

# ── set / unset preserve the file ────────────────────────────────────────────
suite "config set and unset"
H3=$(mk); mkdir -p "$H3/.aether"
cat > "$H3/.aether/config" <<'EOF'
# a comment the user wrote
enabled: true

[temper]
severity: red
EOF
env HOME="$H3" bash "$CLI" config set temper.auto_nudge_lines 400 global >/dev/null 2>&1
env HOME="$H3" bash "$CLI" config set cairn.style plain global        >/dev/null 2>&1
body=$(cat "$H3/.aether/config")
assert_contains "$body" "# a comment the user wrote" "set preserves the user's comments"
assert_contains "$body" "severity: red"              "set preserves neighbouring keys"
assert_contains "$body" "auto_nudge_lines: 400"      "set adds to an existing section"
assert_contains "$body" "[cairn]"                    "set creates a missing section"
assert_contains "$body" "Nudge before a commit"      "set writes the doc line above the key"

before=$(cat "$H3/.aether/config")
env HOME="$H3" bash "$CLI" config set temper.auto_nudge_lines 400 global >/dev/null 2>&1
assert_eq "$before" "$(cat "$H3/.aether/config")" "setting the same value again changes nothing"

env HOME="$H3" bash "$CLI" config unset temper.auto_nudge_lines global >/dev/null 2>&1
case "$(cat "$H3/.aether/config")" in
  *"auto_nudge_lines: 400"*) fail "unset removes the key" "still present" ;;
  *) pass "unset removes the key" ;;
esac
assert_contains "$(cat "$H3/.aether/config")" "severity: red" "unset leaves the rest alone"

# ── set refuses undeclared keys ──────────────────────────────────────────────
# A misspelled section ([flock] for [murmuration]) used to print a warning,
# then a ✓, then get ignored forever — the ✓ lied. Refusal is honest; --force
# is the explicit way through for genuinely custom keys.
suite "config set refuses undeclared keys"
H4=$(mk)
out=$(env HOME="$H4" bash "$CLI" config set flock.warmup_command "true" global 2>&1)
rc=$?
assert_exit 1 "$rc" "an undeclared key refuses to be set"
assert_contains "$out" "no plugin declares flock.warmup_command" "the refusal names the key"
assert_contains "$out" "aether config show" "the refusal names where the declared sections are"
assert_contains "$out" -- "--force" "the refusal names the way through"
[ ! -f "$H4/.aether/config" ] \
  && pass "nothing was written for the refused key" \
  || fail "nothing was written for the refused key" "$(head -3 "$H4/.aether/config")"
env HOME="$H4" bash "$CLI" config set flock.warmup_command "true" --force global >/dev/null 2>&1
assert_contains "$(cat "$H4/.aether/config")" "flock" "--force writes the custom key"
out=$(env HOME="$H4" bash "$CLI" config set temper.severity red global 2>&1)
assert_exit 0 "$?" "a declared key still sets normally"


summary
