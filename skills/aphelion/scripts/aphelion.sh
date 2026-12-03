#!/usr/bin/env bash
set -euo pipefail

# Aphelion: portable rsync + ssh remote development CLI (Bash 3.2+ compatible).
# Delegates authentication and host permissions to ~/.ssh/config + SSH keys.

SCRIPT_NAME="aphelion.sh"

usage() {
  cat <<'EOF'
Usage: aphelion.sh <command> [options]

Commands:
  init                           Create .aphelion.env and .aphelionignore in CWD if missing
  check                          Read-only SSH, remote OS, rsync, and remote dir check
  status                         Read-only config summary, rsync dry-run diff, and log status
  push [--dry-run] [--delete]    Sync local project to APHELION_REMOTE_DIR
  pull [--dry-run] [subpath]     Pull files from APHELION_REMOTE_DIR to local (never --delete)
  build [--no-sync] [-- args...] Sync (unless --no-sync) and run APHELION_BUILD_CMD remotely
  test [--sync] [-- args...]     Run APHELION_TEST_CMD remotely (add --sync to push first)
  exec [--sync] -- <cmd...>      Execute a remote command inside APHELION_REMOTE_DIR
  logs [build|test|file] [lines] Tail remote log file (default: build, 100 lines)
  help, --help, -h               Show this help message

Configuration:
  Reads .aphelion.env from CWD (or $APHELION_CONFIG). Environment variables override file values.
EOF
}

die() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

log_info() {
  printf '[aphelion] %s\n' "$*"
}

load_config() {
  local config_file="${APHELION_CONFIG:-.aphelion.env}"

  # Preserve caller environment overrides across config sourcing (Bash 3.2 safe).
  local has_host="${APHELION_HOST+1}" val_host="${APHELION_HOST-}"
  local has_rdir="${APHELION_REMOTE_DIR+1}" val_rdir="${APHELION_REMOTE_DIR-}"
  local has_bdir="${APHELION_BUILD_DIR+1}" val_bdir="${APHELION_BUILD_DIR-}"
  local has_bcmd="${APHELION_BUILD_CMD+1}" val_bcmd="${APHELION_BUILD_CMD-}"
  local has_tcmd="${APHELION_TEST_CMD+1}" val_tcmd="${APHELION_TEST_CMD-}"
  local has_del="${APHELION_RSYNC_DELETE+1}" val_del="${APHELION_RSYNC_DELETE-}"
  local has_exc="${APHELION_EXCLUDES_FILE+1}" val_exc="${APHELION_EXCLUDES_FILE-}"
  local has_ldir="${APHELION_LOG_DIR+1}" val_ldir="${APHELION_LOG_DIR-}"
  local has_ssh="${APHELION_SSH_OPTS+1}" val_ssh="${APHELION_SSH_OPTS-}"

  if [ -f "$config_file" ]; then
    # shellcheck disable=SC1090
    source "$config_file"
  fi

  [ -n "$has_host" ] && APHELION_HOST="$val_host"
  [ -n "$has_rdir" ] && APHELION_REMOTE_DIR="$val_rdir"
  [ -n "$has_bdir" ] && APHELION_BUILD_DIR="$val_bdir"
  [ -n "$has_bcmd" ] && APHELION_BUILD_CMD="$val_bcmd"
  [ -n "$has_tcmd" ] && APHELION_TEST_CMD="$val_tcmd"
  [ -n "$has_del" ]  && APHELION_RSYNC_DELETE="$val_del"
  [ -n "$has_exc" ]  && APHELION_EXCLUDES_FILE="$val_exc"
  [ -n "$has_ldir" ] && APHELION_LOG_DIR="$val_ldir"
  [ -n "$has_ssh" ]  && APHELION_SSH_OPTS="$val_ssh"

  APHELION_HOST="${APHELION_HOST:-}"
  APHELION_REMOTE_DIR="${APHELION_REMOTE_DIR:-}"
  APHELION_BUILD_DIR="${APHELION_BUILD_DIR:-cmake-build-debug}"
  APHELION_BUILD_CMD="${APHELION_BUILD_CMD:-cmake -B cmake-build-debug -DCMAKE_BUILD_TYPE=Debug && cmake --build cmake-build-debug -j}"
  APHELION_TEST_CMD="${APHELION_TEST_CMD:-ctest --test-dir cmake-build-debug --output-on-failure}"
  APHELION_RSYNC_DELETE="${APHELION_RSYNC_DELETE:-false}"
  APHELION_EXCLUDES_FILE="${APHELION_EXCLUDES_FILE:-.aphelionignore}"
  APHELION_LOG_DIR="${APHELION_LOG_DIR:-.aphelion-logs}"
  APHELION_SSH_OPTS="${APHELION_SSH_OPTS:-}"
}

