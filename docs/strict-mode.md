# Strict mode

By default everything is advice: the hook prints, and the command runs. Strict mode changes
that for temper's two strongest verdicts — an unreviewed push, and a commit touching a
path you marked critical.

```
# ~/.aether/config
[temper]
strict: blocks        # off | blocks — default off
```

They stop being printed and become a **permission prompt the agent cannot answer.** You
do. That is the point: for a tool whose threat model is "the agent writes the command the
hook inspects", this is the first mechanism that takes the decision somewhere the agent
cannot reach. Approving the prompt is the bypass, so there is no new marker to learn.

**It runs on evidence, not on suspicion.** The push verdict used to fire on every push,
which is tolerable as a nudge and useless as a prompt — a question with the same answer
every time gets clicked through within a week. `/critique-diff` now records what it
reviewed, and the verdict consults it:

```
$ aether review status
  no — 2 of 3 commit(s) being pushed have not been reviewed.
      fix: /critique-diff
```

The record hashes the **content** of the diff, not the commit, so it survives committing,
amending and rebasing — the flows that would otherwise make it wrong immediately. A third
state, `unknown`, covers a machine with no sha256 tool, a project with no `.aether/`, and
a branch with no base to compare against. **`unknown` never escalates**: absence of
evidence is not evidence, and a prompt nobody can satisfy is the fastest way to get this
switched off.

Three deliberate limits:

- **Global-only.** A project-level switch would sit in the tree the agent is editing.
  Turning it off should mean writing outside the work, where it is conspicuous.
- **It escalates, it does not refuse.** `ask`, not `deny`.
- **It is still not a boundary.** The agent can edit `~/.aether/config` or deregister the
  hook. This raises the cost of a bypass from appending a comment to editing a file
  outside the repository. For an actual boundary, use a pre-receive hook or a required CI
  check — [BYPASS.md](../BYPASS.md) says so at more length.

# Bypass

Full specification: [BYPASS.md](../BYPASS.md)

Markers silence hooks, and hooks run on Claude Code — the one agent of the
three with a gate surface today. On Vibe Code and Codex there is nothing to
silence: not invoking the critic is the same decision, made directly. See
[Agents — what works where](../README.md#agents--what-works-where) in the README.

| Marker | Effect |
|---|---|
| `# aether:skip` | Silence all gates |
| `# suite:skip` | Alias for aether:skip |
| `# whetstone:skip` | Silence whetstone gate only |
| `# bonsai:skip` | Silence bonsai gate only |
| `# temper:skip` | Silence temper gate only |
| `# cairn:skip` | Silence cairn gate only |

```bash
git push origin main          # aether:skip
git commit -m "wip"           # temper:skip cairn:skip
grep -r "TODO" ./src          # bonsai:skip
```

A marker only counts in a **trailing comment** — after a `#` that starts a word, outside
quotes, with nothing but further markers behind it. Until v1.5.0 each gate grepped for
its own marker anywhere in the command, so a commit *documenting* one silenced the suite:

```bash
git commit -m "docs: explain the # aether:skip marker"    # ran every gate; used to run none
```
