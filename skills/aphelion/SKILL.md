---
name: aphelion
description: >-
  Sync local source code to a remote Linux host via rsync and execute remote
  builds, tests, or diagnostics over non-interactive SSH (~/.ssh/config + key
  auth). Use when compiling, running, or fixing code on a remote machine
  instead of locally.
---

# Aphelion Remote Dev

Run `aphelion` (if symlinked on `PATH`, e.g. `~/.local/bin/aphelion`) or `"$SKILL_DIR/scripts/aphelion.sh" <cmd>` from the project root where `.aphelion.env` and `.aphelionignore` live.

## Rules

- **Auth:** Rely on `~/.ssh/config` host aliases and `BatchMode=yes`. Never store or prompt for passwords.
- **Multi-host / multi-role:** Use `-H <host>`, `-p <profile>` (loads `.aphelion.<profile>.env` over `.aphelion.env`), or `-c <file>` instead of `APHELION_HOST=...` shell prefixes so command-prefix approvals stay intact. Use repeatable `--exclude <pattern>` (or `APHELION_EXCLUDES` in profile files) for role-specific sync exclusions.
- **Sync boundaries:** Require `APHELION_HOST`, `APHELION_REMOTE_DIR`, and `.aphelionignore` (never `/`, `~`, `~/`, `.`, `..`). `--delete` is off by default; always run `push --dry-run` or `status` and confirm first. If remote `rsync` is missing, use `push --tar` (note: `--tar` does not support `--delete`).
- **Action tiers:**
  - Read-only (run freely): `check`, `status`, `logs`, `bg status`, `bg logs`, `push --dry-run`, `pull --dry-run`.
  - Dev loop: `push`, `build`, `test`, `exec`, `bg start`, `bg stop`.
  - Confirm first: `push --delete`, `pull` overwriting local changes, shared/prod host changes.
- **Build modes (`cmake` + `make`):**
  - Default is **Debug** (`cmake-build-debug`). Switch with `--release` / `--debug`, `--build-dir <dir>`, `--target <t>`, and `--log-name <name>`.
  - Build **Release** (`--release`, `cmake-build-release`) only after tests pass or when requested, keeping `cmake-build-release` separate from `cmake-build-debug`.
- **Fallback:** Recommend CLion Remote / GUI debugger for hard concurrency bugs or memory corruption needing interactive breakpoints, thread views, or memory inspection.

## Workflow

1. **Preflight:** If `.aphelion.env` is missing, run `aphelion.sh init` and verify `APHELION_HOST` / `APHELION_REMOTE_DIR`. Run `aphelion.sh check` and `aphelion.sh status`.
2. **Build (Debug):** Edit locally, then run `aphelion.sh build` (syncs via `rsync`, runs CMake build, preserves scoped/timestamped logs and updates `build-latest.log`). Use `--target <t>` or `--log-name <name>` when building per-host targets.
3. **Test & fix:** Run `aphelion.sh test` (add `--sync` if code changed without a preceding `build`). Inspect errors or `aphelion.sh logs build 200` / `aphelion.sh logs test 200` / `aphelion.sh logs list`, fix locally, repeat.
4. **C/S & background services:** Start daemons via `aphelion.sh -p u25 bg start --name srv -- ./cmake-build-debug/test_server`, inspect via `bg status` / `bg logs srv`, run client on another host via `-p u26 exec --log client -- ...`, and stop via `bg stop srv`. (For interactive multi-pane debugging, `tmux` or native `ssh` + `setsid` also works.)
5. **Release (when requested):**
   ```bash
   "$SKILL_DIR/scripts/aphelion.sh" build --release --log-name release
   ```

## References (Read Only When Needed)

- SSH connection failures → [ssh-setup.md](./references/ssh-setup.md)
- Remote `sudo` password errors → [remote-sudo.md](./references/remote-sudo.md)
- Multi-host profiles, targeted builds, `bg` daemons, `gdb --batch` → [workflows.md](./references/workflows.md)
