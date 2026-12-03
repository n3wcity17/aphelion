---
name: aphelion
description: >-
  Sync local source code to a remote Linux host via rsync and execute remote
  builds, tests, or diagnostics over non-interactive SSH (~/.ssh/config + key
  auth). Use when compiling, running, or fixing code on a remote machine
  instead of locally.
---

# Aphelion Remote Dev

Use this skill to run an autonomous edit → sync → remote build/test → inspect
logs → fix loop without a heavy remote IDE backend.

All authentication, host resolution, keys, and OS permissions are delegated to
`~/.ssh/config` + key-based SSH (for example, `ssh u26` works without prompts).
Never store credentials or bypass `BatchMode=yes`.

## Entry Script

Use [aphelion.sh](./scripts/aphelion.sh) from the project root (where
`.aphelion.env` and `.aphelionignore` live):

```bash
# If installed as a project skill or plugin, invoke the script from its path:
./skills/aphelion/scripts/aphelion.sh <command>
```

When installed globally, resolve `aphelion.sh` relative to this `SKILL.md`'s
`scripts/` directory.

## Four Mandatory Rules

1. **Strict sync boundaries**
   - Always configure `APHELION_HOST`, `APHELION_REMOTE_DIR`, and
     `.aphelionignore` before syncing.
   - Never target `/`, `~`, `~/`, `.`, or `..`. `aphelion.sh` rejects unsafe
     paths.
   - `--delete` is **off** by default (`APHELION_RSYNC_DELETE="false"`). Only
     pass `--delete` after running `push --dry-run` or `status` and confirming
     what will be removed.

2. **Fixed remote build and test entrypoints**
   - Use `aphelion.sh build` and `aphelion.sh test` rather than ad-hoc remote
     compile commands so toolchain flags, build directory, remote log capture
     (`.aphelion-logs/build-latest.log`, `.aphelion-logs/test-latest.log`), and
     exact exit codes remain consistent.

3. **Separate read-only inspection from mutating/destructive actions**
   - **Read-only (run freely):** `check`, `status`, `logs`, `push --dry-run`,
     `pull --dry-run`.
   - **Standard dev loop:** `push`, `build`, `test`.
   - **Ask / confirm before running:** `push --delete`, `pull` overwriting
     modified local files, service restarts, or commands against shared or
     production hosts.

4. **Know when to fall back to CLion Remote / GUI debugging**
   - Use Aphelion for feature work, compiler error loops, unit tests, and
     non-interactive `gdb --batch` backtraces.
   - If you hit hard-to-reproduce concurrency bugs, memory corruption, or need
     interactive breakpoints, variable trees, and register/thread views,
     recommend switching to CLion Remote / a GUI debugger.

## Standard Workflow

1. **Verify config & SSH connectivity (read-only)**
   - If `.aphelion.env` is missing, inspect `.aphelion.env.example` or run
     `aphelion.sh init`, then verify `APHELION_HOST` and `APHELION_REMOTE_DIR`.
   - Run `aphelion.sh check` to confirm `BatchMode=yes` SSH works (see
     [ssh-setup.md](./references/ssh-setup.md) if it fails).
   - Run `aphelion.sh status` to inspect the dry-run sync diff and remote logs.

2. **Edit locally → Sync → Build remotely**
   - Make code edits in the local workspace.
   - Run `aphelion.sh build` (syncs local changes via `rsync`, builds remotely,
     captures output to `.aphelion-logs/build-latest.log`, returns exact exit
     code).

3. **Run tests & iterate on errors**
   - Run `aphelion.sh test` (runs `APHELION_TEST_CMD`; pass `--sync` if local
     files changed without a preceding `build`).
   - If build or test fails, read compiler/test output directly or run
     `aphelion.sh logs build 200` / `aphelion.sh logs test 200`, fix local
     source files, and repeat.

4. **Advanced remote diagnostics & permissions**
   - See [workflows.md](./references/workflows.md) for CMake/Ninja patterns,
     filtered `ctest` runs, non-interactive `gdb --batch` crash inspection, and
     `tmux` / background logs for long builds.
   - If a remote command requires `sudo` and fails with
     `sudo: interactive authentication is required` or
     `sudo: a password is required`, do not attempt to bypass it—present the
     steps in [remote-sudo.md](./references/remote-sudo.md) so the user can
     optionally configure `NOPASSWD` on the remote host.
