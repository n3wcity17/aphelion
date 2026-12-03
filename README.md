<<<<<<< HEAD
# aphelion
Sync local source code to a remote Linux host via rsync and execute remote builds, tests, or commands over SSH. Use when compiling, running, or debugging C/C++ or other projects on a remote machine instead of locally.
=======
# Aphelion

**Aphelion** is a lightweight Antigravity plugin and `SKILL.md` workflow for remote Linux development using `rsync` + `ssh`.

Instead of running a heavy remote IDE backend for everyday coding, Aphelion enables an autonomous agent loop:

> **Edit locally → Sync via `rsync` → Compile & test remotely over `ssh` → Read logs & fix errors**

---

## Why Aphelion?

| Dimension | CLion Remote (JVM Backend + Thin Client) | Antigravity + Aphelion (`rsync` + `ssh` Skill) | Manual `rsync` + `ssh` |
| --- | --- | --- | --- |
| **Driver** | Human in GUI with IDE AST & indexing | **Agent autonomous loop**: edit → sync → build/test → read stderr → fix | Human runs commands manually |
| **Sync** | Source lives on remote host | Rule-bound `rsync` with `.aphelionignore`, dry-run checks, and `--delete` off by default | Easy to forget excludes or mis-delete |
| **Build & Test** | GUI CMake profiles & tool windows | Fixed `build`/`test` entrypoints with remote log capture and exact exit codes | Manual log inspection |
| **Debugging** | Interactive breakpoints, variable/memory/thread views | Great for logs, unit tests, and `gdb --batch` backtraces | Interactive terminal `gdb`/`lldb` |
| **Footprint** | Heavy (client rendering + remote JVM backend) | **Minimal**: no local toolchain or remote IDE backend needed | Zero runtime overhead |

---

## Design Philosophy: Delegate Auth to `~/.ssh/config`

Aphelion does **not** store passwords, SSH keys, or permission logic inside the skill or scripts.

- Configure your remote host alias once in `~/.ssh/config` using key-based authentication (for example, `ssh u26` connects with zero prompts).
- All host permissions, jump hosts, ports, and keys are managed by SSH and the remote OS.
- `aphelion.sh` enforces `BatchMode=yes` so agent runs fail fast instead of hanging on interactive prompts.

See [skills/aphelion/references/ssh-setup.md](./skills/aphelion/references/ssh-setup.md) for a recommended `~/.ssh/config` setup with `ControlMaster`.

---

## Repository Structure

```text
aphelion/
├── plugin.json                              # Antigravity plugin manifest
├── .aphelion.env.example                    # Per-project config template
├── .aphelionignore                          # Default rsync exclude patterns
├── .gitignore
├── skills/
│   └── aphelion/
│       ├── SKILL.md                         # Antigravity skill instructions
│       ├── scripts/
│       │   └── aphelion.sh                  # Portable Bash 3.2+ rsync+ssh CLI
│       └── references/
│           ├── ssh-setup.md                 # ~/.ssh/config & key auth guide
│           ├── remote-sudo.md               # Optional remote NOPASSWD sudo guide
│           └── workflows.md                 # CMake/Make, gdb --batch, tmux
└── tests/
    └── test_aphelion.sh                     # Offline mock test suite
```

---

## Installation in Antigravity

### Option 1: Install as an Antigravity Plugin (recommended)

Clone or symlink this repository into `~/.gemini/config/plugins/aphelion`:

```bash
git clone https://github.com/n3wcity17/aphelion.git ~/.gemini/config/plugins/aphelion
```

### Option 2: Install just the Skill

Copy or symlink `skills/aphelion` into your global skills directory or a specific project:

```bash
# Global skill
ln -s /path/to/aphelion/skills/aphelion ~/.gemini/config/skills/aphelion

# Or project-local skill
mkdir -p .agents/skills
ln -s /path/to/aphelion/skills/aphelion .agents/skills/aphelion
```

---

## Quick Start

1. **Verify SSH key auth works non-interactively:**

   ```bash
   ssh -o BatchMode=yes u26 true
   ```

2. **Initialize config in your project root:**

   ```bash
   cp .aphelion.env.example .aphelion.env
   # Or run: ./skills/aphelion/scripts/aphelion.sh init
   ```

   Edit `.aphelion.env` (gitignored) to set `APHELION_HOST` (e.g. `u26`) and `APHELION_REMOTE_DIR` (e.g. `~/workspace/my-project`).

3. **Run the read-only checks:**

   ```bash
   ./skills/aphelion/scripts/aphelion.sh check
   ./skills/aphelion/scripts/aphelion.sh status
   ```

4. **Sync, build, and test:**

   ```bash
   ./skills/aphelion/scripts/aphelion.sh build
   ./skills/aphelion/scripts/aphelion.sh test
   ```

---

## Configuration (`.aphelion.env`)

Environment variables set in your shell override values in `.aphelion.env` (or `$APHELION_CONFIG`).

| Variable | Default | Description |
| --- | --- | --- |
| `APHELION_HOST` | *(required)* | Host alias in `~/.ssh/config` (e.g., `u26`) |
| `APHELION_REMOTE_DIR` | *(required)* | Target project directory on remote host (e.g., `~/workspace/aphelion`) |
| `APHELION_BUILD_DIR` | `cmake-build-debug` | Informational build directory name |
| `APHELION_BUILD_CMD` | `cmake -B cmake-build-debug -DCMAKE_BUILD_TYPE=Debug && cmake --build cmake-build-debug -j` | Command executed by `aphelion.sh build` |
| `APHELION_TEST_CMD` | `ctest --test-dir cmake-build-debug --output-on-failure` | Command executed by `aphelion.sh test` |
| `APHELION_RSYNC_DELETE` | `false` | Set `"true"` only if you want `push` to delete remote files missing locally |
| `APHELION_EXCLUDES_FILE` | `.aphelionignore` | Exclude patterns file passed via `--exclude-from` |
| `APHELION_LOG_DIR` | `.aphelion-logs` | Relative remote directory for `build-latest.log` / `test-latest.log` |
| `APHELION_SSH_OPTS` | `""` | Optional extra flags passed to `ssh` |

---

## CLI Commands

| Command | Mode | Description |
| --- | --- | --- |
| `init` | Local write | Create `.aphelion.env` and `.aphelionignore` if missing |
| `check` | Read-only | Check `BatchMode=yes` SSH, remote OS, `rsync`, and remote dir |
| `status` | Read-only | Show active config, `rsync --dry-run` diff, and remote log timestamps |
| `push [--dry-run] [--delete]` | Sync L → R | Sync local project to `APHELION_REMOTE_DIR` |
| `pull [--dry-run] [subpath]` | Sync R → L | Pull remote files to local (never passes `--delete`) |
| `build [--no-sync] [-- args...]` | Sync + Remote | Sync (unless `--no-sync`) and run `APHELION_BUILD_CMD` with log capture |
| `test [--sync] [-- args...]` | Remote | Run `APHELION_TEST_CMD` with log capture (pass `--sync` to push first) |
| `exec [--sync] -- <cmd...>` | Remote | Run an arbitrary command inside `APHELION_REMOTE_DIR` |
| `logs [build\|test\|file] [lines]` | Read-only | Tail remote log file (default: `build`, 100 lines) |

---

## Development & Tests

Run the offline mock test suite (uses temporary mock `ssh` and `rsync` binaries; no remote host required):

```bash
./tests/test_aphelion.sh
```

## License

[MIT](./LICENSE)
>>>>>>> d7e63bc (Initial commit)
