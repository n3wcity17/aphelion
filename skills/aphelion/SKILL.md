---
name: aphelion
description: >-
  Sync local source code to a remote Linux host via rsync and execute remote
  builds, tests, or diagnostics over non-interactive SSH (~/.ssh/config + key
  auth). Use when compiling, running, or fixing code on a remote machine
  instead of locally.
---

# Aphelion Remote Dev

Run [aphelion.sh](./scripts/aphelion.sh) (`$SKILL_DIR/scripts/aphelion.sh <cmd>`) from the project root where `.aphelion.env` and `.aphelionignore` live.

## Rules

- **Auth:** Rely on `~/.ssh/config` host aliases and `BatchMode=yes`. Never store or prompt for passwords.
- **Sync boundaries:** Require `APHELION_HOST`, `APHELION_REMOTE_DIR`, and `.aphelionignore` (never `/`, `~`, `~/`, `.`, `..`). `--delete` is off by default; always run `push --dry-run` or `status` and confirm first.
- **Action tiers:**
  - Read-only (run freely): `check`, `status`, `logs`, `push --dry-run`, `pull --dry-run`.
  - Dev loop: `push`, `build`, `test`.
  - Confirm first: `push --delete`, `pull` overwriting local changes, service restarts, or shared/prod hosts.
- **Build modes (`cmake` + `make`):**
  - Always develop and test in **Debug** (`cmake-build-debug`, `-DCMAKE_BUILD_TYPE=Debug`, the default).
  - Build **Release** (`cmake-build-release`, `-DCMAKE_BUILD_TYPE=Release`) only after tests pass and a final binary is requested, keeping `cmake-build-release` separate from `cmake-build-debug`.
- **Fallback:** Recommend CLion Remote / GUI debugger for hard concurrency bugs or memory corruption needing interactive breakpoints, thread views, or memory inspection.

## Workflow

1. **Preflight:** If `.aphelion.env` is missing, run `aphelion.sh init` and verify `APHELION_HOST` / `APHELION_REMOTE_DIR`. Run `aphelion.sh check` and `aphelion.sh status`.
2. **Build (Debug):** Edit locally, then run `aphelion.sh build` (syncs via `rsync`, runs `APHELION_BUILD_CMD`, logs to `.aphelion-logs/build-latest.log`).
3. **Test & fix:** Run `aphelion.sh test` (add `--sync` if code changed without a preceding `build`). Inspect errors or `aphelion.sh logs build 200` / `aphelion.sh logs test 200`, fix locally, repeat.
4. **Release (when requested):**
   ```bash
   APHELION_BUILD_CMD="cmake -B cmake-build-release -DCMAKE_BUILD_TYPE=Release && cmake --build cmake-build-release -j" \
     "$SKILL_DIR/scripts/aphelion.sh" build
   ```

## References (Read Only When Needed)

- SSH connection failures → [ssh-setup.md](./references/ssh-setup.md)
- Remote `sudo` password errors → [remote-sudo.md](./references/remote-sudo.md)
- Targeted targets, `gdb --batch`, long-running tasks → [workflows.md](./references/workflows.md)
