# CLI reference

```
aether install [plugin...] [global] [--claude-md] [--no-bonsai] [--dry-run]
aether uninstall [plugin...] [global] [--claude-md]
aether status                            Plugin state, gates, clone, version
aether status --notes                    Nudges the hook's budget held back
aether doctor [--fix] [--deep]           Check the install against the manifests
aether docs                              Check the docs against the code and config
aether config show [section] [--values|--raw]
aether config explain <section>.<key>
aether config doctor                     Just the config and trust half
aether config set|unset <section>.<key> [value] [global]
aether config path|edit [global]
aether check [path...] [--all] [--raw]   Run this project's [project] commands
aether project for <file...>             Which monorepo areas those files touch
aether plan [status|path|hash]           The plan the gate sees, its critique state and its closing state
aether review [status|show|list|record]  Reviews: was it reviewed, and what did it say
aether plan critique [--history]         whetstone's critique for the plan the gate sees
aether trust [status|list|forget|prune]
aether rules                             The prose the critics will read
aether migrate                           Move a pre-1.0 layout into ~/.aether/
aether enable|disable [local|global]      All plugins
aether hook enable|disable <plugin>       Stop a gate loading at all
aether update                             git pull the clone, re-run the installer
aether version · aether help
```

`aether install` lays down the Claude Code surfaces. One level up,
`install.sh` requires at least one agent flag: `--claude` runs the engine
install, and `--vibe` / `--codex` are handled by
[`scripts/install-skills.sh`](../scripts/install-skills.sh) — portable skills
plus the AGENTS.md block for those agents, composing with any engine install:
`bash install.sh --claude --global --claude-md --vibe --codex` does all three.

Every plugin answers to its own name — `aether cairn status` — and the `cairn`,
`temper`, `whetstone` and `bonsai` binaries are 24-line shims that exec exactly
that, so there is one implementation.

A plugin's `config` subcommand takes the same verbs as `aether config` and resolves the
section from the schema, so you do not have to know which one a key lives in — including
the keys cairn declares under `[git]`:

```
cairn config set trailers Signed-off-by     ≡  aether config set git.trailers Signed-off-by
temper config set auto_nudge_lines 300      ≡  aether config set temper.auto_nudge_lines 300
```

`enable`/`disable` writes `enabled: false` for the gate to read; `hook
enable`/`disable` stops the gate being loaded. The soft mute is usually what you
want.

```
$ aether status
aether v1.8.0

  bonsai       enabled  MCP: bonsai-py bonsai-ts
  whetstone    enabled
  temper       enabled
  cairn        enabled
  trellis      enabled

  Suite hook: enforce-suite.sh registered (global)
  Gates:      4 loaded from /Users/you/.aether/hooks/gates
  Clone:      /Users/you/Code/aether
  Installed version: 1.8.0
```

## `aether doctor`

`status` says what is installed; `doctor` says what is wrong with it. Every check
compares the state on disk against what the manifests declare, and every finding
names its fix.

```
$ aether doctor
install (global)
  ✗ PostToolUse: ~/.local/share/cairn/post-cairn.sh is registered but does not exist
      Claude Code tries to run it on every matching tool call
      fix: aether doctor --fix
  ✗ post-cairn.sh is registered more than once — it fires once per registration
  ! 2 command(s) from a pre-1.0 install are still in the palette
  ✓ 14 manifest entries all present on disk
  ✓ permissions match what the installed plugins declare
  ✓ 4 gates parse
config
  ✗ [temper] auto_nudge_line — unknown key  (.aether/config:14)
trust
  ! 1 entry(ies) point at a directory that no longer exists
      fix: aether trust prune

3 problem(s), 2 warning(s).
```

It exists because every bug that mattered in 1.1.0 shared a shape: **the tool
reported success and had done nothing.** The engine registered no MCP servers for
six commits. An upgrade left a hook pointing into a deleted directory.
`post-cairn.sh` fired twice. All invisible from outside — in a tool whose job is
noticing problems.

`--fix` performs only the three repairs where the right action is unambiguous:
deregister a hook whose script is gone, drop a duplicate registration, prune dead
trust entries. Everything else prints the command. `--deep` also handshakes each
MCP server, which spawns `uv` and `node`.

## `aether docs`

`doctor` checks the install; `docs` checks what your documentation *claims*. Every defect
in the 1.5.0 documentation audit was found by hand, and most of them were mechanically
detectable — this is the mechanism, and it works in any repository, not just this one.

