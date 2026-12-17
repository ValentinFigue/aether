# aether

Checkpoints for coding agents. aether makes an agent stop at the four moments a careful colleague would — before implementing, while editing, before committing, before pushing — and gives each one a command that does the checking.

| | |
|---|---|
| [The problem](#the-problem) · [Does it hold up](#does-it-hold-up) · [Quick start](#quick-start) | why, whether to believe it, and getting it running |
| [Agents](#agents--what-works-where) | Claude Code, Vibe Code, Codex — what is identical, what differs |
| [How it works](#how-it-works) · [Configuration](#configuration) · [Trust](#trust) | the part you touch daily |
| [Monorepos](docs/monorepos.md) · [`aether check`](docs/monorepos.md) | one declarative place a repo says how to test itself |
| [Commands](#commands) · [The development workflow](docs/workflow.md) | what to run, and when |
| [CLI reference](docs/cli-reference.md) · [Strict mode](#strict-mode) · [Bypass](#bypass) | reference |
| [Roadmap](ROADMAP.md) · [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md) | where the project is going, and how to help |

---

## The problem

A coding agent — Claude Code, Vibe Code, Codex — will write code, commit it,
and open a PR without stopping to check anything, and it is very good at making
that look finished. The failure mode is not bad code. It is that **nothing
interrupts at the points where a human would.**

You ask for rate limiting on an API. Same request, both columns:

| | without aether | with aether |
|---|---|---|
| **plan** | — | `/critique-plan` → 🔴 an in-process counter does nothing behind a load balancer |
| **edit** | `sed -i s/RateLimit/Limiter/ *.py` — misses the re-export in `api/__init__.py` | bonsai: *use `pyrename`, sed misses re-exports* |
| **commit** | `"add rate limiting"` | `/critique-diff` → 🔴 the limit is never released when the handler raises |
| **push** | pushed, unreviewed | the review you skipped, named — in full, and on its own |
| **PR body** | `"add rate limiting"` | `/draft-pr` writes it from the diff, so it names the Redis dependency you added |

Left column: you find out in review, three days later, or in production. Right
column: at the point where fixing it is a sentence, not a revert.

Each checkpoint is a slash command you can run yourself on any agent, plus — on
Claude Code, the one of the three with a hook surface — a hook that reminds you
when you forget. [Agents](#agents--what-works-where) covers exactly what that
difference means on each one.

**Everything the hook does is advice.** It prints; the command then runs. Pushing
unreviewed code and committing to a path you marked critical are the two verdicts that
print in full and alone — nothing else shares the output with them — but they do not
stop the command, and `# aether:skip` silences the rest for one call. A `PreToolUse`
hook can only stop a tool call by exiting 2, and aether never does: one corrupt gate
file would otherwise lock you out of every command you type.

**Unless you turn strict mode on**, in which case those two verdicts become a permission
prompt — and the agent cannot answer it, you do. See [Strict mode](#strict-mode) and
[Bypass](#bypass) for what that is and is not worth.

### Does it hold up

A tool that tells you to check your work should be checkable. **Over a thousand
assertions across the suite's test files, plus an acceptance layer** that covers what a
unit test cannot: nine hostile
hook payloads where none may exit 2 or write to stderr, `--dry-run` leaving `$HOME`
byte-identical, four consecutive installs producing identical state, and an upgrade from
the previous release with no dangling hooks. The hook's cost is measured against that
release rather than an absolute budget, so a loaded machine cannot raise a false alarm.

It runs on itself. [This repo's own `.aether/config`](.aether/config) extends
`critical_paths` with `hooks/|bin/aether`, because a two-line change there has a blast
radius unrelated to its size — which is the argument the tool makes, applied to the tool.
[Tests](#tests) has the detail.

---

## What it installs

| Plugin | Stage | What it does |
|---|---|---|
| [whetstone](plugins/whetstone/) | Plan | Gates commits when a plan exists but hasn't been critiqued with `/critique-plan` |
| [bonsai](plugins/bonsai/) | Build | Nudges toward AST tools (pyrename, tsmove, pyfindrefs) instead of sed/grep/mv on source files |
| [splice](plugins/splice/) | Integrate | `/sync-main` merges the base branch into the working branch, resolves the conflicts by reading both sides' intent, verifies, and never pushes. No hook, no gate — it runs when you ask |
| [temper](plugins/temper/) | Review | Calls out large or critical-path commits and unreviewed pushes, unbudgeted and on their own; `/critique-pr` reviews a whole PR before merge |
| [cairn](plugins/cairn/) | Ship | Nudges toward `/draft-commit`, `/draft-pr`, and `/draft-changelog` at every git boundary; `/draft-pr --apply` pushes the description to the PR |
| [murmuration](plugins/murmuration/) | Swarm | `/flock-next` turns the top ready plan file into a headless coding session in its own worktree — the session commits, the wrapper pushes and opens the PR; `/flock-status` reports the flock, parking notes and all. The `swarm-shepherd` skill supervises: intake, launch, the status mirror, the digest, close-out. No hook, no gate — it runs when you ask |
| [trellis](plugins/trellis/) | Setup | `/draft-config` surveys the repo and writes the config the other five read. No hook, no gate — it runs when you ask |

And underneath all seven, the part that is useful with no gates installed at all:
**[one declarative place where a repo says how to test, lint, typecheck and build
itself](#configuration)** — per toolchain in a monorepo, with per-key provenance, behind
a direnv-style content-hash [trust boundary](#trust). `aether check` is the single point
that runs any of it, which is what lets the critics *measure* instead of guess.

---

## Quick start

```bash
git clone https://github.com/ValentinFigue/aether && cd aether
bash install.sh --claude --global --claude-md --vibe --codex
```

Agents are named, never defaulted — at least one of `--claude`, `--vibe` or
`--codex` is required, so no agent is silently the assumed one. Pick any
subset. `--claude` installs the hooks, gates and slash commands; `--claude-md`
adds the rules block; `--vibe` and `--codex` add the skills and the AGENTS.md
block for those agents, in every project on the machine.

Then once per repository — trellis reads your CI workflows and git history and
writes the config the critics use:

```bash
cd ~/your-project
/draft-config     # writes .aether/config: your test command, lint, git conventions
aether trust      # review what it found, then let the critics run it
```

That is the whole setup. The commands are there when you want them, in any
agent's picker: `/critique-plan`, `/critique-diff`, `/draft-commit`, `/draft-pr`.
On Claude Code the hooks nudge at each checkpoint as well.

```bash
bash install.sh --claude                        # Claude Code, this project only
bash install.sh --claude --global --no-bonsai   # skip the one plugin needing uv/node/npm
bash install.sh --vibe --codex                  # just Vibe Code and Codex
bash install.sh --claude --global --dry-run     # print every step, change nothing
```

**Keep the clone.** bonsai registers its MCP servers by absolute path into it, so
moving or deleting the clone breaks them — re-run `install.sh` from the new location.

Needs `bash` and one of `python3`/`node`/`jq`; bonsai also needs `uv`, `node` and
`npm`, and is skipped with an explanation if they are missing. There is no
`curl | bash` — the installer copies files out of the clone, so piping it could
never have worked.

---

## Agents — what works where

Claude Code, Vibe Code and Codex get the same discipline: the same commands,
the same critics inside them, the same config, the same `aether trust`. What
differs is the surface each agent gives an installer — and therefore what can
be automatic.

| | Claude Code | Vibe Code | Codex |
|---|---|---|---|
| Install | `bash install.sh --claude --global --claude-md` | `bash install.sh --vibe` | `bash install.sh --codex` |
| Commands arrive as | slash commands, `~/.claude/commands/` | user-invocable skills, `~/.vibe/skills/` | skills, `~/.codex/skills/` |
| Discipline block | `CLAUDE.md` | `~/.vibe/AGENTS.md` | `~/.codex/AGENTS.md` |
| bonsai's MCP tools | registered by the installer | register in `config.toml` yourself | register in `config.toml` yourself |
| Gates — the automatic nudges | yes | not yet | not yet |
| Strict mode | yes | — | — |
| Bypass markers | enforced | inert | inert |

The fourteen portable skills:

- **critics** — `critique-plan` (whetstone), `critique-diff`, `critique-pr`, `interview-pr`, `address-pr` (temper)
- **drafts** — `draft-commit`, `draft-pr`, `draft-changelog`, `draft-summary`, `watch-pr` (cairn)
- **integrations** — `sync-main` (splice)
- **setup** — `draft-config` (trellis)
- **rules** — `sync-docs` (temper), `bonsai-first` (bonsai)

The twelve critics, drafts and integrations are `user-invocable`, so they surface
as slash commands in every agent's picker; the two rules are picked by the
model when the situation matches. They are the open
[Agent Skills](https://agentskills.io) format, built by
[`scripts/build-skills.sh`](scripts/build-skills.sh) from the command files
under `plugins/` — the same one-source-of-truth model as every other install
output, so `.agents/skills/` is gitignored exactly like `.claude/commands/`:
the committed truth is `plugins/`, and `install.sh --vibe` / `--codex`
(through [`scripts/install-skills.sh`](scripts/install-skills.sh)) rebuild on
every install rather than copying a possibly-stale checkout. Bodies are
unchanged in substance: every config read degrades to its documented defaults
when the CLI is absent — the one write path, `draft-config`'s
`aether config set`, needs the CLI and says so — so the skills work on a
machine where aether's Claude Code half was never installed.

Both new targets honour `$VIBE_HOME` / `$CODEX_HOME`. The AGENTS.md block is
spliced with the same `aether` sentinels the CLAUDE.md block uses, so a
re-install replaces it and `uninstall.sh --vibe` / `--codex` strips exactly
what was written, leaving any prose of your own in AGENTS.md untouched.
[`AGENTS.md`](AGENTS.md) at this repo's root is the same discipline block,
read by Vibe Code and Codex when working in the aether repo itself.

### What behaves differently

**Nothing interrupts on Vibe Code or Codex.** The gates are a `PreToolUse`
surface, and today that surface belongs to Claude Code. On the other agents
the discipline is the AGENTS.md block: the agent runs `critique-plan` before
implementing or `critique-diff` before committing because its instructions say
to, not because a hook made it. The difference is who remembers — the hook,
or the agent reading its AGENTS.md.

**Bypass markers do nothing outside Claude Code.** There is no hook to
silence; not invoking the critic is the same decision, made directly. See
[Bypass](#bypass).

**Plan mode is a Claude Code concept**, so whetstone's "a plan exists but has
not been critiqued" gate has nothing to read elsewhere. `critique-plan` runs
on whatever plan you present, wherever it lives, and its findings still land
in the plan and in `.aether/out/CRITIQUE.md`.

**bonsai's MCP tools need registering once** on the other agents: add the two
servers from [plugins/bonsai/.mcp.json](plugins/bonsai/.mcp.json) to the
agent's `config.toml` under `mcp_servers`. Without them, `bonsai-first` says
so and falls back to text tools, stating the risk.

**`aether check`, config and trust are agent-neutral.** The CLI is bash and
the skills call it the same way everywhere, so the measurement pass — real
test, lint and typecheck results inside the critics — works on all three.

---

## How it works

Three moving parts, and each has one job.

### 1. A manifest per plugin — what it ships

`plugins/<name>/aether.plugin` declares everything a plugin puts on your machine:
its slash commands, its hooks, its CLI, its skills, its MCP servers, the
permissions it needs, its CLAUDE.md block, and its config schema.

```
name: cairn
scopes: local global
commands: draft-commit.md draft-pr.md draft-changelog.md draft-summary.md
legacy_commands: cairn-commit.md cairn-pr.md ...
hook.1: PreToolUse  | Bash              | hooks/enforce-cairn.sh | suite_owned
hook.2: PostToolUse | Bash\|Write\|Edit | hooks/post-cairn.sh
cli: cairn
permissions: Bash Read Write

config.style.default: conventional
config.style.doc:     Commit format — Conventional Commits, or a plain subject
config.style.used_by: /draft-commit
```

The format is `key: value`, not JSON, deliberately: bash parses it with no
interpreter, so a machine without python3, node or jq still gets its commands,
CLI and templates installed. Only the `settings.json` steps need one.

### 2. The engine — how it gets installed

`bin/aether` reads those manifests and performs five operations: copy a file,
copy a tree, symlink, upsert a JSON key, splice a sentinel block. Two escape
hatches cover the rest — `build` for bonsai's `uv`/`npm` step, and `link` for
the assets it points at the clone instead of copying.

**Uninstall is the same engine reading the same manifest in reverse.** That is
the point of the design: install and uninstall cannot disagree, because there is
only one description of what exists.

`install.sh` and every `plugins/*/install.sh` are one-line wrappers around it.

### 3. The suite hook — how the gates run

`enforce-suite.sh` is a dispatcher with no rules of its own. It sources each
plugin's gate from `gates/` and calls the `gate_<plugin>` function it defines,
so a rule lives in exactly one file whether the plugin runs standalone or under
the suite.

It also sources `aether-config.sh`, the single config parser, which the CLI
shares. There were six independent parsers of the same format before it, and two
of the four plugin copies were missing `head -1` — so a duplicated key resolved
to a multi-line value in half the suite.

```
manifests  ──▶  bin/aether (engine)  ──▶  ~/.claude/commands/
                     │                    ~/.claude/settings.json
                     │                    ~/.claude.json  (MCP)
                     └──────────────────▶ <root>/hooks/enforce-suite.sh
                                          <root>/hooks/gates/enforce-*.sh
                                          <root>/hooks/aether-config.sh
```

### Adding a plugin

Write a manifest and put the assets beside it. There is no installer to write —
`aether install <name>` and `aether uninstall <name>` work from the manifest
alone, and the plugin appears in `aether status` because it exists.

[trellis](plugins/trellis/) is the proof: a manifest and one command file, with
no `install.sh` and no `uninstall.sh`. If the engine needed one, trellis could
not be installed at all, which is asserted in the test suite.

---

## What changes in your environment

Two directories, and the split between them is the rule: **`.claude/` is what
Claude Code reads; `.aether/` is what aether owns.** Both scopes have the same
shape — `~/.aether/` globally, `.aether/` in a project.

```
<root>/config       your settings, one [section] per plugin
<root>/rules.md     prose for the critics
<root>/hooks/       enforce-suite.sh · gates/ · aether-config.sh
<root>/out/         CRITIQUE.md · TEMPER.md
<root>/manifest     what the installer put here
```

In `.claude/`, which belongs to Claude Code: one `PreToolUse` entry in
`settings.json` (matcher `Bash\|Write\|Edit\|MultiEdit\|ExitPlanMode`, the union of
every `suite_owned` matcher the manifests declare), the permissions each
installed plugin declares, the slash commands, and the CLAUDE.md block with
`--claude-md`. bonsai's MCP servers go in `~/.claude.json`. The `aether` binary
goes in `~/.local/bin/`. `$AETHER_HOME` overrides the global root.

`settings.json` and `CLAUDE.md` are copied to `.bak` before the first change.
Per-plugin `PreToolUse` hooks are removed on install, since `enforce-suite.sh`
supersedes them — but `PostToolUse` hooks are not, because the suite hook has no
equivalent for them.

### Upgrading from 1.0.0

`aether install` migrates on the way past: four `<plugin>.config` files per scope
become one sectioned `config`, `whetstone.config.md` and any `pr.rules_file` become
`rules.md`, and `.claude/plans/{CRITIQUE,TEMPER}.md` move to `out/`. Every old file
is copied to `.bak`, the pass is idempotent, and where both exist the **new** value
wins. `aether migrate` runs it alone. Until you migrate the old files are still
*read* when the new one has no value for a key.

---

## Configuration

One file per scope, sectioned, plain text. `~/.aether/config` globally,
`.aether/config` in a project — `/draft-config` writes it for you.

```
enabled: true

[project]            # things to RUN — this is what makes the critics measure
test:      uv run pytest
lint:      uvx ruff check
typecheck: npx tsc --noEmit

[git]                # things to WRITE — house rules for commits and PRs
scopes: api, web, infra
ticket: TK-[0-9]+

[temper]
auto_nudge_lines: 200
critical_paths:   *auth*|*token*|migrations/|*.sql     # pipe-separated

[cairn]
style: conventional
changelog.fragments: dir          # dir | unreleased | none — the changelog model
changelog.fragments_dir: changelog.d/
```

Keys outside a section are suite-wide. Sections named after a plugin hold its
settings. The two that describe the repository split on a clear line: **`[project]`
is things to run, `[git]` is things to write.**

| `[project]` | effect |
|---|---|
| `test` | Coverage runs your suite and quotes real failures instead of reading the diff |
| `lint` · `format` · `typecheck` | Correctness reports actual violations with file and line |
| `build` | `/critique-pr` confirms the branch still builds |
| `coverage` · `coverage_min` | Coverage compares a number against a threshold |

| `[git]` | example | effect |
|---|---|---|
| `scopes` · `types` | `api, web` | `/draft-commit` picks from your real ones instead of inventing |
| `ticket` | `TK-[0-9]+` | pulled from the branch into the subject; `/critique-pr` flags a PR without one |
| `trailers` | `Signed-off-by` | always emitted |
| `base` | `main` | `/draft-pr` stops auto-detecting |

### How the layers override

Global, then project, then flags — resolved **per key**, so a project that sets one
threshold keeps the global value of every other:

```
global   [temper] auto_nudge_lines: 200      resolved  auto_nudge_lines: 400  (project)
                  severity: red, yellow                severity: red, yellow  (global)
project  [temper] auto_nudge_lines: 400
```

### Knowing what to change

The schema lives in each plugin's manifest, so a key is documented by being
declared — and `aether config show` answers "if I change this, what happens?":

```
$ aether config show temper
[temper]
  auto_nudge_lines     400            project · .aether/config:14
      Nudge before a commit whose staged diff exceeds this many lines
      used by: enforce-temper.sh
  severity             red, yellow    global · ~/.aether/config:6
```

`aether config doctor` catches what hand-editing produces — a typo is otherwise
silently ignored, the default applies, and the setting appears to do nothing:

```
$ aether config doctor
  ✗ [temper] auto_nudge_line — unknown key  (.aether/config:14)
      did you mean auto_nudge_lines?
  ! [project] lint: git ls-files | xargs shellcheck
      not on PATH: shellcheck — that step will be skipped
```

It checks every command position, not just the first word: `git ls-files | xargs
shellcheck` starts with `git`, so checking one word would report nothing while
shellcheck was silently skipped.

Anything that writes a config emits the doc line as a comment above each key, so
the file explains itself. [This repo's own `.aether/config`](.aether/config) is the
worked example — every value records where it came from, and two keys are
deliberately *unset* with a note on why the obvious value would be wrong.

### Plans and their critiques

`/critique-plan` records its findings **inside the plan**, behind a marker holding a
hash of the plan with that block removed:

```markdown
<!-- aether:critique sha=3f9a1c… date=2026-07-30 blockers=0 -->
## Critique
…
<!-- /aether:critique -->
```

The plan file is the only thing writable in plan mode, so it is the only place a
critique made there can go — and a per-plan record means critiquing one plan no longer
satisfies the gate for every other. Re-saving a plan keeps its critique valid; adding a
section does not.

```
$ aether plan status
  plan:   .aether/plans/rate-limiting.md
  ! the plan changed after its last critique   fix: /critique-plan
```

The plan's **closing state** lives in the same file. A review whose plan-coverage pass
walked every section and found each landed appends one more line — behind a marker the
hash above excises, so closing a plan does not reopen its critique:

```markdown
<!-- aether:plan-state done date=2026-12-20T10:00Z -->
```

```
$ aether plan status
  plan:   .aether/plans/rate-limiting.md
  ✓ critiqued, and current
  ✓ done — every section landed (2026-12-20T10:00Z)
```

A plan with uncovered sections gets no marker and stays open past its PR — visible,
not lost.

whetstone nudges when you present the plan, on the first source write, and at
`git commit` — once per uncritiqued plan, not once per project. Leaving plan mode is
the one place it is structurally incapable of interfering: that branch prints and
returns 0 unconditionally.

### Monorepos — `[project:<path>]`

`[project]` assumes one test command for one tree; a monorepo gets one area per
toolchain, files map to areas by longest path prefix, and `aether check` is the only
thing that runs them — so trust has one enforcement point. Areas, command-key
inheritance, and `aether migrate` folding a subfolder install in:
[docs/monorepos.md](docs/monorepos.md).

### Trust

A project's config can set thresholds the moment you clone it; none of that can
execute anything. Two things can, and both wait for you:

| | why it waits |
|---|---|
| `[project]` commands | a critic would execute them |
| `rules.md` prose | it reaches a critic's context — an injection vector with no log |

Until you trust a project those two are ignored, global config and prose are used
instead, and **the critic says so in its report**. `aether trust` prints the
commands and the prose *before* recording anything:

```
$ aether trust
Trusting /Users/you/Code/thing
  Commands the critics would run:
    test        uv run pytest
  Prose that would reach a critic (.aether/rules.md, 4 line(s)):
    [critique-diff]
    We use event sourcing — flag anything that bypasses the event log.
```

Trust is a content hash, so **hand-editing either file asks again** — loudly,
rather than silently falling back to global. `aether config set` re-hashes
automatically, because you made the change through the tool. That asymmetry is
direnv's model and the reason it is safe. Global config and prose are always
trusted: you wrote them.

### `rules.md` — prose for the critics

Free text beside the config, one section per command. Prose **concatenates**
global-then-project rather than overriding — losing your global writing rules
because a repo added a line would be the wrong default.

```markdown
[all]
This is a bash project. Prefer POSIX-compatible constructs.

[critique-diff]
We use event sourcing — flag anything that bypasses the event log.
```

---

## Commands

Eight slash commands. Every one reads its defaults from config, and every one
takes flags that override config for that run.

### Plan — whetstone

```bash
/critique-plan                      # three critics: impl, arch, risk
/critique-plan --only=impl,arch     # just those two
/critique-plan --skip=risk          # all defaults except one
/critique-plan --severity=red       # only blockers
/critique-plan --off                # skip it this once
```

Four more critics are opt-in because they are not always relevant: `testing`,
`complexity`, `api`, `cost`. Ask for them by name — `/critique-plan --only=impl,api`.

The findings are written **into the plan**, behind an `aether:critique` marker — the
only file plan mode lets anything write, and the record the gate reads
([Plans and their critiques](#plans-and-their-critiques)). The same report is also
appended to `.aether/out/CRITIQUE.md` with a date header, which accumulates a history
across plans. A 🔴 means don't start implementing yet.

### Build — bonsai

bonsai has no slash command. It is 13 MCP tools plus a gate that notices when you
reach for `sed` on a `.py` file:

```
python (8)      pyrename · pymove · pymovesymbol · pysignature
                pyfindrefs · pycallers · pyfindunused · pygrep
typescript (5)  tsrename · tsmove · tsmovesymbol · tssignature · tsfindrefs
```

Ask for the operation and Claude picks the tool: *"rename `parse_config` to
`load_config` everywhere"* uses `pyrename`, which follows re-exports and aliased
imports that a text replace silently misses. Always dry-run a mutating tool first.

### Review — temper

```bash
/critique-diff                      # five critics over the staged diff
/critique-diff --diff=all           # staged + unstaged
/critique-diff --target=src/auth.py # one file
/critique-diff --only=correctness,risk
/critique-diff --severity=red,yellow
/critique-diff --fix                # apply the mechanical findings, unstaged

/critique-pr                        # the PR for the current branch
/critique-pr --pr=42
/critique-pr --severity=red         # blockers only, before merging

/interview-pr                       # interactive review: walked through the PR
/interview-pr --post                # …posting each agreed change as it is agreed
/interview-pr --comment             # agreed changes as plain comments, not verdicts
/interview-pr --no-post             # drafts only; no posting, no asking at the end

/address-pr                         # resolve every reviewer comment, plan first
/address-pr --post                  # …posting the approved replies in-thread
/address-pr --no-fix                # gather, plan and draft; implement nothing

/watch-pr                           # poll CI to its end, then alert
/watch-pr --merge                   # …or merge once green, approved, and covered
/watch-pr --interval=60 --timeout=20
```

The five critics are Correctness, Design, Risk, Coverage and Documentation — the last
asking whether any sentence describing a behaviour this diff changes is still true.
`/critique-pr` adds a sixth that only makes sense for a PR: whether the description
still matches the code. An *omitted* change is weighted above an inaccurate one — a reviewer who
trusts the description will not go looking for what it does not name.

`/critique-diff --fix` applies the mechanical half of the report — findings that carry
a structured block naming the file, line, exact current text and exact replacement —
to the working tree unstaged, prints the applied diff and runs `aether check` over the
touched files. A block exists only when the edit needs no decision; judgment findings
stay prose, and a 🔴 is never auto-applied: the gate owns blockers. The commit stays
the user's either way.

Both review commands also run a **plan-coverage pass** over the plan the gate already
tracks (`aether plan status`): one evidence line per section — landed, partially
landed, not landed, not assessable — a 🟡 per uncovered section, a 🔴 only for a
section silently dropped, and, when every section is landed, the plan's closing
marker, which `aether plan status` renders as done
([Plans and their critiques](#plans-and-their-critiques)).

`/interview-pr` is for the PRs those one-shot reviews fail on: too complex to follow,
so the review collapses into "5K changes: LGTM". It walks the reviewer through the
PR area by area — data model, data flows, component APIs, core logic — explains each
important decision, and asks their opinion one question at a time. Every agreed
change request is drafted as a PR comment with context, shown to the reviewer as it
is written, and nothing reaches the PR until the end of the interview, when the
reviewer is asked which drafts to post — all, some, or none.

`/address-pr` is the loop after those reviews: it gathers every comment on the PR —
threads with their resolution state, so resolved and outdated ones are skipped and
named, not re-addressed — maps each actionable one to a change, groups them into
conventional commits (never a "PR feedback" blob), and presents that plan for approval
before touching anything. The replies it drafts are one or two lines in the PR author's
own voice, matched from their past comments, and nothing is posted without `--post`.

`/watch-pr` owns the wait between review and merge: bounded polls of `gh pr checks`
(never the blocking `--watch` form), triage that reads the failed logs and looks for
the root cause, fixes pushed through the normal gates when in reach — and an alert by
default. Merging needs an APPROVED reviewDecision, a review record that covers the
*current* head, and an explicit `--merge` for that PR; a timeout is an alert, not a
verdict.

With `[project]` set and the repo trusted, Correctness and Coverage run your real
tooling and quote real failures. Without it they read the diff and say so.

### Ship — cairn

```bash
/draft-commit                       # message from the staged diff
/draft-commit --style=plain         # no Conventional Commits prefix
/draft-commit --raw                 # just the message, nothing else

/draft-pr                           # title + description from the branch diff
/draft-pr --apply                   # …and push it to the PR with `gh pr edit`
/draft-pr --apply --title           # also replace the title (opt-in)
/draft-pr --base=develop --pr=42
/draft-pr --walkthrough             # force the guided-tour section on
/draft-pr --no-walkthrough          # force it off

/draft-changelog --version=1.2.0    # range model: entry from the last tag to HEAD
/draft-changelog --from=v1.0.0 --to=HEAD
/draft-changelog                    # fragment project: the fragment to write now

/draft-summary                      # standup notes from the last day
/draft-summary --format=slack --from=v1.0.0
/draft-summary --format=paragraph --author=you@example.com
```

`--apply` is the one that writes to something outside your checkout. Everything
else prints and lets you paste.

### Setup — trellis

```bash
/draft-config                       # detect, ask about gaps, write .aether/config
/draft-config --global              # write ~/.aether/config instead
/draft-config --dry-run             # print what it would write
/draft-config --only=project,git    # just those sections
/draft-config --force               # overwrite keys you already set
```

Run this once per repo. It never runs what it detects — `aether trust` is a
separate, explicit step.

For one pass through a change — where each command earns its place, what the gates
notice on their own, and how the gates actually run — see
[docs/workflow.md](docs/workflow.md). The `aether` binary's own reference —
`aether doctor`, `aether docs`, config, trust, plans, reviews, and installing plugins
individually — is [docs/cli-reference.md](docs/cli-reference.md).

---

## Strict mode

Everything else is advice: the hook prints, and the command runs. Strict mode changes
that for temper's two strongest verdicts — an unreviewed push, and a commit touching
a path you marked critical. They become a permission prompt the agent cannot answer,
running on recorded review evidence rather than suspicion. The configuration, the
evidence model, and its deliberate limits: [docs/strict-mode.md](docs/strict-mode.md).

---

## Bypass

The gates are advice, not policy. One marker turns any of them off for one command —
`# aether:skip` for all gates, `# <plugin>:skip` for one — and it only counts as a
trailing comment, outside quotes. The full specification, including the threat model
of what a marker can and cannot be asked to do, is [BYPASS.md](BYPASS.md); the marker
table and parsing rules are summarized in [docs/strict-mode.md](docs/strict-mode.md).

---

## Tests

Two layers. The unit suite asserts behaviour; the acceptance script exercises the
things that only appear in a real install.

The unit files run in parallel — each builds its own throwaway HOME, so they
share nothing — and each file's output is captured and replayed in order once
the run ends, with a progress line per file as it finishes. `AETHER_TEST_JOBS=1`
restores the old serial run, one file at a time with output streamed as it goes.

```bash
bash tests/run.sh                  # the whole suite, ~2 min
bash tests/run.sh doctor           # one file
bash tests/run.sh config           # the config, trust and migration tests
bash tests/run.sh hookcost         # interpreter count, bypass precision, the budget
bash tests/run.sh rules            # what each gate's rule decides, case by case
AETHER_TEST_JOBS=1 bash tests/run.sh   # serial: one file at a time, output streamed
bash tests/run.sh --repeat 5       # everything five times — intermittent failures named at the end

bash tests/acceptance.sh           # end to end against a throwaway HOME, ~4 min
bash tests/acceptance.sh --full     # also build bonsai and handshake its MCP servers
bash tests/acceptance.sh --perf-only  # just what the hook costs per tool call
```

`acceptance.sh` covers what a unit test cannot: a path with spaces, nine hostile
hook inputs (none may exit 2, which would block the tool call, and none may write to
stderr), `--dry-run` leaving the home directory byte-identical with bonsai included,
four consecutive installs producing identical state, upgrading from the last release
with no dangling hooks, `aether doctor` clean both before and after that upgrade, and
the hook's per-tool-call cost measured **against that release** rather than an
absolute budget — so a loaded machine does not raise a false alarm. It never touches
your real `$HOME`.

Plain bash and python3, no packages. The unit suite covers dual-mode gate
equivalence (each gate behaves identically standalone and under the dispatcher),
bypass markers, fail-open on malformed input, per-key config resolution, trust,
migration, install idempotence, and uninstall.

---

## Roadmap

Deliberately short, and ordered by what is actually in the way — every item is a gap
someone has hit, not a feature idea. It lives in [ROADMAP.md](ROADMAP.md).

---

## Uninstall

```bash
# Remove the Claude Code suite: hook, gates and CLI (plugins remain installed)
bash uninstall.sh --claude --global

# Also remove the CLAUDE.md block
bash uninstall.sh --claude --global --claude-md

# Remove the Vibe Code and Codex skills + AGENTS.md blocks
bash uninstall.sh --vibe --codex
```

Or via the CLI: `aether uninstall global --claude-md`

The plugins stay installed and usable on their own; their slash commands and `PostToolUse` hooks are left in place. Remove them with `aether uninstall <name>`.

---

## License

MIT
