#!/usr/bin/env bash
# tests/test_skills_build.sh — scripts/build-skills.sh, the portable-skill
# generator.
#
# The committed truth is plugins/; .agents/skills/ is gitignored output, the
# same as .claude/commands/. So there is no drift to check against — what needs
# guarding is the generator's contract: given the plugin sources, it must
# produce fourteen skills with portable frontmatter, descriptions that route
# (a positive trigger plus a Do-not-use line, since third-party skills
# installed alongside aether overlap several of these), no Claude-specific
# placeholders, and the three targeted patches that keep the skills honest on
# a machine where aether was never installed.
#
# Each assertion has a negative case in the source itself: the un-ported text
# is what the pattern would match if a step were removed.

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
. "$REPO/tests/lib.sh"

suite "skills build"

OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
AETHER_SKILLS_OUT="$OUT/skills" bash "$REPO/scripts/build-skills.sh" >/dev/null

# ── Inventory ────────────────────────────────────────────────────────────────

count=$(find "$OUT/skills" -name SKILL.md | wc -l | tr -d ' ')
assert_eq "17" "$count" "all seventeen skills are generated"

missing=""
for f in "$OUT"/skills/*/SKILL.md; do
  grep -q '^name:' "$f" || missing="$missing $(basename "$(dirname "$f")"):no-name"
  grep -q '^description:' "$f" || missing="$missing $(basename "$(dirname "$f")"):no-description"
done
assert_eq "" "$missing" "every skill carries name and description frontmatter"

# name: must equal the directory — a skill that violates this is invisible to
# agents routing on the Agent Skills spec.
mismatched=""
for f in "$OUT"/skills/*/SKILL.md; do
  d=$(basename "$(dirname "$f")")
  grep -q "^name: $d\$" "$f" || mismatched="$mismatched $d"
done
assert_eq "" "$mismatched" "skill name matches its directory"

# ── Description routing contract ───────────────────────────────────────────
# A description that says only what a skill is for gives a router half a
# signal: third-party skills installed alongside aether overlap several of
# these (code-review vs critique-diff, address-pr-feedback vs draft-pr), so
# every description must also say what the skill is NOT for, and must stay
# long enough to carry that signal. Extract the folded block between
# `description:` and the next frontmatter key.

desc_block() { # <file> — description body on stdout
  awk '/^description:/{on=1;next} on && (/^[a-z_-]+:/ || /^---/){on=0} on' "$1"
}

no_negative=""
too_short=""
for f in "$OUT"/skills/*/SKILL.md; do
  d=$(basename "$(dirname "$f")")
  desc_block "$f" | grep -q 'Do not use' || no_negative="$no_negative $d"
  n=$(desc_block "$f" | wc -c | tr -d ' ')
  [ "$n" -ge 120 ] || too_short="$too_short $d:$n"
done
assert_eq "" "$no_negative" "every description carries a negative trigger"
assert_eq "" "$too_short" "every description is at least 120 characters"

# ── The port steps, one assertion each ──────────────────────────────────────

# $ARGUMENTS is Claude Code substitution; other agents would pass it through
# literally and the skill would parse nothing.
residue=$(grep -rl '\$ARGUMENTS' "$OUT/skills" || true)
assert_eq "" "$residue" "no \$ARGUMENTS placeholders survive the port"

# The user-invocable skills are the ones that surface as slash commands in the
# Vibe Code and Codex pickers; a frontmatter regression makes them
# model-selected only.
invocable=""
for s in draft-commit draft-pr draft-changelog draft-summary \
         critique-diff critique-pr critique-plan interview-pr address-pr \
         watch-pr draft-config sync-main flock-status flock-next; do
  grep -q '^user-invocable: true' "$OUT/skills/$s/SKILL.md" \
    || invocable="$invocable $s"
done
assert_eq "" "$invocable" "all fourteen commands stay user-invocable"

# On Claude Code the hooks make these calls safe to assume; elsewhere the CLI
# may be absent, so the generated text must degrade instead of failing.
diff_skill=$(cat "$OUT/skills/critique-diff/SKILL.md")
assert_contains "$diff_skill" \
  "aether review record --scope=staged 2>/dev/null || true" \
  "critique-diff records tolerate a missing aether CLI"
assert_contains "$diff_skill" \
  "aether plan status 2>/dev/null || true" \
  "critique-diff plan discovery tolerates a missing aether CLI"
assert_contains "$diff_skill" \
  "aether-fix" \
  "critique-diff keeps the structured fix-block format through the port"
plan_skill=$(cat "$OUT/skills/critique-plan/SKILL.md")
assert_contains "$plan_skill" \
  "aether plan status 2>/dev/null || true" \
  "critique-plan plan discovery tolerates a missing aether CLI"
assert_contains "$plan_skill" \
  "aether plan path 2>/dev/null || true" \
  "critique-plan plan pointer tolerates a missing aether CLI"

# The critic definitions live in ~/.claude/commands on Claude Code; on any
# other agent that path does not exist, so the sibling skill is checked first.
pr_skill=$(cat "$OUT/skills/critique-pr/SKILL.md")
assert_contains "$pr_skill" \
  "critique-diff/SKILL.md" \
  "critique-pr reads its critic definitions from the sibling skill"
assert_contains "$pr_skill" \
  "Plan coverage" \
  "critique-pr keeps the plan-coverage pass through the port"

# The fragment prose is pinned in the command file by test_install; the port
# to the portable skill is perl patches, and nothing else would notice a patch
# that dropped it. The generic checks (name, frontmatter, $ARGUMENTS) cannot
# see content, only structure.
assert_contains "$(cat "$OUT/skills/draft-changelog/SKILL.md")" \
  "changelog.fragments" \
  "the fragment model prose survives the port"

# address-pr's two load-bearing behaviours: thread state comes from GraphQL
# (REST cannot see resolved threads), and nothing is posted without --post.
address_skill=$(cat "$OUT/skills/address-pr/SKILL.md")
assert_contains "$address_skill" \
  "reviewThreads" \
  "address-pr reads thread state through GraphQL"
assert_contains "$address_skill" \
  "without it nothing leaves the session" \
  "address-pr keeps its draft gate through the port"
assert_contains "$address_skill" \
  "Never one \"PR feedback\" blob" \
  "address-pr keeps the slice-per-change commit rule"

# watch-pr's merge gate is the safety contract; a port that dropped it would
# turn --merge into an unconditional green-light.
watch_skill=$(cat "$OUT/skills/watch-pr/SKILL.md")
assert_contains "$watch_skill" \
  "APPROVED" \
  "watch-pr requires an approved reviewDecision"
assert_contains "$watch_skill" \
  "current" \
  "watch-pr requires the review record to cover the current head"
assert_contains "$watch_skill" \
  "not used" \
  "watch-pr refuses the blocking --watch form"

# The two rules are not user-invocable: the model picks them when the
# situation matches, which is the whole difference between a command and a rule.
for rule in sync-docs bonsai-first; do
  if grep -q '^user-invocable:' "$OUT/skills/$rule/SKILL.md"; then
    fail "$rule stays model-selected (no user-invocable flag)"
  else
    pass "$rule stays model-selected (no user-invocable flag)"
  fi
done

summary