```
$ aether docs
README.md
  ✗ README.md:230  [temper] critical_paths is pipe-separated; this example is
                   space-separated and matches nothing
      fix: join the patterns with |
  ! README.md:88   [project] test runs this as `uv run --frozen pytest`
      the doc omits the wrapper, so following it skips what the wrapper does

1 problem(s), 1 warning(s) across 7 file(s).
```

Four families, in rough order of what they are worth:

| | |
|---|---|
| **Prose contradicting `[project]`** | Your config already declares how the repo really runs. A README saying `pytest` where the config says `uv run --frozen pytest` is what a new joiner follows on day one. Per area, so a monorepo command that is right for `web/` and wrong for `backend/` is caught |
| **Commands that do not exist** | `npm run X` with no such script, `make Y` with no such target, `bash scripts/z.sh` that moved |
| **Dead references** | Relative links, and `](#anchor)` against the headings actually in the file |
| **aether's own claims** | Config keys and values against the manifest schema, subcommands and flags against the engine, retired paths outside a migration note |

Deliberately narrow: **nothing is inferred.** Every check compares a documented string
against a declared or on-disk fact, because a checker that reports plausible-but-wrong
findings gets switched off within a week. Judgement — *is this sentence still true after
my change?* — belongs to the Documentation critic in `/critique-diff`.

Scope it with `[docs]`, and wire it into review with one line:

```
[docs]
paths:  README.md docs/ plugins/*/README.md    # default: *.md at the root, plus docs/
ignore: CHANGELOG.md                           # a changelog is meant to describe old behaviour

[project]
check.docs: aether docs
```

`aether check` runs any `check.<name>` key, and `/critique-diff` and `/critique-pr` call
`aether check` — so that one line puts the check in front of every review. It exits
non-zero on problems, so CI can use it too.

`[project]` commands are ignored until you run `aether trust`; without it the first
family cannot run, and `aether docs` says so rather than quietly checking less.

## Reading the critiques back

The critics write to `.aether/out/` and the files accumulate. One repository reached 21
reviews in 357 lines, at which point seeing the latest meant
`awk '/^# Review/{n++} n==21'`.

```
$ aether review list
.aether/out/TEMPER.md

  #    when               scope       🔴   🟡   🟢
  21   2026-07-31T12:04Z  all          0    1    4
  20   2026-07-29         —            0    0    0
   2   2026-05-07         —            0    1    3
   1   2026-05-07         —            0    1    5

  21 entries.  `aether review show <#>` for one of them.

$ aether review show          # the latest
$ aether review show 16       # one of them
$ aether review show --raw | glow -
```

`aether plan critique` does the same for whetstone, reading the block **inside the plan**
— the authoritative copy, and the one the gate hashes. It says so when the plan has
changed since the critique was written. `--history` reads the accumulated
`.aether/out/CRITIQUE.md` instead.

The plan's **closing state** lives in the plan file too: a review whose plan-coverage
pass found every section landed appends one line, `<!-- aether:plan-state done date=… -->`,
and `aether plan status` renders it — the marker is excised from the plan hash, so
closing a plan does not reopen its critique. A plan with uncovered sections gets no
marker and stays open past its PR.

Reports written from 1.8.0 carry a marker with a timestamp, the scope and the counts.
Older ones are still listed and shown, from their heading — they simply have no scope and
no time of day, which is why two reviews on the same day used to be indistinguishable and
why the number, not the date, is what you address.

# Installing plugins individually

You can install one plugin instead of all six. Each plugin's installer lives beside it:

```bash
aether install cairn global --claude-md
aether install temper whetstone global
bash plugins/cairn/install.sh global              # equivalent; a wrapper
```

**"Standalone" means one plugin's assets, not a machine without aether.** Every install
goes through the same engine, so it also lays down the `aether` CLI, `enforce-suite.sh`
and the shared `aether-config.sh` — the way an MCP server needs a host. The suite hook
is always the one registered; a plugin never registers a `PreToolUse` hook of its own,
because its manifest marks that hook `suite_owned` and the engine installs in suite mode
on every path. `--claude-md` is what controls whether the CLAUDE.md block is written.

What *is* standalone is the gate. Each one is a `gate_<plugin>` function in its own
file, so the same rule runs whether `enforce-suite.sh` sources it or the file is
executed directly — which is what the dual-mode equivalence tests assert.
