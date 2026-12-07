---
name: aphelion
description: >-
  Sync local source code to a remote Linux host via rsync and execute remote
  builds, tests, background daemons, or diagnostics over non-interactive SSH
  (~/.ssh/config + key auth). Use when compiling, running, or fixing code on a
  remote machine instead of locally.
---

# Aphelion Remote Dev

Run `aphelion` (if on `PATH`) or `"<skill-dir>/scripts/aphelion.sh"` from the project root (`.aphelion.env` + `.aphelionignore`). Run `--help` for all subcommands and flags.

## Rules

- **Flags over env prefixes:** Pass `-H <host>`, `-p <profile>` (`.aphelion.<profile>.env`), or `-c <file>` instead of `APHELION_HOST=...` prefixes so command-prefix approvals stay intact.
- **Sync awareness:** `build` syncs automatically (unless `--no-sync`); `test`, `exec`, and `bg start` need `--sync` if local files changed.
- **Confirm destructive actions:** Ask before `push --delete`, `pull` over uncommitted local edits, or mutating shared/prod hosts.
- **Build & debug boundary:** Default to `Debug`; run `--release` only when requested or after Debug tests pass. Recommend CLion Remote / GUI debugger for hard concurrency or memory-corruption bugs.

Host SSH multiplexing & remote NOPASSWD sudo setup (read only when needed): [host-setup.md](./references/host-setup.md).
