#!/usr/bin/env bash
# tests/test_install_commands.sh — the prose contracts of the shipped slash
# commands: palette descriptions, walkthroughs, posting defaults, referenced
# command names, and the config keys the cairn/trellis commands must resolve.
# Split out of test_install.sh so the parallel runner is not walled by one
# long file; same assertions, regrouped.

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
. "$REPO/tests/lib.sh"

# ── command files carry a real palette description ───────────────────────────
# Four of the six used to start with "Parse $ARGUMENTS for flags:", which is what
# the palette showed. Guard against that regressing.
suite "palette descriptions"
# The owning plugin is derived from the path rather than listed, so a fifth
# plugin is covered by existing — the same reason the engine stopped hardcoding
# PLUGINS=.
for f in "$REPO"/plugins/*/.claude/commands/*.md; do
  n=$(basename "$f")
  owner=$(basename "$(dirname "$(dirname "$(dirname "$f")")")")
  first=$(head -1 "$f")
  case "$first" in
    "Parse \$ARGUMENTS"*|"#"*|"")
      fail "$n starts with a real description" "line 1 is: ${first:0:50}" ;;
    *"($owner)"*)
      pass "$n starts with a real description naming its plugin" ;;
    *)
      fail "$n names its owning plugin on line 1" "line 1 is: ${first:0:60}" ;;
  esac
done

# ── critique-pr reuses temper's critics rather than restating them ───────────
# Duplicating the four critic definitions here is the same trap the suite hook
# was rescued from; a copy would drift from critique-diff.md.
suite "critique-pr does not duplicate the critics"
CPR="$REPO/plugins/temper/.claude/commands/critique-pr.md"
[ -f "$CPR" ] && pass "critique-pr.md exists" || fail "critique-pr.md exists"
assert_contains "$(cat "$CPR")" "critique-diff.md" "it points at critique-diff.md for the definitions"
for c in Correctness Design Risk Coverage; do
  assert_contains "$(cat "$CPR")" "$c" "it names the $c critic"
done
assert_contains "$(cat "$CPR")" "Description accuracy" "it adds the description critic"
# The full temper critic prose must not be copied in. "You are a senior engineer"
# opens each definition in critique-diff.md; it must appear zero times here.
n=$(grep -c 'You are a senior engineer' "$CPR" || true)
assert_eq "0" "$n" "the full critic definitions are not copied into critique-pr.md"

# ── draft-pr specifies its walkthrough resolution ───────────────────────────
# The walkthrough is a spec inside the command file, nothing executable — the
# contract worth guarding is that the flags and the config key it resolves from
# are all named, or a reader would have no way to turn the section on or off.
suite "draft-pr specifies the walkthrough"
DPR="$REPO/plugins/cairn/.claude/commands/draft-pr.md"
[ -f "$DPR" ] && pass "draft-pr.md exists" || fail "draft-pr.md exists"
assert_contains "$(cat "$DPR")" "--walkthrough" "it documents --walkthrough"
assert_contains "$(cat "$DPR")" "--no-walkthrough" "it documents --no-walkthrough"
assert_contains "$(cat "$DPR")" "pr.walkthrough" "it resolves from pr.walkthrough"
assert_contains "$(cat "$REPO/plugins/cairn/aether.plugin")" "config.pr.walkthrough.default: auto" \
  "the manifest declares the default"

# ── interview-pr drafts during the interview, posts only when asked ────────
# The default is the contract: comments are collected and the reviewer is asked
# which to post at the end. If the file starts claiming comments go out as they
# are agreed, the default has silently flipped.
suite "interview-pr asks before posting"
IPR="$REPO/plugins/temper/.claude/commands/interview-pr.md"
[ -f "$IPR" ] && pass "interview-pr.md exists" || fail "interview-pr.md exists"
assert_contains "$(cat "$IPR")" "By default, nothing is posted" \
  "the no-posting default is stated"
assert_contains "$(cat "$IPR")" "Ask which comments to post" "the end-of-interview ask is specified"
assert_contains "$(cat "$IPR")" "--post" "it documents --post"
assert_contains "$(cat "$IPR")" "--no-post" "it documents --no-post"

# ── every command a nudge names must actually exist ──────────────────────────
# This is the check that would have caught the whole class of drift before it
# existed: hooks and CLAUDE.md templates naming slash commands that no installer
# ships. It keeps catching it on every future rename.
suite "referenced commands exist"
SHIPPED=$(cd "$REPO" && ls plugins/*/.claude/commands/*.md | xargs -n1 basename | sed 's/\.md$//' | sort -u)
referenced=$(grep -rhoE '/[a-z][a-z0-9]+(-[a-z0-9]+)+' \
    "$REPO"/plugins/*/hooks/*.sh "$REPO"/hooks/*.sh \
    "$REPO"/templates/CLAUDE.md "$REPO"/plugins/*/templates/CLAUDE.md 2>/dev/null \
  | sed 's|^/||' | sort -u)
