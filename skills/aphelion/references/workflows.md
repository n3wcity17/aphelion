# Remote Workflows & Diagnostics

## Targeted Debug Builds & Tests

```bash
"$SKILL_DIR/scripts/aphelion.sh" build -- --target my_unit_test
"$SKILL_DIR/scripts/aphelion.sh" test -- -R MySuite
"$SKILL_DIR/scripts/aphelion.sh" pull cmake-build-debug/compile_commands.json
```

## Release Build

```bash
APHELION_BUILD_CMD="cmake -B cmake-build-release -DCMAKE_BUILD_TYPE=Release && cmake --build cmake-build-release -j" \
  "$SKILL_DIR/scripts/aphelion.sh" build
```

## Non-Interactive Crash Triage (`gdb --batch`)

```bash
"$SKILL_DIR/scripts/aphelion.sh" exec -- \
  gdb --batch -ex "run" -ex "bt full" -ex "info threads" ./cmake-build-debug/my_test
```

## Long-Running Builds

Detached with log capture:

```bash
"$SKILL_DIR/scripts/aphelion.sh" exec -- \
  bash -lc 'mkdir -p .aphelion-logs && nohup bash -lc "cmake --build cmake-build-debug -j" > .aphelion-logs/long-build.log 2>&1 < /dev/null &'
"$SKILL_DIR/scripts/aphelion.sh" logs long-build.log 100
```

Or via `tmux`:

```bash
"$SKILL_DIR/scripts/aphelion.sh" exec -- \
  tmux new-session -d -s aphelion-build "cmake --build cmake-build-debug -j 2>&1 | tee .aphelion-logs/build-latest.log"
```
