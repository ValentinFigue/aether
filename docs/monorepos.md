# Monorepos — `[project:<path>]`

`[project]` assumes one test command for one tree. A monorepo has several, so it gets
one area per toolchain, named for the directory its commands run in:

```
[project:backend]
test:             uv run --frozen pytest
lint:             uv run --frozen ruff check ./
typecheck:        uv run --frozen mypy ./
check.lockfile:   uv lock --check          # a real CI check that fits no standard key

[project:web]
lint:             bun run lint-ci
typecheck:        bun run tsc             # no `test` key — web has no test script
```

Files map to areas by **longest matching path prefix**, the way a CI paths filter
does, so a diff touching only `web/` never runs backend's pytest:

```
$ aether check web/src/App.tsx backend/src/api.py
  project:backend    test        ✓   41s
  project:web        lint        ✓   2s
  project:web        typecheck   ✗   bun run tsc
        src/App.tsx(14,3): error TS2345: …
  project:canvas_processor  not touched — skipped
```

`aether check` is the **only** thing that runs these commands — `/critique-diff` and
`/critique-pr` call it rather than running them themselves, so trust has one
enforcement point. It defaults to files changed against the base branch; `--all` runs
every area, `--raw` is the machine-readable form the critics parse.

**Command keys are not inherited from `[project]`.** A command written for the repo
root has no correct meaning inside a subdirectory, so each area states its own.
Non-command keys like `coverage_min` do inherit. Which is which comes from the
schema — anything declared `type: command`.

Already installed aether inside a subfolder to get this? `aether migrate` folds it in:
`backend/.aether/` becomes `[project:backend]`, only within the same git work tree, and
where a non-`[project]` key differs it keeps the parent's and tells you. The old
directory is left at `backend/.aether.bak`.
