#!/usr/bin/env bash
# scripts/build-skills.sh — regenerate .agents/skills/ from the plugin sources.
#
# .agents/skills/ is generated output, not a second copy to maintain: each
# skill body lives once, under plugins/, and this script is its only writer —
# the same model the installer already uses ("generated from files that are
# already versioned under plugins/"), extended to the portable Agent Skills
# format (https://agentskills.io) that Vibe Code and Codex read. Like
# .claude/commands/, it is gitignored: the committed truth is plugins/, and
# scripts/install-skills.sh rebuilds on every install so a stale checkout
# cannot ship stale skills.
#
# What it does to each command file:
#   - prepends frontmatter (name, description, user-invocable, argument-hint)
#   - $ARGUMENTS       → "the invocation arguments"
#   - "the Bash tool"  → "the shell"
#   - aether CLI calls that would be fatal on a machine without aether →
#     tolerant (2>/dev/null || true), so the skill degrades to its documented
#     defaults rather than failing
#   - critique-pr reads its critic definitions from the sibling skill rather
#     than ~/.claude/commands
#
#   bash scripts/build-skills.sh   # write the portable skills (default:
#                                   .agents/skills/, gitignored; AETHER_SKILLS_OUT
#                                   overrides — install-skills.sh builds to a
#                                   throwaway directory)

set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
OUT="${AETHER_SKILLS_OUT:-$REPO/.agents/skills}"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
SK="$TMP/skills"

# The generic port: command file prose → agent-neutral prose.
GENERIC='
  s/\$ARGUMENTS/the invocation arguments/g;
  s/using the Bash tool/using the shell/g;
  s/Run these Bash commands/Run these shell commands/g;
  s/the Bash tool/the shell/g;
'

# Per-skill patches, layered on the generic port. Apostrophe-free by
# construction: they ride in single-quoted perl programs below.
PATCH_DIFF_RECORD='
  s/(aether review record --scope=staged)\s+#/$1 2>\/dev\/null || true  #/;
  s/# or --scope=all, or the ref you reviewed\n/# or --scope=all, or the ref you reviewed; skip if the aether CLI is not installed\n/;
  s/Skip it only if you reviewed nothing\./Skip it if you reviewed nothing or the aether CLI is not installed./;