normalize_dir() {
  local d="$1"
  while [ "$d" != "/" ] && [ "${d%/}" != "$d" ]; do
    d="${d%/}"
  done
  printf '%s' "$d"
}

validate_remote_config() {
  if [ -z "$APHELION_HOST" ]; then
    die "APHELION_HOST is empty. Set it in .aphelion.env (or run '$SCRIPT_NAME init')."
  fi

  if [ -z "$APHELION_REMOTE_DIR" ]; then
    die "APHELION_REMOTE_DIR is empty. Set an explicit subdirectory in .aphelion.env."
  fi

  local normalized
  normalized="$(normalize_dir "$APHELION_REMOTE_DIR")"

  case "$normalized" in
    "/"|"~"|"~/"|"."|"..")
      die "Refusing dangerous APHELION_REMOTE_DIR='$APHELION_REMOTE_DIR'. Use an explicit project subdirectory (e.g., ~/workspace/my-project)."
      ;;
  esac

  case "$normalized" in
    /*|"~"/*)
      ;;
    *)
      die "APHELION_REMOTE_DIR='$APHELION_REMOTE_DIR' must be an absolute path (/...) or home-relative path (~/...)."
      ;;
  esac

  APHELION_REMOTE_DIR="$normalized"
}

# Single-quote a literal string for remote POSIX sh/bash.
sh_quote() {
  local s="$1"
  local sq="'\\''"
  printf "'%s'" "${s//\'/$sq}"
}

# Quote a remote path, preserving ~/ expansion on the remote host.
quote_remote_path() {
  local p="$1"
  case "$p" in
    "~/"*)
      local rest="${p#"~/"}"
      printf '"$HOME"/%s' "$(sh_quote "$rest")"
      ;;
    *)
      sh_quote "$p"
      ;;
  esac
}

build_ssh_cmd_array() {
  SSH_CMD=(ssh -o BatchMode=yes -o ConnectTimeout=10)
  if [ -n "$APHELION_SSH_OPTS" ]; then
    local opt
    for opt in $APHELION_SSH_OPTS; do
      SSH_CMD+=("$opt")
    done
  fi
}

build_rsync_ssh_transport() {
  local transport="ssh -o BatchMode=yes -o ConnectTimeout=10"
  if [ -n "$APHELION_SSH_OPTS" ]; then
    transport="${transport} ${APHELION_SSH_OPTS}"
  fi
  printf '%s' "$transport"
}

run_ssh() {
  local remote_script="$1"
  build_ssh_cmd_array
  "${SSH_CMD[@]}" "$APHELION_HOST" "$remote_script"
}

build_rsync_exclude_args() {
  RSYNC_EXCLUDES=(
    "--exclude=.git/"
    "--exclude=.aphelion.env"
    "--exclude=.aphelion-logs/"
  )
  if [ -n "$APHELION_EXCLUDES_FILE" ] && [ -f "$APHELION_EXCLUDES_FILE" ]; then
    RSYNC_EXCLUDES+=("--exclude-from=${APHELION_EXCLUDES_FILE}")
  fi
}

cmd_init() {
  local created=0
  if [ ! -f ".aphelion.env" ]; then
    if [ -f ".aphelion.env.example" ]; then
      cp ".aphelion.env.example" ".aphelion.env"
    else
      cat > ".aphelion.env" <<'EOF'
# Aphelion per-project remote configuration (gitignored).
# APHELION_HOST must match a Host alias in ~/.ssh/config with key-based auth.

APHELION_HOST="u26"
APHELION_REMOTE_DIR="~/workspace/my-project"
APHELION_BUILD_DIR="cmake-build-debug"
APHELION_BUILD_CMD="cmake -B cmake-build-debug -DCMAKE_BUILD_TYPE=Debug && cmake --build cmake-build-debug -j"
APHELION_TEST_CMD="ctest --test-dir cmake-build-debug --output-on-failure"
APHELION_RSYNC_DELETE="false"
APHELION_EXCLUDES_FILE=".aphelionignore"
APHELION_LOG_DIR=".aphelion-logs"
APHELION_SSH_OPTS=""
EOF
    fi
    log_info "Created .aphelion.env (edit APHELION_HOST and APHELION_REMOTE_DIR before syncing)."
    created=1
  else
    log_info ".aphelion.env already exists; leaving untouched."
  fi

  if [ ! -f ".aphelionignore" ]; then
    cat > ".aphelionignore" <<'EOF'
.git/
build/
cmake-build-*/
.cache/
.idea/
.vscode/
.DS_Store
.aphelion.env
.aphelion-logs/
*.o
*.obj
*.a
*.so
*.dylib
*.pyc
__pycache__/
node_modules/
EOF
    log_info "Created .aphelionignore."
    created=1
  else
    log_info ".aphelionignore already exists; leaving untouched."
  fi

  if [ "$created" -eq 0 ]; then
    log_info "Nothing to initialize."
  fi
}

