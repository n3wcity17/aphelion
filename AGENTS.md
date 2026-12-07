# Aphelion

- Entrypoint: `skills/aphelion/scripts/aphelion.sh` (symlink: `bin/aphelion`).
- Compatibility: Bash 3.2+ (`#!/usr/bin/env bash`, `set -euo pipefail`); no Bash 4+ features.
- Verify changes with `./tests/lint_repo.sh && ./tests/test_aphelion.sh`.
- Confirm with the user before `push --delete`, `pull` over dirty local files, or shared/prod host changes.
