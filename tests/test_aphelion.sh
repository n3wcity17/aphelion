#!/usr/bin/env bash
set -euo pipefail

# Offline mock test suite for skills/aphelion/scripts/aphelion.sh

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APHELION_BIN="${REPO_ROOT}/skills/aphelion/scripts/aphelion.sh"
APHELION_SHORT="${REPO_ROOT}/bin/aphelion"

TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

MOCK_BIN="${TMP_ROOT}/mock-bin"
LOG_DIR="${TMP_ROOT}/mock-logs"
mkdir -p "$MOCK_BIN" "$LOG_DIR"

# Mock ssh: records invocations and simulates exit code via MOCK_SSH_EXIT_CODE
cat > "${MOCK_BIN}/ssh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [ "${MOCK_SSH_DRAIN_STDIN:-0}" = "1" ]; then
  cat >/dev/null || true
fi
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

# Mock rsync: records invocations and simulates exit code via MOCK_RSYNC_EXIT_CODE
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
if [ -n "${MOCK_RSYNC_EXIT_CODE:-}" ]; then
  exit "${MOCK_RSYNC_EXIT_CODE}"
fi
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

# 1. Help output & short symlink
help_out="$("$APHELION_BIN" --help)"
assert_contains "$help_out" "Usage: aphelion.sh <command>" "help prints usage"
short_help="$("$APHELION_SHORT" --help)"
assert_contains "$short_help" "Usage: aphelion <command>" "bin/aphelion prints short usage"

# 2. init creates files, omits *.so/*.a/*.dylib, includes .aphelion.*.env, preserves existing
PROJ_INIT="${TMP_ROOT}/proj-init"
mkdir -p "$PROJ_INIT"
cd "$PROJ_INIT"
"$APHELION_BIN" init >/dev/null
assert_eq "1" "$([ -f .aphelion.env ] && echo 1 || echo 0)" "init creates .aphelion.env"
assert_eq "1" "$([ -f .aphelionignore ] && echo 1 || echo 0)" "init creates .aphelionignore"
ignore_contents="$(cat .aphelionignore)"
assert_contains "$ignore_contents" ".aphelion.*.env" "init ignores profile env files"
assert_not_contains "$ignore_contents" "*.so" "init does not blanket-ignore *.so"
assert_not_contains "$ignore_contents" "*.a" "init does not blanket-ignore *.a"
assert_not_contains "$ignore_contents" "*.dylib" "init does not blanket-ignore *.dylib"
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
mkdir -p "$PROJ/quic"
touch "$PROJ/main.cpp" "$PROJ/quic/server.key"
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
assert_contains "$calls" "[--exclude=.aphelion.*.env]" "push excludes profile env files"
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

# 4d. push and status support repeatable --exclude
reset_logs
"$APHELION_BIN" push --exclude 'quic/*.key' --exclude '*.pem' >/dev/null
calls="$(cat "${LOG_DIR}/calls.log")"
assert_contains "$calls" "[--exclude=quic/*.key]" "push forwards first --exclude"
assert_contains "$calls" "[--exclude=*.pem]" "push forwards second --exclude"

reset_logs
"$APHELION_BIN" status --exclude 'secrets/' >/dev/null
calls="$(cat "${LOG_DIR}/calls.log")"
assert_contains "$calls" "[--dry-run]" "status runs rsync dry-run"
assert_contains "$calls" "[--exclude=secrets/]" "status forwards --exclude"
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
assert_contains "$calls" "build-u26-build-" "build writes host/dir scoped history log"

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

# 4i. exec runs command in remote dir, supports --tty and --log, rejects --tty + --log
reset_logs
"$APHELION_BIN" exec -- uname -a >/dev/null
calls="$(cat "${LOG_DIR}/calls.log")"
assert_contains "$calls" 'cd "$HOME"/' "exec enters remote dir"
assert_contains "$calls" "'uname' '-a'" "exec quotes command arguments"

reset_logs
"$APHELION_BIN" exec --tty -- sudo id >/dev/null
calls="$(cat "${LOG_DIR}/calls.log")"
assert_contains "$calls" "[-t]" "exec --tty passes -t to ssh"
assert_contains "$calls" "'sudo' 'id'" "exec --tty runs command"