cmd_check() {
  load_config
  validate_remote_config

  local q_remote
  q_remote="$(quote_remote_path "$APHELION_REMOTE_DIR")"

  log_info "Checking SSH connectivity to host '$APHELION_HOST' (BatchMode=yes)..."
  run_ssh "set -e
printf 'REMOTE_HOST_OK\n'
printf 'OS: '
uname -srm
if command -v rsync >/dev/null 2>&1; then
  printf 'RSYNC: '
  rsync --version | head -n 1
else
  printf 'RSYNC: missing\n'
fi
if [ -d ${q_remote} ]; then
  printf 'REMOTE_DIR: exists (%s)\n' ${q_remote}
else
  printf 'REMOTE_DIR: missing (will be created on push)\n'
fi"
}

cmd_status() {
  load_config
  validate_remote_config

  local q_remote q_logdir transport
  q_remote="$(quote_remote_path "$APHELION_REMOTE_DIR")"
  q_logdir="$(sh_quote "$APHELION_LOG_DIR")"
  transport="$(build_rsync_ssh_transport)"
  build_rsync_exclude_args

  log_info "Host:       $APHELION_HOST"
  log_info "Remote dir: $APHELION_REMOTE_DIR"
  log_info "Delete:     $APHELION_RSYNC_DELETE"
  log_info "Excludes:   ${APHELION_EXCLUDES_FILE:-<none>} (+ built-in .git/, .aphelion.env, .aphelion-logs/)"
  log_info "Build cmd:  $APHELION_BUILD_CMD"
  log_info "Test cmd:   $APHELION_TEST_CMD"

  local del_flag=()
  if [ "$APHELION_RSYNC_DELETE" = "true" ]; then
    del_flag=(--delete)
  fi

  log_info "Dry-run rsync diff (local -> ${APHELION_HOST}:${APHELION_REMOTE_DIR}/):"
  rsync -az --dry-run --itemize-changes \
    -e "$transport" \
    "${RSYNC_EXCLUDES[@]}" \
    ${del_flag[@]+"${del_flag[@]}"} \
    "./" "${APHELION_HOST}:${APHELION_REMOTE_DIR}/"

  log_info "Remote log status:"
  run_ssh "if [ -d ${q_remote}/${q_logdir} ]; then
  ls -lt ${q_remote}/${q_logdir} | head -n 6
else
  printf 'No remote log directory yet (%s/%s)\n' ${q_remote} ${q_logdir}
fi"
}