missing=""
for r in $referenced; do
  # Only consider tokens that look like one of our two command families;
  # everything else in these files is a path fragment or a flag.
  case "$r" in critique-*|draft-*) ;; *) continue ;; esac
  printf '%s\n' "$SHIPPED" | grep -qx "$r" || missing="$missing $r"
done
if [ -z "$missing" ]; then
  pass "every /critique-* and /draft-* named in hooks and templates is shipped"
else
  fail "every /critique-* and /draft-* named in hooks and templates is shipped" "missing:$missing"
fi

# And the reverse: no hook or template still names a pre-rename command.
stale=$(grep -rhoE '/(autocritic|cairn-(commit|pr|changelog|summary))\b' \
  "$REPO"/plugins/*/hooks/*.sh "$REPO"/hooks/*.sh \
  "$REPO"/templates/CLAUDE.md "$REPO"/plugins/*/templates/CLAUDE.md 2>/dev/null | sort -u)
if [ -z "$stale" ]; then
  pass "no hook or template names a pre-rename command"
else
  fail "no hook or template names a pre-rename command" "$stale"
fi

# ── the agent-global prose names every shipped command ────────────────────
# "referenced commands exist" guards one direction: the prose must not name
# what is not shipped. This suite guards the other: everything shipped must
# be named in both agent-global surfaces — AGENTS.md, spliced into every
# Vibe/Codex install, and templates/CLAUDE.md, spliced into CLAUDE.md. A
# command missing from them is invisible to the agent that reads its
# instructions, which is how the stage map drifted before this test existed.
suite "agent-global prose names every shipped command"
SHIPPED_ALL=$(cd "$REPO" && {
  grep -h '^commands:' plugins/*/aether.plugin | sed 's/^commands://; s/\.md//g'
  grep -h '^skills:' plugins/*/aether.plugin | sed 's/^skills://'
} | tr ' ' '\n' | grep -v '^$' | sort -u)
missing_agents=""
missing_claude=""
missing_readme=""
for name in $SHIPPED_ALL; do
  grep -q "$name" "$REPO/AGENTS.md" || missing_agents="$missing_agents $name"
  grep -q "$name" "$REPO/templates/CLAUDE.md" || missing_claude="$missing_claude $name"
  grep -q "$name" "$REPO/README.md" || missing_readme="$missing_readme $name"
done
assert_eq "" "$missing_agents" "AGENTS.md names every shipped command and skill"
assert_eq "" "$missing_claude" "templates/CLAUDE.md names every shipped command and skill"
assert_eq "" "$missing_readme" "README.md names every shipped command and skill"

# ── the changelog model is config-declared ──────────────────────────────────
# cairn's config declares whether a project assembles releases from a commit
# range, from fragment files, or from an [Unreleased] section. The command
# that does not resolve those keys gives fragment-based projects range output
# — actively wrong, not merely incomplete.
suite "draft-changelog knows the fragment models"
DCH="$REPO/plugins/cairn/.claude/commands/draft-changelog.md"
dch_body=$(cat "$DCH")
assert_contains "$dch_body" "changelog.fragments" "it resolves the model key from config"
assert_contains "$dch_body" "changelog.fragments_dir" "it resolves the fragments directory from config"
assert_contains "$dch_body" "unreleased" "it names the unreleased model"
assert_contains "$dch_body" "saved to \`CHANGELOG.md\`" "fragments are deleted only after the entry is saved"

suite "draft-config detects the changelog model"
DC="$REPO/plugins/trellis/.claude/commands/draft-config.md"
assert_contains "$(cat "$DC")" "cairn.changelog.fragments" "it writes the model key"
assert_contains "$(cat "$DC")" "tool.towncrier" "it detects towncrier projects"
assert_contains "$(cat "$DC")" "[Unreleased]" "it detects the unreleased convention"

# sync-docs triggers on the artifacts a change can desynchronise; docstrings
# were missing from that list, so a behavior change could leave its docstring
# lying with nothing firing.
suite "sync-docs covers docstrings"
assert_contains "$(cat "$REPO/plugins/temper/skills/sync-docs/SKILL.md")" \
  "docstring" "docstrings are in the trigger list"

summary
