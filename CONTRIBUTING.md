# Contributing

aether is a bash CLI plus a suite of seven plugins, held together by one
engine and one test suite. Changes that are small and reviewable land fastest —
the discipline this project enforces on coding agents applies to its
contributors too.

## Development setup

```bash
git clone https://github.com/ValentinFigue/aether && cd aether
bash tests/run.sh          # the unit suite, in parallel
```

Plain bash and python3, no packages to install. `bash tests/run.sh <name>`
runs one file (`bash tests/run.sh docs`), and
`AETHER_TEST_JOBS=1 bash tests/run.sh` restores the serial run with output
streamed as it goes. `bash tests/run.sh --repeat N` (1–10) hunts intermittents:
the whole selection runs N times and any file that fails some runs but not
others is named at the end. The acceptance layer —
`bash tests/acceptance.sh` — exercises a real install against a throwaway
HOME and never touches your real one.

`bash bin/aether docs` checks the prose against the code and config; the
suite runs it in `tests/test_docs.sh`, so a PR whose docs contradict the code
does not go green. Keep it silent.

## The lifecycle: plan → build → review → ship

- **Plan** — for anything non-trivial, describe the change and critique the
  plan before implementing. A blocker found in a plan costs a conversation;
  the same blocker found in review costs a refactor.
- **Build** — write the change. Structural edits to `.py`/`.ts` go through
  the bonsai AST tools rather than sed/grep, so renames propagate.
- **Review** — review the diff before it leaves your machine, not after CI
  does. The whole walkthrough lives in [docs/workflow.md](docs/workflow.md).
- **Ship** — one conventional commit per logical slice, each leaving the repo
  working, then the PR.

## Commits

Conventional Commits — the types and scopes in use are declared in
[.aether/config](.aether/config) (`docs`, `feat`, `fix`, `perf`, `refactor`,
`test`). Commit in small reviewable steps: a step, a feature, a fix, its
tests. Explain the mechanism in the subject and body, not just the symptom.
Never add attribution trailers — no `Co-Authored-By`, no "Generated with".

## Branches

`valentinfigue/<short-kebab-description>`, matching the convention of the
existing `valentinfigue/*` branches.

## Shell constraints

This is a bash project whose hooks run on every tool call of every session,
and CI runs on macOS as well as Linux:

- macOS ships bash 3.2 — no associative arrays, no `${var,,}`, no
  `EPOCHREALTIME`. Anything that needs bash 4 passes on Ubuntu and fails on
  macOS.
- BSD and GNU userland differ in ways that have cost real bugs here: `awk -F`
  reads an escaped pipe as alternation on BSD, `date` has no `%N`, and
  `timeout` does not exist on macOS.
- Anything under `hooks/` runs on every Bash, Write and Edit — a process
  spawned per key resolved is a process spawned on every tool call.
- A gate must exit 0 or 1, never 2: exit 2 blocks the tool call, so a
  malformed gate would lock the user out of every command. Stderr must stay
  empty for the same reason.

## Where the discipline lives

- [AGENTS.md](AGENTS.md) — the rules coding agents read in this repo.
- [BYPASS.md](BYPASS.md) — the bypass specification and the threat model.
- [docs/workflow.md](docs/workflow.md) — one pass through a change.
- [docs/cli-reference.md](docs/cli-reference.md) — the `aether` binary.

Security issues: see [SECURITY.md](SECURITY.md) — private advisory, not a
public issue.