cmd_push() {
  load_config
  validate_remote_config

  local dry_run="false"
  local force_delete="$APHELION_RSYNC_DELETE"

  while [ $# -gt 0 ]; do
    case "$1" in
      --dry-run|-n)
        dry_run="true"
        ;;
      --delete)
        force_delete="true"
        ;;
      --help|-h)
        usage
        return 0
        ;;
      *)
        die "Unknown push option: $1"
        ;;
    esac
    shift
  done

  local q_remote transport
  q_remote="$(quote_remote_path "$APHELION_REMOTE_DIR")"
  transport="$(build_rsync_ssh_transport)"
  build_rsync_exclude_args

  local extra_flags=()
  if [ "$dry_run" = "true" ]; then
    extra_flags+=(--dry-run)
  fi
  if [ "$force_delete" = "true" ]; then
    extra_flags+=(--delete)
  fi

  if [ "$dry_run" != "true" ]; then
    log_info "Ensuring remote directory exists: $APHELION_REMOTE_DIR"
    run_ssh "mkdir -p ${q_remote}"
  fi

  log_info "Syncing ./ -> ${APHELION_HOST}:${APHELION_REMOTE_DIR}/ (dry_run=${dry_run}, delete=${force_delete})"
  rsync -az --itemize-changes \
    -e "$transport" \
    "${RSYNC_EXCLUDES[@]}" \
    ${extra_flags[@]+"${extra_flags[@]}"} \
    "./" "${APHELION_HOST}:${APHELION_REMOTE_DIR}/"
}

cmd_pull() {
  load_config
  validate_remote_config

  local dry_run="false"
  local subpath=""

  while [ $# -gt 0 ]; do
    case "$1" in
      --dry-run|-n)
        dry_run="true"
        ;;
      --help|-h)
        usage
        return 0
        ;;
      -*)
        die "Unknown pull option: $1"
        ;;
      *)
        if [ -n "$subpath" ]; then
          die "Unexpected extra argument to pull: $1"
        fi
        subpath="$1"
        ;;
    esac
    shift
  done

  if [ -n "$subpath" ]; then
    case "$subpath" in
      /*|*../*|..|*/..)
        die "Refusing unsafe pull subpath '$subpath'."
        ;;
    esac
  fi

  local transport
  transport="$(build_rsync_ssh_transport)"
  build_rsync_exclude_args

  local extra_flags=()
  if [ "$dry_run" = "true" ]; then
    extra_flags+=(--dry-run)
  fi

  local src="${APHELION_HOST}:${APHELION_REMOTE_DIR}/"
  local dst="./"
  if [ -n "$subpath" ]; then
    src="${APHELION_HOST}:${APHELION_REMOTE_DIR}/${subpath}"
    dst="./${subpath}"
    mkdir -p "$(dirname "$dst")"
  fi

  log_info "Pulling ${src} -> ${dst} (dry_run=${dry_run})"
  rsync -az --itemize-changes \
    -e "$transport" \
    "${RSYNC_EXCLUDES[@]}" \
    ${extra_flags[@]+"${extra_flags[@]}"} \
    "$src" "$dst"
}

run_remote_logged() {
  local label="$1"
  local base_cmd="$2"
  shift 2

  local full_cmd="$base_cmd"
  if [ $# -gt 0 ]; then
    local arg
    for arg in "$@"; do
      full_cmd="${full_cmd} $(sh_quote "$arg")"
    done
  fi

  local q_remote q_logdir q_logfile
  q_remote="$(quote_remote_path "$APHELION_REMOTE_DIR")"
  q_logdir="$(sh_quote "$APHELION_LOG_DIR")"
  q_logfile="$(sh_quote "${label}-latest.log")"

  local remote_log_rel="${APHELION_LOG_DIR}/${label}-latest.log"
  log_info "Running remote ${label} on ${APHELION_HOST} (log: ${APHELION_REMOTE_DIR}/${remote_log_rel})"

  local rc=0
  run_ssh "set -o pipefail
cd ${q_remote}
mkdir -p ${q_logdir}
bash -lc $(sh_quote "$full_cmd") 2>&1 | tee ${q_logdir}/${q_logfile}" || rc=$?

  log_info "Remote ${label} finished with exit code ${rc} (log: ${APHELION_REMOTE_DIR}/${remote_log_rel})"
  return "$rc"
}

cmd_build() {
  load_config
  validate_remote_config

  local do_sync="true"
  local extra_args=()

  while [ $# -gt 0 ]; do
    case "$1" in
      --no-sync)
        do_sync="false"
        ;;
      --)
        shift
        while [ $# -gt 0 ]; do
          extra_args+=("$1")
          shift
        done
        break
        ;;
      *)
        die "Unknown build option: $1 (pass extra build args after '--')"
        ;;
    esac
    shift
  done

  if [ "$do_sync" = "true" ]; then
    cmd_push
  fi

  run_remote_logged "build" "$APHELION_BUILD_CMD" ${extra_args[@]+"${extra_args[@]}"}
}

