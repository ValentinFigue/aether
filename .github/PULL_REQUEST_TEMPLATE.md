## What changed and why

The mechanism, not just the symptom: what the code did, why that produced the
observed behaviour, and why this change addresses the cause.

## How it was tested

- [ ] `bash tests/run.sh` green (all files)
- [ ] `bash tests/acceptance.sh` if the install or hook path changed

If a check did not run, say so — do not leave it unticked silently.

## Discipline checklist

- [ ] Plan critiqued before implementing (non-trivial changes)
- [ ] One conventional commit per logical slice, each leaving the repo working
- [ ] Docs in sync — `bash bin/aether docs` reports nothing, and every claim
      this change alters is updated in the same change
