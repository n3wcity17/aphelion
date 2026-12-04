# Remote Workflows & Diagnostics

## Multi-Host & Role-Differentiated Sync

Create `.aphelion.env` for shared settings, plus optional `.aphelion.<profile>.env` overrides (e.g. `.aphelion.u25.env`, `.aphelion.u26.env`):

```bash
# Server host (u25): sync everything and build both targets
aphelion -p u25 build --target test_server --target test_client --log-name u25-build

# Client host (u26): exclude private keys, build only test_client
aphelion -p u26 push --exclude 'quic/*.key'
aphelion -p u26 build --no-sync --target test_client --log-name u26-build

# Or override host ad-hoc without env prefixes:
aphelion -H u26 status --exclude 'quic/*.key'
```

You can also set `APHELION_EXCLUDES="quic/*.key"` directly inside `.aphelion.u26.env`.

## Debug, Release & Targeted Builds

```bash
# Default Debug build (cmake-build-debug)
aphelion build -- --target my_unit_test
aphelion test -- -R MySuite
aphelion pull cmake-build-debug/compile_commands.json

# Release build (cmake-build-release) with separate log
aphelion build --release --log-name release-build
aphelion test --release --log-name release-test

# Custom build directory
aphelion build --build-dir build-asan
```

> Note: `--debug`, `--release`, and `--build-dir` synthesize CMake commands automatically when `APHELION_BUILD_CMD` / `APHELION_TEST_CMD` are unset (or set to the stock default). Put extra CMake flags in `APHELION_CMAKE_ARGS`.

## Client/Server Integration & Background Services (`bg`)

```bash
# 1. Start server daemon in background on u25 (uses setsid + log + pid tracking)
aphelion -p u25 bg start --name server -- ./cmake-build-debug/test_server --port 9000

# 2. Check status & run client on u26 with captured log
aphelion -p u25 bg status
aphelion -p u26 exec --log client-run -- ./cmake-build-debug/test_client --host u25 --port 9000

# 3. Inspect server logs and stop cleanly (or --force for SIGKILL)
aphelion -p u25 bg logs server 100
aphelion -p u25 bg stop server
```

## `exec` with Logs or TTY

```bash
# Capture output to .aphelion-logs/diag.log
aphelion exec --log diag -- ./cmake-build-debug/my_diag

# Allocate a TTY (e.g., interactive sudo password or terminal tool)
aphelion exec --tty -- sudo apt-get install -y rsync
```

## Non-Interactive Crash Triage (`gdb --batch`)

```bash
aphelion exec -- \
  gdb --batch -ex "run" -ex "bt full" -ex "info threads" ./cmake-build-debug/my_test
```

## Sync Fallback Without Remote `rsync` (`--tar`)

If `aphelion check` reports `RSYNC: missing` on a fresh machine:

```bash
aphelion push --tar
aphelion build --tar
```