'
PATCH_PR='
  s/- `~\/\.claude\/commands\/critique-diff\.md` \(global install\)\n- `\.claude\/commands\/critique-diff\.md` \(local install\)/- `critique-diff\/SKILL.md` next to this skill (`.agents\/skills\/critique-diff\/SKILL.md` in the aether repo)\n- `~\/.claude\/commands\/critique-diff.md` (global Claude Code install)\n- `.claude\/commands\/critique-diff.md` (local Claude Code install)/;
  s/(aether review record --scope=<base>)\s+#/$1 2>\/dev\/null || true  #/;
  s/(# the PR.s base branch, e\.g\. origin\.main)\n/$1; skip if the aether CLI is not installed\n/;
'
PATCH_PLAN='
  s/```bash\naether plan status\n```/```bash\naether plan status 2>\/dev\/null || true\n```/;
  s/`aether plan path`/`aether plan path 2>\/dev\/null || true`/;
'
# The plan-coverage pass in critique-diff discovers the plan with the same two
# calls, in one fence; portable readers must degrade to "no plan recorded".
PATCH_PLAN_COVERAGE='
  s/```bash\naether plan status\naether plan path\n```/```bash\naether plan status 2>\/dev\/null || true\naether plan path 2>\/dev\/null || true\n```/;
'

# command_skill <name> <src> [patch...] — frontmatter + ported body.
command_skill() {
  local name="$1" src="$2"; shift 2
  local d="$SK/$name"
  mkdir -p "$d"
  "fm_${name//-/_}" > "$d/SKILL.md"
  perl -0pe "$GENERIC" "$src" > "$TMP/body"
  local p
  for p in "$@"; do perl -0pi -e "$p" "$TMP/body"; done
  cat "$TMP/body" >> "$d/SKILL.md"
}

# ── Frontmatter ─────────────────────────────────────────────────────────────
# Description carries the routing: agents that follow the Agent Skills spec
# load a skill's body only after its description matches the situation.

fm_draft_commit() { cat <<'EOF'
---
name: draft-commit
description: >
  Draft a commit message from the staged diff (cairn). Use when the user asks
  to write, suggest, or improve a commit message, or before committing staged
  changes. Reads aether config for style, scans the diff for secrets, and
  prints the message without committing. Do not use for PR descriptions
  (draft-pr), changelog entries (draft-changelog), or summaries spanning
  several commits (draft-summary).
user-invocable: true
argument-hint: "[--style=conventional|plain] [--off]"
---

EOF
}

fm_draft_pr() { cat <<'EOF'
---
name: draft-pr
description: >
  Draft a PR title and description from the branch diff (cairn). Use when the
  user asks to write a PR description or is about to open a pull request.
  Honours .aether templates and rules, scans for secrets, and with --apply
  pushes the description to the PR via gh. Do not use for reviewing a PR
  (critique-pr, interview-pr) or for commit messages (draft-commit).
user-invocable: true
argument-hint: "[--base=<branch>] [--style=conventional|plain] [--apply] [--title] [--pr=<n>]"
---

EOF
}

fm_draft_changelog() { cat <<'EOF'
---
name: draft-changelog
description: >
  Draft a CHANGELOG entry from a commit range, from fragment files, or from
  the [Unreleased] section — whichever the config declares (cairn). Use when
  the user asks for release notes or a changelog entry, or, in a
  fragment-based project, when a user-visible change lands. Groups commits
  into Keep-a-Changelog sections from conventional subjects and prints the
  entry ready to paste; writes nothing. Do not use for a single commit
  message (draft-commit) or a status update (draft-summary).
user-invocable: true
argument-hint: "[--from=<ref>] [--to=<ref>] [--version=<semver>] [--style=conventional|plain]"
---

EOF
}

fm_draft_summary() { cat <<'EOF'
---
name: draft-summary
description: >
  Draft a standup, Slack, or prose summary of recent commits (cairn). Use when
  the user asks for a status update, standup notes, or a summary of recent
  work. Formats: standup bullets, a conversational Slack paragraph, or formal
  prose for reports. Do not use for changelogs or release notes
  (draft-changelog).
user-invocable: true
argument-hint: "[--from=<ref>] [--format=standup|slack|paragraph] [--author=<email>]"
---

EOF
}

fm_critique_diff() { cat <<'EOF'
---
name: critique-diff
description: >
  Critique a diff before commit or push (temper). Five severity-rated critics
  — correctness, design, risk, coverage, documentation — plus a secrets scan
  and an optional measurement pass via aether check. Use when the user asks to
  review, critique, or sanity-check a diff, staged changes, or the last commit.
  Do not use for an open PR (critique-pr, interview-pr), for a plan
  (critique-plan), or for explaining code with no diff involved.
user-invocable: true
argument-hint: "[--only=<critics>] [--skip=<critics>] [--severity=red,yellow] [--diff=staged|unstaged|all|<ref>] [--target=<file>] [--fix]"
---

EOF
}

fm_critique_pr() { cat <<'EOF'
---
name: critique-pr
description: >
  Critique an open PR before merge (temper). Temper's five critics plus a
  description-accuracy critic that checks the PR body against the diff, with
  CI state and an optional aether check measurement pass. Use when the user
  asks to review a pull request before merging. Do not use for uncommitted
  local changes (critique-diff), or to walk a reviewer through a PR
  interactively (interview-pr).
user-invocable: true
argument-hint: "[--pr=<n>] [--only=<critics>] [--skip=<critics>] [--severity=red,yellow]"
---

EOF
}

fm_interview_pr() { cat <<'EOF'
---
name: interview-pr
description: >
  Walk a reviewer through a PR interactively (temper). For complex PRs where a
  one-shot review collapses into LGTM: guides the reviewer area by area — data
  model, data flows, component APIs, core logic — explains each important
  decision, asks their opinion one question at a time, and drafts agreed change
  requests as PR comments with context, then asks which to post at the end.
  Nothing reaches the PR during the interview. Use when the user asks to be
  walked through or interviewed about a pull request. Do not use for a
  one-shot review (critique-pr) — explicit request only.
user-invocable: true
argument-hint: "[--pr=<n>] [--post] [--comment] [--no-post]"
---

EOF
}

fm_address_pr() { cat <<'EOF'
---
name: address-pr
description: >
  Resolve every reviewer comment on an open PR — gather the threads, plan
  the fixes, and draft short replies in the PR author's own words (temper).
  Use when the user asks to address, handle, or resolve PR feedback or review
  comments, or wants the replies drafted in their voice. The plan waits for
  approval before anything changes, and drafts are posted only with --post.
  Do not use to review a PR before merging (critique-pr), to walk a reviewer
  through one (interview-pr), or to watch its CI (watch-pr).
user-invocable: true
argument-hint: "[--pr=<n>] [--post] [--no-fix]"
---

EOF
}

fm_watch_pr() { cat <<'EOF'
---
name: watch-pr
description: >
  Watch an open PR's CI to its end — poll gh pr checks with bounded patience,
  triage failures and find their root cause, then alert, or merge when
  everything is approved (cairn). Use when the user asks to watch, wait for,
  or babysit CI on a pull request, or to merge once green with --merge
  given for that PR. Do not use to draft a PR description (draft-pr), to
  resolve reviewer comments (address-pr), or to review a PR (critique-pr).
user-invocable: true
argument-hint: "[--pr=<n>] [--interval=<sec>] [--timeout=<min>] [--merge] [--no-fix]"
---

EOF
}

fm_critique_plan() { cat <<'EOF'
---
name: critique-plan
description: >
  Critique an implementation plan before coding starts (whetstone). Runs
  implementation, architecture, and risk critics — optionally testing,
  complexity, API contract, and cost/ops — to surface blockers while they are
  still cheap. Use when the user asks to review or critique a plan before
  implementing it. Do not use for reviewing code, diffs, or PRs
  (critique-diff, critique-pr) — its subject is a plan that has not been
  implemented yet.
user-invocable: true
argument-hint: "[--only=<critics>] [--skip=<critics>] [--severity=red,yellow]"
---

EOF
}

fm_draft_config() { cat <<'EOF'
---
name: draft-config
description: >
  Survey the repository and write the aether config it implies (trellis).
  Detects test, lint, typecheck and build commands from CI and manifests, git
  conventions, and per-plugin defaults, then writes them with aether config set
  and asks about the gaps. Use when the user asks to set up or bootstrap aether
  for a project. Do not use to read a single config value — every skill
  degrades gracefully without config; this is the one-time bootstrap.
user-invocable: true
argument-hint: "[--global] [--dry-run] [--only=<sections>] [--force]"
---

EOF
}

fm_sync_main() { cat <<'EOF'
---
name: sync-main
description: >
  Merge the base branch into the current branch and resolve the conflicts
  (splice). Use when the user asks to merge main, update or sync the branch
  with main, or resolve merge conflicts. Reads both sides' intent from the
  three conflict stages and each side's commits, joins them, verifies through
  aether check, and commits the merge — never pushes. Do not use for reviewing
  a diff (critique-diff, critique-pr) or narrating an existing merge
  (draft-commit).
user-invocable: true
argument-hint: "[--base=<branch>] [--rebase] [--dry-run] [--abort] [--off]"
---

EOF
}

fm_flock_status() { cat <<'EOF'
---
name: flock-status
description: >
  Report on the flock — every queue item, every session, and the two
  warnings that need a human (murmuration). Use when the user asks for a
  swarm status, what is running, what was quarantined, or why an item was
  parked. Reads only local state and never writes. Do not use to launch an
  item (flock-next) or to draft a PR (draft-pr).
user-invocable: true
argument-hint: "[--off]"
---

EOF
}

fm_flock_next() { cat <<'EOF'
---
name: flock-next
description: >
  Launch the next swarm session — turn the top ready queue plan file into a
  headless coding session in its own worktree (murmuration). Use when the
  user asks to start, launch, or kick off the next swarm item. The session
  commits; the launcher — not the session — pushes the branch and opens the
  PR on a clean exit. Do not use to report on the flock (flock-status).
user-invocable: true
argument-hint: "[--dry-run] [--slug=<slug>] [--session-command=<cmd>]"
---

EOF
}

fm_bonsai_first() { cat <<'EOF'
---
name: bonsai-first
description: >
  Redirects structural code operations on Python and TypeScript files to the
  correct bonsai AST tool. Use before reaching for sed, grep, awk, or find on
  .py/.ts/.tsx files. Covers renaming, moving, finding references, signature
  changes, and dead-code detection. Requires the bonsai MCP servers
  (bonsai-py, bonsai-ts); if they are not configured, say so and fall back to
  text tools. Do not use for reading files or one-off text edits that do not
  change code structure.
---

EOF
}

# ── Build ────────────────────────────────────────────────────────────────────

cd "$REPO"

command_skill draft-commit    plugins/cairn/.claude/commands/draft-commit.md
command_skill draft-pr       plugins/cairn/.claude/commands/draft-pr.md
command_skill draft-changelog plugins/cairn/.claude/commands/draft-changelog.md
command_skill draft-summary  plugins/cairn/.claude/commands/draft-summary.md
command_skill critique-diff  plugins/temper/.claude/commands/critique-diff.md "$PATCH_DIFF_RECORD" "$PATCH_PLAN_COVERAGE"
command_skill critique-pr    plugins/temper/.claude/commands/critique-pr.md "$PATCH_PR"
command_skill interview-pr   plugins/temper/.claude/commands/interview-pr.md
command_skill address-pr     plugins/temper/.claude/commands/address-pr.md
command_skill watch-pr       plugins/cairn/.claude/commands/watch-pr.md
command_skill critique-plan  plugins/whetstone/.claude/commands/critique-plan.md "$PATCH_PLAN"
command_skill draft-config   plugins/trellis/.claude/commands/draft-config.md
command_skill sync-main       plugins/splice/.claude/commands/sync-main.md
command_skill flock-status   plugins/murmuration/.claude/commands/flock-status.md
command_skill flock-next     plugins/murmuration/.claude/commands/flock-next.md

# sync-docs already ships as a portable skill — body and frontmatter are one
# file, so the generated copy is a plain copy.
mkdir -p "$SK/sync-docs"
cp plugins/temper/skills/sync-docs/SKILL.md "$SK/sync-docs/SKILL.md"

# swarm-shepherd is the same: one file, written agent-neutral at the source
# (it must never name the plugin, so no port patches apply), copied verbatim.
mkdir -p "$SK/swarm-shepherd"
cp plugins/murmuration/skills/swarm-shepherd/SKILL.md "$SK/swarm-shepherd/SKILL.md"

# bonsai-first: body shared with the Claude skill; only the frontmatter differs
# (the Claude one pins allowed-tools to the bonsai MCP tools, which do not
# exist on a machine without the servers). Body from the shared heading down.
mkdir -p "$SK/bonsai-first"
fm_bonsai_first > "$SK/bonsai-first/SKILL.md"
awk '/^# Bonsai-first/{on=1} on' plugins/bonsai/skills/bonsai-first/SKILL.md \
  >> "$SK/bonsai-first/SKILL.md"

# ── Emit ─────────────────────────────────────────────────────────────────────

rm -rf "$OUT"
mkdir -p "$(dirname "$OUT")"
cp -R "$SK" "$OUT"
count=$(find "$OUT" -name SKILL.md | wc -l | tr -d ' ')
printf 'Generated %s skills in %s\n' "$count" "$OUT"
