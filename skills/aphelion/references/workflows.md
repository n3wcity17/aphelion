# Remote Workflows & Diagnostics

## 1. C++ / CMake / Ninja Defaults

Recommended `.aphelion.env` settings for C/C++ projects:

```bash
APHELION_BUILD_DIR="build"
APHELION_BUILD_CMD="cmake -B build -G Ninja -DCMAKE_EXPORT_COMPILE_COMMANDS=ON && cmake --build build -j"
APHELION_TEST_CMD="ctest --test-dir build --output-on-failure"
```

Run a targeted test or build target by passing extra arguments after `--`:

```bash
./skills/aphelion/scripts/aphelion.sh build -- --target my_unit_test
./skills/aphelion/scripts/aphelion.sh test -- -R MySuite
```

If you want `compile_commands.json` or generated artifacts locally, pull only that
specific file instead of the entire build directory:

```bash
./skills/aphelion/scripts/aphelion.sh pull build/compile_commands.json
```

## 2. Non-Interactive Crash Triage (`gdb --batch`)

When a remote binary segfaults or aborts during tests, capture a backtrace
without entering interactive `gdb`:

```bash
./skills/aphelion/scripts/aphelion.sh exec -- \
  gdb --batch -ex "run" -ex "bt full" -ex "info threads" ./build/my_test
```

## 3. Long-Running Builds or Tasks

If a build or benchmark takes longer than a single command timeout, start it
detached on the remote host with output redirected to `.aphelion-logs/`, then
inspect progress with `logs`:

```bash
./skills/aphelion/scripts/aphelion.sh exec -- \
  bash -lc 'mkdir -p .aphelion-logs && nohup bash -lc "cmake --build build -j" > .aphelion-logs/long-build.log 2>&1 < /dev/null &'

./skills/aphelion/scripts/aphelion.sh logs long-build.log 100
```

Or use `tmux` on the remote host when you want an attachable session:

```bash
./skills/aphelion/scripts/aphelion.sh exec -- \
  tmux new-session -d -s aphelion-build "cmake --build build -j 2>&1 | tee .aphelion-logs/build-latest.log"
```

## 4. When to Switch to CLion Remote

Switch back to CLion Remote (thin client + remote backend) when:
- You need interactive step-by-step debugging across threads, watchpoints, or
  heap/register inspection.
- You are doing large-scale semantic refactoring across dozens of C++ headers
  where full Clangd/AST cross-references save significant time.
