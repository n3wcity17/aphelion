#!/usr/bin/env bash
set -euo pipefail

# Offline mock test suite for skills/aphelion/scripts/aphelion.sh

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APHELION_BIN="${REPO_ROOT}/skills/aphelion/scripts/aphelion.sh"

TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

MOCK_BIN="${TMP_ROOT}/mock-bin"
LOG_DIR="${TMP_ROOT}/mock-logs"
mkdir -p "$MOCK_BIN" "$LOG_DIR"

# Mock ssh: records invocations and simulates remote exit code via MOCK_SSH_EXIT_CODE
cat > "${MOCK_BIN}/ssh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
{
  printf 'SSH_CALL:'
  for a in "$@"; do
    printf ' [%s]' "$a"
  done
  printf '\n'
} >> "${MOCK_LOG_DIR}/calls.log"
if [ -n "${MOCK_SSH_EXIT_CODE:-}" ]; then
  exit "${MOCK_SSH_EXIT_CODE}"
fi
exit 0
EOF
chmod +x "${MOCK_BIN}/ssh"

# Mock rsync: records invocations
cat > "${MOCK_BIN}/rsync" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
{
  printf 'RSYNC_CALL:'
  for a in "$@"; do
    printf ' [%s]' "$a"
  done
  printf '\n'
} >> "${MOCK_LOG_DIR}/calls.log"
exit 0
EOF
chmod +x "${MOCK_BIN}/rsync"

export MOCK_LOG_DIR="$LOG_DIR"
export PATH="${MOCK_BIN}:${PATH}"

PASS_COUNT=0
FAIL_COUNT=0

assert_eq() {
  local expected="$1" actual="$2" msg="$3"
  if [ "$expected" = "$actual" ]; then
    PASS_COUNT=$((PASS_COUNT + 1))
  else
    FAIL_COUNT=$((FAIL_COUNT + 1))
    printf 'FAIL: %s (expected=%s actual=%s)\n' "$msg" "$expected" "$actual" >&2
  fi
}

assert_contains() {
  local haystack="$1" needle="$2" msg="$3"
  if printf '%s' "$haystack" | grep -Fq -- "$needle"; then
    PASS_COUNT=$((PASS_COUNT + 1))
  else
    FAIL_COUNT=$((FAIL_COUNT + 1))
    printf 'FAIL: %s (missing %s)\n' "$msg" "$needle" >&2
  fi
}

assert_not_contains() {
  local haystack="$1" needle="$2" msg="$3"
  if ! printf '%s' "$haystack" | grep -Fq -- "$needle"; then
    PASS_COUNT=$((PASS_COUNT + 1))
  else
    FAIL_COUNT=$((FAIL_COUNT + 1))
    printf 'FAIL: %s (unexpectedly found %s)\n' "$msg" "$needle" >&2
  fi
}

reset_logs() {
  : > "${LOG_DIR}/calls.log"
}

# 1. Help output
help_out="$("$APHELION_BIN" --help)"
assert_contains "$help_out" "Usage: aphelion.sh <command>" "help prints usage"

# 2. init creates files and does not overwrite existing ones
PROJ_INIT="${TMP_ROOT}/proj-init"
mkdir -p "$PROJ_INIT"
cd "$PROJ_INIT"
"$APHELION_BIN" init >/dev/null
assert_eq "1" "$([ -f .aphelion.env ] && echo 1 || echo 0)" "init creates .aphelion.env"
assert_eq "1" "$([ -f .aphelionignore ] && echo 1 || echo 0)" "init creates .aphelionignore"
printf '# custom marker\n' >> .aphelion.env
"$APHELION_BIN" init >/dev/null
assert_contains "$(cat .aphelion.env)" "# custom marker" "init preserves existing .aphelion.env"

# 3. Safety rejections: empty host and dangerous remote dirs
PROJ_SAFE="${TMP_ROOT}/proj-safe"
mkdir -p "$PROJ_SAFE"
cd "$PROJ_SAFE"
cat > .aphelion.env <<'EOF'
APHELION_HOST=""
APHELION_REMOTE_DIR="~/workspace/demo"
EOF
rc=0
"$APHELION_BIN" push >/dev/null 2>&1 || rc=$?
assert_eq "1" "$rc" "rejects empty APHELION_HOST"

for bad_dir in "/" "~" "~/" "." ".." "relative/dir"; do
  cat > .aphelion.env <<EOF
APHELION_HOST="u26"
APHELION_REMOTE_DIR="${bad_dir}"
EOF
  rc=0
  "$APHELION_BIN" push >/dev/null 2>&1 || rc=$?
  assert_eq "1" "$rc" "rejects unsafe APHELION_REMOTE_DIR=${bad_dir}"
done

# 4. Standard project for push, dry-run, delete, status, pull, build, test, exec, logs
PROJ="${TMP_ROOT}/proj-main"
mkdir -p "$PROJ"
cat > "${PROJ}/.aphelion.env" <<'EOF'
APHELION_HOST="u26"
APHELION_REMOTE_DIR="~/workspace/aphelion"
APHELION_BUILD_DIR="build"
APHELION_BUILD_CMD="cmake -B build && cmake --build build"
APHELION_TEST_CMD="ctest --test-dir build"
APHELION_RSYNC_DELETE="false"
APHELION_EXCLUDES_FILE=".aphelionignore"
APHELION_LOG_DIR=".aphelion-logs"
EOF
cp "${REPO_ROOT}/.aphelionignore" "${PROJ}/.aphelionignore"

cd "$PROJ"