reset_logs
"$APHELION_BIN" exec --log client-run -- ./test_client >/dev/null
calls="$(cat "${LOG_DIR}/calls.log")"
assert_contains "$calls" "client-run.log" "exec --log writes named log"
assert_contains "$calls" "set -o pipefail" "exec --log enables pipefail"

rc=0
"$APHELION_BIN" exec --tty --log bad -- id >/dev/null 2>&1 || rc=$?
assert_eq "1" "$rc" "exec rejects combining --tty and --log"

rc=0
MOCK_SSH_EXIT_CODE=7 "$APHELION_BIN" exec -- false >/dev/null 2>&1 || rc=$?
assert_eq "7" "$rc" "exec propagates remote exit code"

# 4j. logs constructs tail command, supports list & custom names, rejects path traversal
reset_logs
"$APHELION_BIN" logs test 50 >/dev/null
calls="$(cat "${LOG_DIR}/calls.log")"
assert_contains "$calls" "tail -n 50" "logs uses requested line count"
assert_contains "$calls" "test-latest.log" "logs resolves test shortcut"

reset_logs
"$APHELION_BIN" logs client-run 20 >/dev/null
calls="$(cat "${LOG_DIR}/calls.log")"
assert_contains "$calls" "client-run.log" "logs checks .log fallback for custom name"

reset_logs
"$APHELION_BIN" logs list >/dev/null
calls="$(cat "${LOG_DIR}/calls.log")"
assert_contains "$calls" "ls -lt" "logs list lists remote log directory"

rc=0
"$APHELION_BIN" logs ../secret 10 >/dev/null 2>&1 || rc=$?
assert_eq "1" "$rc" "logs rejects path traversal"

# 5. Multi-host / profile / config & CMake Release/Debug/Target switching
PROJ_MULTI="${TMP_ROOT}/proj-multi"
mkdir -p "$PROJ_MULTI/quic"
touch "$PROJ_MULTI/main.cpp" "$PROJ_MULTI/quic/server.key"
cat > "${PROJ_MULTI}/.aphelion.env" <<'EOF'
APHELION_HOST="u25"
APHELION_REMOTE_DIR="~/workspace/cs-demo"
APHELION_CMAKE_ARGS="-DENABLE_QUIC=ON"
EOF
cat > "${PROJ_MULTI}/.aphelion.u26.env" <<'EOF'
APHELION_HOST="u26"
APHELION_EXCLUDES="quic/*.key"
EOF
cat > "${PROJ_MULTI}/custom.env" <<'EOF'
APHELION_HOST="custom-box"
APHELION_REMOTE_DIR="/opt/cs-demo"
EOF
cp "${REPO_ROOT}/.aphelionignore" "${PROJ_MULTI}/.aphelionignore"

cd "$PROJ_MULTI"

# 5a. -H before and after subcommand
reset_logs
"$APHELION_BIN" -H box-a push --dry-run >/dev/null
calls="$(cat "${LOG_DIR}/calls.log")"
assert_contains "$calls" "[./] [box-a:~/workspace/cs-demo/]" "-H before subcommand overrides host"

reset_logs
"$APHELION_BIN" push -H box-b --dry-run >/dev/null
calls="$(cat "${LOG_DIR}/calls.log")"
assert_contains "$calls" "[./] [box-b:~/workspace/cs-demo/]" "-H after subcommand overrides host"

# 5b. -p loads layered profile & APHELION_EXCLUDES, -c loads explicit config
reset_logs
"$APHELION_BIN" -p u26 push --dry-run >/dev/null
calls="$(cat "${LOG_DIR}/calls.log")"
assert_contains "$calls" "[./] [u26:~/workspace/cs-demo/]" "-p u26 uses profile host and base remote dir"
assert_contains "$calls" "[--exclude=quic/*.key]" "-p u26 applies profile APHELION_EXCLUDES"

reset_logs
"$APHELION_BIN" status -c custom.env >/dev/null
calls="$(cat "${LOG_DIR}/calls.log")"
assert_contains "$calls" "[./] [custom-box:/opt/cs-demo/]" "-c loads custom config file"

rc=0
"$APHELION_BIN" -p nonexistent status >/dev/null 2>&1 || rc=$?
assert_eq "1" "$rc" "rejects missing profile file"

