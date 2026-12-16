# Security policy

## What aether touches

- **Writes** Claude Code's `settings.json` (one `PreToolUse` hook entry and
  the permissions plugins declare), `~/.claude.json` (bonsai's MCP servers),
  and the `CLAUDE.md` / `AGENTS.md` discipline blocks. Both files are copied
  to `.bak` before the first change, and `uninstall.sh` reverses the install.
- **Installs to** `~/.local/bin/` (the `aether` binary) and `~/.aether/`
  (hooks, gates and config; `$AETHER_HOME` overrides the global root).
- **Reads** a repository's `.aether/config` and `.aether/rules.md`. Those
  files can declare commands, but a critic never runs them until you have
  reviewed them with `aether trust` — trust is a content hash, so
  hand-editing either file asks again.
- There is no `curl | bash`: the installer copies files out of the clone you
  already have.

## The trust model

The gates are advisory by design: a hook prints, the command runs, and
markers silence them. What that does and does not buy — and what an actual
boundary looks like — is [BYPASS.md](BYPASS.md)'s threat model. Strict mode
([docs/strict-mode.md](docs/strict-mode.md)) is the strongest in-process
mechanism; a pre-receive hook or a required CI check is the boundary.

## Reporting a vulnerability

Open a private security advisory: the **Security** tab on this repository →
**Report a vulnerability**. If that is not possible, contact the maintainer
directly. Please do not open a public issue for security problems.