# 4a. push (default: no --delete, BatchMode=yes, built-in excludes + exclude-from)
reset_logs
"$APHELION_BIN" push >/dev/null
calls="$(cat "${LOG_DIR}/calls.log")"
assert_contains "$calls" "SSH_CALL: [-o] [BatchMode=yes] [-o] [ConnectTimeout=10] [u26]" "push uses BatchMode=yes ssh"
assert_contains "$calls" 'mkdir -p "$HOME"/' "push expands ~/ via \$HOME on remote"
assert_contains "$calls" "RSYNC_CALL:" "push invokes rsync"
assert_contains "$calls" "[-az] [--itemize-changes]" "push uses portable rsync flags"
assert_contains "$calls" "[-e] [ssh -o BatchMode=yes -o ConnectTimeout=10]" "push sets rsync ssh transport"
assert_contains "$calls" "[--exclude=.git/] [--exclude=.aphelion.env] [--exclude=.aphelion-logs/]" "push passes built-in excludes"
assert_contains "$calls" "[--exclude-from=.aphelionignore]" "push passes .aphelionignore"
assert_contains "$calls" "[./] [u26:~/workspace/aphelion/]" "push targets u26:~/workspace/aphelion/"
assert_not_contains "$calls" "[--delete]" "push omits --delete by default"

# 4b. push --dry-run skips mkdir and passes --dry-run
reset_logs
"$APHELION_BIN" push --dry-run >/dev/null
calls="$(cat "${LOG_DIR}/calls.log")"
assert_not_contains "$calls" "SSH_CALL:" "push --dry-run skips remote mkdir"
assert_contains "$calls" "[--dry-run]" "push --dry-run passes --dry-run"

# 4c. push --delete passes --delete
reset_logs
"$APHELION_BIN" push --delete >/dev/null
calls="$(cat "${LOG_DIR}/calls.log")"
assert_contains "$calls" "[--delete]" "push --delete passes --delete"

# 4d. status uses dry-run and checks remote logs
reset_logs
"$APHELION_BIN" status >/dev/null
calls="$(cat "${LOG_DIR}/calls.log")"
assert_contains "$calls" "[--dry-run]" "status runs rsync dry-run"
assert_contains "$calls" "SSH_CALL:" "status inspects remote logs"

# 4e. pull never uses --delete and rejects unsafe subpath
reset_logs
"$APHELION_BIN" pull --dry-run build/compile_commands.json >/dev/null
calls="$(cat "${LOG_DIR}/calls.log")"
assert_contains "$calls" "[u26:~/workspace/aphelion/build/compile_commands.json] [./build/compile_commands.json]" "pull targets subpath"
assert_not_contains "$calls" "[--delete]" "pull never passes --delete"

rc=0
"$APHELION_BIN" pull ../outside >/dev/null 2>&1 || rc=$?
assert_eq "1" "$rc" "pull rejects path traversal"

# 4f. build syncs and runs APHELION_BUILD_CMD with pipefail + tee
reset_logs
"$APHELION_BIN" build >/dev/null
calls="$(cat "${LOG_DIR}/calls.log")"
assert_contains "$calls" "RSYNC_CALL:" "build syncs by default"
assert_contains "$calls" 'set -o pipefail' "build enables pipefail"
assert_contains "$calls" 'cd "$HOME"/' "build cd uses \$HOME expansion"
assert_contains "$calls" "build-latest.log" "build writes build-latest.log"

# 4g. build --no-sync skips rsync
reset_logs
"$APHELION_BIN" build --no-sync >/dev/null
calls="$(cat "${LOG_DIR}/calls.log")"
assert_not_contains "$calls" "RSYNC_CALL:" "build --no-sync skips rsync"

# 4h. test skips sync by default, --sync enables it, exit code propagates
reset_logs
"$APHELION_BIN" test >/dev/null
calls="$(cat "${LOG_DIR}/calls.log")"
assert_not_contains "$calls" "RSYNC_CALL:" "test does not sync by default"
assert_contains "$calls" "test-latest.log" "test writes test-latest.log"

reset_logs
"$APHELION_BIN" test --sync -- -R Foo >/dev/null
calls="$(cat "${LOG_DIR}/calls.log")"
assert_contains "$calls" "RSYNC_CALL:" "test --sync runs rsync"
assert_contains "$calls" "ctest --test-dir build" "test runs configured command"
assert_contains "$calls" "Foo" "test forwards extra args"

rc=0
MOCK_SSH_EXIT_CODE=42 "$APHELION_BIN" test >/dev/null 2>&1 || rc=$?
assert_eq "42" "$rc" "test propagates remote exit code"

# 4i. exec runs command in remote dir and propagates exit code
reset_logs
"$APHELION_BIN" exec -- uname -a >/dev/null
calls="$(cat "${LOG_DIR}/calls.log")"
assert_contains "$calls" 'cd "$HOME"/' "exec enters remote dir"
assert_contains "$calls" "'uname' '-a'" "exec quotes command arguments"

rc=0
MOCK_SSH_EXIT_CODE=7 "$APHELION_BIN" exec -- false >/dev/null 2>&1 || rc=$?
assert_eq "7" "$rc" "exec propagates remote exit code"

# 4j. logs constructs tail command and rejects bad line count or path traversal
reset_logs
"$APHELION_BIN" logs test 50 >/dev/null
calls="$(cat "${LOG_DIR}/calls.log")"
assert_contains "$calls" "tail -n 50" "logs uses requested line count"
assert_contains "$calls" "test-latest.log" "logs resolves test shortcut"

rc=0
"$APHELION_BIN" logs ../secret 10 >/dev/null 2>&1 || rc=$?
assert_eq "1" "$rc" "logs rejects path traversal"

printf 'Tests passed: %d, failed: %d\n' "$PASS_COUNT" "$FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