# 5c. build --release --target --log-name & test --release
reset_logs
"$APHELION_BIN" -p u25 build --release --target test_server --target test_client --log-name u25-rel >/dev/null 2>&1 || true
# Wait: u25 profile doesn't exist in PROJ_MULTI, default is u25! Let's use default (u25):
reset_logs
"$APHELION_BIN" build --release --target test_server --target test_client --log-name u25-rel >/dev/null
calls="$(cat "${LOG_DIR}/calls.log")"
assert_contains "$calls" "cmake-build-release" "build --release uses cmake-build-release"
assert_contains "$calls" "Release" "build --release sets Release"
assert_contains "$calls" "-DENABLE_QUIC=ON" "build --release includes APHELION_CMAKE_ARGS"
assert_contains "$calls" "test_server" "build --target forwards test_server"
assert_contains "$calls" "test_client" "build --target forwards test_client"
assert_contains "$calls" "u25-rel.log" "build --log-name writes custom log"
assert_not_contains "$calls" "build-latest.log" "build --log-name does not clobber build-latest.log"

reset_logs
"$APHELION_BIN" build --no-sync --build-dir build-asan >/dev/null
calls="$(cat "${LOG_DIR}/calls.log")"
assert_contains "$calls" "build-asan" "build --build-dir overrides build dir"

reset_logs
"$APHELION_BIN" test --release --log-name rel-test >/dev/null
calls="$(cat "${LOG_DIR}/calls.log")"
assert_contains "$calls" "ctest --test-dir" "test --release runs ctest"
assert_contains "$calls" "cmake-build-release" "test --release tests cmake-build-release"
assert_contains "$calls" "rel-test.log" "test --log-name writes custom test log"

# 6. Background service management (bg start/status/logs/stop)
reset_logs
"$APHELION_BIN" bg start --name srv --sync -- ./cmake-build-debug/test_server --port 9000 >/dev/null
calls="$(cat "${LOG_DIR}/calls.log")"
assert_contains "$calls" "RSYNC_CALL:" "bg start --sync pushes first"
assert_contains "$calls" "setsid" "bg start uses setsid"
assert_contains "$calls" "bg-srv.pid" "bg start writes pid file"
assert_contains "$calls" "bg-srv.log" "bg start writes bg log file"
assert_contains "$calls" "test_server" "bg start runs target command"

reset_logs
"$APHELION_BIN" bg status srv >/dev/null
calls="$(cat "${LOG_DIR}/calls.log")"
assert_contains "$calls" "bg-srv.pid" "bg status inspects job pid"

reset_logs
"$APHELION_BIN" bg logs srv 40 >/dev/null
calls="$(cat "${LOG_DIR}/calls.log")"
assert_contains "$calls" "tail -n 40" "bg logs uses requested line count"
assert_contains "$calls" "bg-srv.log" "bg logs tails bg log"

reset_logs
"$APHELION_BIN" bg stop srv --force >/dev/null
calls="$(cat "${LOG_DIR}/calls.log")"
assert_contains "$calls" "kill -TERM" "bg stop sends SIGTERM"
assert_contains "$calls" "kill -KILL" "bg stop --force supports SIGKILL"

rc=0
"$APHELION_BIN" bg start --name ../evil -- true >/dev/null 2>&1 || rc=$?
assert_eq "1" "$rc" "bg rejects unsafe job name"

# 7. --tar fallback & check rsync hint
reset_logs
MOCK_SSH_DRAIN_STDIN=1 "$APHELION_BIN" push --tar --exclude 'quic/*.key' >/dev/null
calls="$(cat "${LOG_DIR}/calls.log")"
assert_not_contains "$calls" "RSYNC_CALL:" "push --tar skips rsync"
assert_contains "$calls" "tar -xzf - -C" "push --tar extracts via ssh"

dry_tar_out="$("$APHELION_BIN" push --tar --dry-run --exclude 'quic/*.key')"
assert_contains "$dry_tar_out" "main.cpp" "push --tar --dry-run lists included files"
assert_not_contains "$dry_tar_out" "server.key" "push --tar --dry-run respects --exclude"

rc=0
"$APHELION_BIN" push --tar --delete >/dev/null 2>&1 || rc=$?
assert_eq "1" "$rc" "push --tar rejects --delete"

reset_logs
"$APHELION_BIN" check >/dev/null
calls="$(cat "${LOG_DIR}/calls.log")"
assert_contains "$calls" "RSYNC_HINT:" "check includes rsync install hint for missing rsync"

