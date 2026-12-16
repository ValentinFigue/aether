# Roadmap

Deliberately short, and ordered by what is actually in the way. Everything here is a gap
someone has hit, not a feature idea.

**Five people, one week.** Nobody outside this repo has run the suite on a repository
they care about. Every item below is a guess until they have, and their week would
reorder this list more reliably than any amount of reasoning about which command to
build next. It is first because it is the cheapest way to find out that the rest is
wrong.

**A distribution story.** Today it is `git clone` plus a script, and the clone has to
stay put forever because bonsai's MCP servers reference it by absolute path — move it
and they break. A published package fixes that. A plugin marketplace entry was
previously written off as premature, which is backwards: at zero stars the constraint is
not that the tool is unready, it is that nobody can find it, and the marketplace is where
Claude Code users look.

**Strict mode.** Nothing here stops a command today, because a `PreToolUse` hook can only
do that by exiting 2 and one corrupt gate file would then lock you out of everything. An
opt-in `strict: true` would let temper's two high-risk verdicts exit 2 for real, and stop
honouring a bypass marker on them. Worth being precise about what that buys: the agent
could still edit the config, deregister the hook, or route around the matcher. It raises
the cost of a bypass from *appending a comment* — invisible and deniable — to *editing a
tracked file*, which shows up in a diff. It is not a boundary. A pre-receive hook or a
required CI check is a boundary, and [BYPASS.md](BYPASS.md) says so.

**One trigger surface.** whetstone, temper and cairn all fire on the same event, and
v1.5.0 needed a lifecycle-ordered budget to stop them talking over each other. That
budget is the evidence: three plugins expressing one idea — *stop before git* — through
three CLAUDE.md sentinels, three config sections and three gate files. Not a decision to
merge them; the budget is the experiment, and once it has been lived with either the
separation earns its keep or it collapses into one gate with three critics.

**Close the loop between review and fix.** A critic finds something and a human retypes
it. `/critique-diff --fix` applying only the mechanical findings — the ones with a file,
a line and one obvious edit — would remove the retyping without removing the judgement.

**Work with any agent — the commands are there; the interruption is next.**
Vibe Code and Codex now install the same commands, the same AGENTS.md
discipline and the same config and trust model (`install.sh --vibe` /
`--codex`). What is still Claude Code specific is the automatic interruption —
the gates register in its `settings.json` and parse its PreToolUse payload.
Each rule already lives in one file behind a `gate_<plugin>` function, so
another host is payload translation rather than a rewrite: Vibe Code's
`hooks.toml` and Codex's `hooks.json` are the next two to translate for. Beyond
them, Cursor, Windsurf, Zed and anything else that grows an equivalent hook.

**Merge discipline.** `aether merge` gating on the things worth blocking a merge
for — critique run, description accurate, CI green on the actual head — rather
than leaving them to whoever remembers.

**Dependencies.** Nothing in the suite looks at what a change pulls in.
`/critique-deps` for a new or bumped dependency: is it maintained, does it need
network at runtime, does the licence fit.

**Decisions.** `/draft-adr` from a critiqued plan. The plan already contains the
alternatives and why they were rejected, which is the expensive half of an ADR,
and it is currently thrown away once the code lands.
