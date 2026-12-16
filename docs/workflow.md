# The development workflow

One pass through a change, and where each command earns its place.

## 1. Set the repo up — once

```bash
cd ~/Code/my-project
/draft-config            # writes .aether/config from CI, manifests, git history
aether config show       # read it back: values, sources, what each key does
aether trust             # review the commands, then allow the critics to run them
git add .aether/config .aether/rules.md && git commit -m "chore: add aether config"
```

Committing `.aether/config` is the point — it is a description of the project, so
your colleagues get the same thresholds and the same test command. `out/`,
`plans/` and `manifest` are per-developer and should stay ignored.

## 2. Plan, before writing anything

Describe the change; the agent proposes a plan (Claude Code writes it to
`.claude/plans/`, the other agents to `.aether/plans/`, the default). Then:

```bash
/critique-plan
```

🔴 findings mean the plan is wrong, not the code. Fixing a plan costs a
conversation; fixing the same problem after implementation costs a refactor.
On Claude Code, whetstone's gate enforces this at `git commit`: a plan on
disk with no critique newer than it produces a nudge. Elsewhere the AGENTS.md
block carries the same rule.

## 3. Build

Nothing to invoke. Ask for the change you want. Two things happen on their own:

- Reach for `sed`/`grep`/`mv` on a `.py`, `.ts`, `.tsx`, `.js` or `.jsx` file and
  bonsai's gate points at the AST tool that handles re-exports and aliased imports.
- After a rename-shaped edit, `post-bonsai.sh` re-checks references and says if
  something now dangles.

## 4. Review, before it leaves your machine

```bash
git add -p
/critique-diff           # Coverage runs your test command; Correctness runs lint and typecheck
```

Fix the 🔴s. 🟡 either gets fixed or written down. temper's gate speaks up on a
`git push` that has had no review, and on a commit touching a critical path — auth,
migrations, secrets, schemas — regardless of size. Those two are the only messages that
never share the output with another plugin. They do not stop the command.

## 5. Ship

```bash
/draft-commit            # reads the diff, not your memory of it
git commit -m "<paste>"
/draft-pr --apply        # opens or updates the PR description
```

Then, once the PR is open and CI has gone green — which is exactly when nobody
re-reads it:

```bash
/critique-pr             # the same five critics over the whole PR, plus description accuracy
```

Commits landed after the description was written? Then the description is the most
likely thing in the PR to be wrong, and that fifth critic is the one that matters.

## 6. Release

```bash
/draft-changelog --version=1.2.0
/draft-summary --format=slack --from=v1.1.0
```

## Bypassing, when the discipline is wrong

The gates are advice, not policy. One marker turns any of them off for one command:

```bash
git commit -m "wip"           # aether:skip
git push origin main          # temper:skip
grep -r TODO ./src            # bonsai:skip
```

## How the gates actually run

```
git commit / git push / Write source file / leaving plan mode
         │
         ▼
  enforce-suite.sh          ← dispatcher only; no rules of its own
         │
         ├── sources gates/enforce-whetstone.sh  → gate_whetstone
         ├── sources gates/enforce-bonsai.sh     → gate_bonsai
         ├── sources gates/enforce-temper.sh     → gate_temper
         └── sources gates/enforce-cairn.sh      → gate_cairn
         │
    ┌────┴──────────────────┬──────────────────────┐
    │                       │                      │
    ▼                       ▼                      ▼
 Bash tool        Write / Edit / MultiEdit    ExitPlanMode
    │                       │                      │
    ├─ gate_whetstone       └─ gate_whetstone      └─ gate_whetstone
    │  (plan exists,           (first source          (presenting an
    │   no critique?)           write, no              uncritiqued plan?
    │                           critique?)             prints, never gates)
    │
    ├─ gate_bonsai
    │  (text tools on source files?)
    │
    ├─ gate_temper
    │  (large diff? critical path? push?)
    │
    └─ gate_cairn
       (weak commit message? push?)
```

Each gate is defined once, in its own plugin's `hooks/enforce-<plugin>.sh`, and runs either standalone or sourced by the suite.

`enforce-suite.sh` skips any plugin whose config says `enabled: false`, and any gate that is not installed.

Every gate is advisory: the hook exits 0 or 1 and the tool call proceeds either way. Only
exit 2 stops a call in Claude Code, and nothing here uses it — a gate that is corrupt or
half-written would then lock you out of every command, so the whole chain is built to
fail open and `tests/acceptance.sh` asserts no payload can make it exit 2. temper's two
high-risk verdicts (push without review, critical-path commit) are *unbudgeted* rather
than blocking: they print in full, alone, and suppress everything else.

**One nudge per tool call.** Gates run top to bottom, but their output does not
accumulate: the hook prints the earliest stage with something to say and names the rest
on one line. A `git commit` that tripped whetstone, temper and cairn used to print
fifteen lines from three plugins, and nudge fatigue is how guardrails die — the fastest
way to stop the noise becomes `# aether:skip` on everything.

```
Whetstone: a plan exists but has not been critiqued yet.
  .aether/plans/p.md
  Run /critique-plan before committing to surface blockers now.
  Append  # whetstone:skip  to your git command to bypass.
  + temper and cairn also had notes — `aether status --notes` to see them.
```

temper's two high-risk verdicts are exempt from the budget: each prints in full and
alone, and the nudges beside it are dropped rather than appended. Being told your push
had no review is the only thing worth reading at that moment. Whatever was held back
goes to `.aether/out/.notes`, overwritten each call.

**One interpreter per tool call.** The hook used to start three python3 processes on a
`git commit` — its own stdin parse plus temper's and cairn's rules — at roughly 18ms
each, on a path that runs on every Bash, Write and Edit of every session. There is now
a single parse in `aether_parse_command`, and every rule is bash, git and awk.
`tests/test_hookcost.sh` counts the interpreters rather than timing them, so a loaded
CI machine cannot produce a false alarm.