cmd_test() {
  load_config
  validate_remote_config

  local do_sync="false"
  local extra_args=()

  while [ $# -gt 0 ]; do
    case "$1" in
      --sync)
        do_sync="true"
        ;;
      --no-sync)
        do_sync="false"
        ;;
      --)
        shift
        while [ $# -gt 0 ]; do
          extra_args+=("$1")
          shift
        done
        break
        ;;
      *)
        die "Unknown test option: $1 (pass extra test args after '--')"
        ;;
    esac
    shift
  done

  if [ "$do_sync" = "true" ]; then
    cmd_push
  fi

  run_remote_logged "test" "$APHELION_TEST_CMD" ${extra_args[@]+"${extra_args[@]}"}
}

cmd_exec() {
  load_config
  validate_remote_config

  local do_sync="false"
  local cmd_parts=()

  while [ $# -gt 0 ]; do
    case "$1" in
      --sync)
        do_sync="true"
        ;;
      --)
        shift
        while [ $# -gt 0 ]; do
          cmd_parts+=("$1")
          shift
        done
        break
        ;;
      *)
        cmd_parts+=("$1")
        shift
        while [ $# -gt 0 ]; do
          cmd_parts+=("$1")
          shift
        done
        break
        ;;
    esac
    shift
  done

  if [ ${#cmd_parts[@]} -eq 0 ]; then
    die "Usage: $SCRIPT_NAME exec [--sync] -- <command...>"
  fi

  if [ "$do_sync" = "true" ]; then
    cmd_push
  fi

  local joined=""
  local part
  for part in "${cmd_parts[@]}"; do
    if [ -z "$joined" ]; then
      joined="$(sh_quote "$part")"
    else
      joined="${joined} $(sh_quote "$part")"
    fi
  done

  local q_remote
  q_remote="$(quote_remote_path "$APHELION_REMOTE_DIR")"

  local rc=0
  run_ssh "cd ${q_remote} && ${joined}" || rc=$?
  return "$rc"
}

cmd_logs() {
  load_config
  validate_remote_config

  local target="${1:-build}"
  local lines="${2:-100}"

  case "$lines" in
    *[!0-9]*|"")
      die "Line count must be a positive integer (got '$lines')."
      ;;
  esac

  local log_name
  case "$target" in
    build)
      log_name="build-latest.log"
      ;;
    test)
      log_name="test-latest.log"
      ;;
    */*|*..*)
      die "Refusing unsafe log filename '$target'."
      ;;
    *)
      log_name="$target"
      ;;
  esac

  local q_remote q_logdir q_file
  q_remote="$(quote_remote_path "$APHELION_REMOTE_DIR")"
  q_logdir="$(sh_quote "$APHELION_LOG_DIR")"
  q_file="$(sh_quote "$log_name")"

  log_info "Tailing last ${lines} lines of ${APHELION_REMOTE_DIR}/${APHELION_LOG_DIR}/${log_name}"
  run_ssh "if [ -f ${q_remote}/${q_logdir}/${q_file} ]; then
  tail -n ${lines} ${q_remote}/${q_logdir}/${q_file}
else
  printf 'Log file not found: %s/%s/%s\n' ${q_remote} ${q_logdir} ${q_file} >&2
  exit 1
fi"
}

main() {
  if [ $# -eq 0 ]; then
    usage
    exit 1
  fi

  local subcmd="$1"
  shift

  case "$subcmd" in
    init)           cmd_init "$@" ;;
    check)          cmd_check "$@" ;;
    status)         cmd_status "$@" ;;
    push)           cmd_push "$@" ;;
    pull)           cmd_pull "$@" ;;
    build)          cmd_build "$@" ;;
    test)           cmd_test "$@" ;;
    exec)           cmd_exec "$@" ;;
    logs)           cmd_logs "$@" ;;
    help|--help|-h) usage ;;
    *)
      die "Unknown command '$subcmd'. Run '$SCRIPT_NAME --help' for usage."
      ;;
  esac
}

main "$@"