reset_logs
"$APHELION_BIN" push --dry-run main.cpp >/dev/null
calls="$(cat "${LOG_DIR}/calls.log")"
assert_contains "$calls" "[./main.cpp] [u25:~/workspace/cs-demo/main.cpp]" "push supports single-file subpath"

rc=0
"$APHELION_BIN" push ../outside >/dev/null 2>&1 || rc=$?
assert_eq "1" "$rc" "push rejects path traversal"

# 8. Mechanical enforcement checks (typed config, excludes file, runtime SSH/sudo hints)
PROJ_ENF="${TMP_ROOT}/proj-enf"
mkdir -p "$PROJ_ENF"
cd "$PROJ_ENF"
cat > .aphelion.env <<'EOF'
APHELION_HOST="u26"
APHELION_REMOTE_DIR="~/workspace/demo"
EOF
rc=0
"$APHELION_BIN" push --dry-run >/dev/null 2>&1 || rc=$?
assert_eq "1" "$rc" "push rejects missing .aphelionignore when APHELION_EXCLUDES_FILE is set"

cp "${REPO_ROOT}/.aphelionignore" "${PROJ_ENF}/.aphelionignore"
for bad_host in "-oProxyCommand=evil" "ssh://u26" "bad host"; do
  cat > .aphelion.env <<EOF
APHELION_HOST="${bad_host}"
APHELION_REMOTE_DIR="~/workspace/demo"
EOF
  rc=0
  "$APHELION_BIN" status >/dev/null 2>&1 || rc=$?
  assert_eq "1" "$rc" "rejects unsafe APHELION_HOST=${bad_host}"
done

for bad_dir2 in "~/workspace/.." "/etc" "/Users"; do
  cat > .aphelion.env <<EOF
APHELION_HOST="u26"
APHELION_REMOTE_DIR="${bad_dir2}"
EOF
  rc=0
  "$APHELION_BIN" status >/dev/null 2>&1 || rc=$?
  assert_eq "1" "$rc" "rejects unsafe APHELION_REMOTE_DIR=${bad_dir2}"
done

cat > .aphelion.env <<'EOF'
APHELION_HOST="u26"
APHELION_REMOTE_DIR="~/workspace/demo"
APHELION_RSYNC_DELETE="yes"
EOF
rc=0
"$APHELION_BIN" push --dry-run >/dev/null 2>&1 || rc=$?
assert_eq "1" "$rc" "rejects non-boolean APHELION_RSYNC_DELETE"

cat > .aphelion.env <<'EOF'
APHELION_HOST="u26"
APHELION_REMOTE_DIR="~/workspace/demo"
APHELION_SSH_OPTS="-o BatchMode=no"
EOF
rc=0
"$APHELION_BIN" check >/dev/null 2>&1 || rc=$?
assert_eq "1" "$rc" "rejects BatchMode=no in APHELION_SSH_OPTS"

cat > .aphelion.env <<'EOF'
APHELION_HOST="u26"
APHELION_REMOTE_DIR="~/workspace/demo"
EOF
ssh_err=""
rc=0
ssh_err="$(MOCK_SSH_EXIT_CODE=255 "$APHELION_BIN" check 2>&1 >/dev/null)" || rc=$?
assert_eq "255" "$rc" "check propagates SSH failure exit code"
assert_contains "$ssh_err" "SSH_HINT:" "check emits SSH_HINT on SSH failure"

sudo_err=""
rc=0
sudo_err="$(MOCK_SSH_EXIT_CODE=1 "$APHELION_BIN" exec -- sudo apt-get update 2>&1 >/dev/null)" || rc=$?
assert_eq "1" "$rc" "exec propagates sudo failure exit code"
assert_contains "$sudo_err" "SUDO_HINT:" "exec emits SUDO_HINT on non-TTY sudo failure"

sudo_log_err=""
rc=0
sudo_log_err="$(MOCK_SSH_EXIT_CODE=1 "$APHELION_BIN" exec --log sudo-test -- sudo id 2>&1 >/dev/null)" || rc=$?
assert_eq "1" "$rc" "exec --log propagates sudo failure exit code"
assert_contains "$sudo_log_err" "SUDO_HINT:" "exec --log emits SUDO_HINT on non-TTY sudo failure"

"${REPO_ROOT}/tests/lint_repo.sh" >/dev/null
PASS_COUNT=$((PASS_COUNT + 1))

printf 'Tests passed: %d, failed: %d\n' "$PASS_COUNT" "$FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
