#!/usr/bin/env bash
set -euo pipefail

# Aphelion: portable rsync + ssh remote development CLI (Bash 3.2+ compatible).
# Delegates authentication and host permissions to ~/.ssh/config + SSH keys.

SCRIPT_NAME="$(basename "$0")"

DEFAULT_BUILD_CMD_LEGACY="cmake -B cmake-build-debug -DCMAKE_BUILD_TYPE=Debug && cmake --build cmake-build-debug -j"
DEFAULT_TEST_CMD_LEGACY="ctest --test-dir cmake-build-debug --output-on-failure"

CLI_HOST=""
CLI_CONFIG=""
CLI_PROFILE=""
CLI_EXCLUDES=()

usage() {
  cat <<EOF
Usage: $SCRIPT_NAME <command> [options]

Global Options (accepted before or after <command>, before '--'; pass -H/-p/-c flags rather than ENV=... prefixes):
  -H, --host <alias>             Override APHELION_HOST (SSH host alias)
  -p, --profile <name>           Load .aphelion.<name>.env (layered on .aphelion.env)
  -c, --config <file>            Load an explicit env file instead of .aphelion.env

Commands:
  init                           Create .aphelion.env and .aphelionignore in CWD if missing
  check                          Read-only SSH, remote OS, rsync, and remote dir check
  status [--exclude <pat>]       Read-only config summary, rsync dry-run diff, and log status
  push [--dry-run] [--delete] [--tar] [--exclude <pat>]... [subpath]
                                 Sync local project (or subpath) to APHELION_REMOTE_DIR
  pull [--dry-run] [--exclude <pat>]... [subpath]
                                 Pull files from APHELION_REMOTE_DIR to local (never --delete)
  build [--no-sync] [--tar] [--debug|--release] [--build-dir <dir>] [--target <t>]...
        [--log-name <name>] [--exclude <pat>]... [-- args...]
                                 Sync (unless --no-sync) and build remotely with log capture
  test [--sync] [--tar] [--debug|--release] [--build-dir <dir>]
       [--log-name <name>] [--exclude <pat>]... [-- args...]
                                 Run tests remotely (add --sync to push first)
  exec [--sync] [--tar] [-t|--tty] [--log <name>] [--exclude <pat>]... -- <cmd...>
                                 Execute a remote command inside APHELION_REMOTE_DIR
  bg start [--name <name>] [--sync] [--tar] [--exclude <pat>]... -- <cmd...>
                                 Start a detached remote background process (setsid + log + pid)
  bg status [name]               Show status of remote background job(s)
  bg logs [name] [lines]         Tail remote background job log (default: 100 lines)
  bg stop [name|--all] [--force] Stop remote background job(s) (SIGTERM, or SIGKILL with --force)
  logs [build|test|list|name] [lines]
                                 Tail remote log file or list logs (default: build, 100 lines)
  help, --help, -h               Show this help message

Configuration:
  Reads .aphelion.env (or -p <name> -> .aphelion.<name>.env, or -c <file> / \$APHELION_CONFIG).
  Environment variables override config file values; CLI flags override both.
EOF
}

die() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

log_info() {
  printf '[aphelion] %s\n' "$*"
}

validate_identifier() {
  local val="$1"
  local kind="$2"
  case "$val" in
    ""|*/*|*..*)
      die "Refusing unsafe ${kind} '${val}'."
      ;;
  esac
  case "$val" in
    *[!A-Za-z0-9._-]*)
      die "${kind} '${val}' may only contain [A-Za-z0-9._-]."
      ;;
  esac
}

load_config() {
  # Preserve caller environment overrides across config sourcing (Bash 3.2 safe).
  local has_host="${APHELION_HOST+1}" val_host="${APHELION_HOST-}"
  local has_rdir="${APHELION_REMOTE_DIR+1}" val_rdir="${APHELION_REMOTE_DIR-}"
  local has_bdir="${APHELION_BUILD_DIR+1}" val_bdir="${APHELION_BUILD_DIR-}"
  local has_btype="${APHELION_BUILD_TYPE+1}" val_btype="${APHELION_BUILD_TYPE-}"
  local has_bcmd="${APHELION_BUILD_CMD+1}" val_bcmd="${APHELION_BUILD_CMD-}"
  local has_tcmd="${APHELION_TEST_CMD+1}" val_tcmd="${APHELION_TEST_CMD-}"
  local has_cargs="${APHELION_CMAKE_ARGS+1}" val_cargs="${APHELION_CMAKE_ARGS-}"
  local has_del="${APHELION_RSYNC_DELETE+1}" val_del="${APHELION_RSYNC_DELETE-}"
  local has_excf="${APHELION_EXCLUDES_FILE+1}" val_excf="${APHELION_EXCLUDES_FILE-}"
  local has_exc="${APHELION_EXCLUDES+1}" val_exc="${APHELION_EXCLUDES-}"
  local has_ldir="${APHELION_LOG_DIR+1}" val_ldir="${APHELION_LOG_DIR-}"
  local has_ssh="${APHELION_SSH_OPTS+1}" val_ssh="${APHELION_SSH_OPTS-}"

  local cfg="${CLI_CONFIG:-${APHELION_CONFIG:-}}"
  local prof="${CLI_PROFILE:-${APHELION_PROFILE:-}}"

  if [ -n "$cfg" ]; then
    [ -f "$cfg" ] || die "Config file not found: $cfg"
    # shellcheck disable=SC1090
    source "$cfg"
  elif [ -n "$prof" ]; then
    validate_identifier "$prof" "profile name"
    local prof_file=".aphelion.${prof}.env"
    if [ -f ".aphelion.env" ]; then
      # shellcheck disable=SC1091
      source ".aphelion.env"
    fi
    [ -f "$prof_file" ] || die "Profile config not found: $prof_file (create it or pass -c <file>)."
    # shellcheck disable=SC1090
    source "$prof_file"
  else
    if [ -f ".aphelion.env" ]; then
      # shellcheck disable=SC1091
      source ".aphelion.env"
    fi
  fi

  [ -n "$has_host" ]  && APHELION_HOST="$val_host"
  [ -n "$has_rdir" ]  && APHELION_REMOTE_DIR="$val_rdir"
  [ -n "$has_bdir" ]  && APHELION_BUILD_DIR="$val_bdir"
  [ -n "$has_btype" ] && APHELION_BUILD_TYPE="$val_btype"
  [ -n "$has_bcmd" ]  && APHELION_BUILD_CMD="$val_bcmd"
  [ -n "$has_tcmd" ]  && APHELION_TEST_CMD="$val_tcmd"
  [ -n "$has_cargs" ] && APHELION_CMAKE_ARGS="$val_cargs"
  [ -n "$has_del" ]   && APHELION_RSYNC_DELETE="$val_del"
  [ -n "$has_excf" ]  && APHELION_EXCLUDES_FILE="$val_excf"
  [ -n "$has_exc" ]   && APHELION_EXCLUDES="$val_exc"
  [ -n "$has_ldir" ]  && APHELION_LOG_DIR="$val_ldir"
  [ -n "$has_ssh" ]   && APHELION_SSH_OPTS="$val_ssh"

  if [ -n "$CLI_HOST" ]; then
    APHELION_HOST="$CLI_HOST"
  fi

  APHELION_HOST="${APHELION_HOST:-}"
  APHELION_REMOTE_DIR="${APHELION_REMOTE_DIR:-}"
  APHELION_BUILD_TYPE="${APHELION_BUILD_TYPE:-Debug}"
  APHELION_BUILD_DIR="${APHELION_BUILD_DIR:-cmake-build-debug}"
  APHELION_CMAKE_ARGS="${APHELION_CMAKE_ARGS:-}"
  APHELION_BUILD_CMD="${APHELION_BUILD_CMD:-}"
  APHELION_TEST_CMD="${APHELION_TEST_CMD:-}"
  APHELION_RSYNC_DELETE="${APHELION_RSYNC_DELETE:-false}"
  APHELION_EXCLUDES_FILE="${APHELION_EXCLUDES_FILE:-.aphelionignore}"
  APHELION_EXCLUDES="${APHELION_EXCLUDES:-}"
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
    die "APHELION_HOST is empty. Set it in .aphelion.env, use -H <host>, or run '$SCRIPT_NAME init'."
  fi

  case "$APHELION_HOST" in
    -*|*[[:space:]]*|*://*)
      die "Refusing unsafe APHELION_HOST='$APHELION_HOST'."
      ;;
  esac

  if [ -z "$APHELION_REMOTE_DIR" ]; then
    die "APHELION_REMOTE_DIR is empty. Set an explicit subdirectory in .aphelion.env."
  fi

  local normalized
  normalized="$(normalize_dir "$APHELION_REMOTE_DIR")"

  case "$normalized" in
    "/"|"~"|"~/"|"."|".."|*/..|*/../*|../*)
      die "Refusing dangerous APHELION_REMOTE_DIR='$APHELION_REMOTE_DIR'. Use an explicit project subdirectory (e.g., ~/workspace/my-project)."
      ;;
    /home|/Users|/root|/etc|/var|/usr|/bin|/sbin|/opt|/tmp)
      die "Refusing system root APHELION_REMOTE_DIR='$APHELION_REMOTE_DIR'. Use a project subdirectory."
      ;;
  esac

  case "$normalized" in
    /*|"~"/*)
      ;;
    *)
      die "APHELION_REMOTE_DIR='$APHELION_REMOTE_DIR' must be an absolute path (/...) or home-relative path (~/...)."
      ;;
  esac

  case "$APHELION_RSYNC_DELETE" in
    true|false) ;;
    *) die "APHELION_RSYNC_DELETE must be 'true' or 'false' (got '$APHELION_RSYNC_DELETE')." ;;
  esac

  case "$APHELION_SSH_OPTS" in
    *BatchMode=no*|*PasswordAuthentication=yes*)
      die "Refusing APHELION_SSH_OPTS='$APHELION_SSH_OPTS' (BatchMode=yes must remain enabled)."
      ;;
  esac

  APHELION_REMOTE_DIR="$normalized"
}

validate_excludes_file() {
  if [ -n "$APHELION_EXCLUDES_FILE" ] && [ ! -f "$APHELION_EXCLUDES_FILE" ]; then
    die "Excludes file '$APHELION_EXCLUDES_FILE' not found. Run '$SCRIPT_NAME init' or set APHELION_EXCLUDES_FILE=\"\"."
  fi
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
  local use_tty="${1:-false}"
  SSH_CMD=(ssh -o BatchMode=yes -o ConnectTimeout=10)
  if [ "$use_tty" = "true" ]; then
    SSH_CMD+=(-t)
  fi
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
  build_ssh_cmd_array "false"
  "${SSH_CMD[@]}" "$APHELION_HOST" "$remote_script"
}

run_ssh_tty() {
  local remote_script="$1"
  build_ssh_cmd_array "true"
  "${SSH_CMD[@]}" "$APHELION_HOST" "$remote_script"
}

build_rsync_exclude_args() {
  RSYNC_EXCLUDES=(
    "--exclude=.git/"
    "--exclude=.aphelion.env"
    "--exclude=.aphelion-logs/"
    "--exclude=.aphelion.*.env"
  )
  if [ -n "$APHELION_EXCLUDES_FILE" ] && [ -f "$APHELION_EXCLUDES_FILE" ]; then
    RSYNC_EXCLUDES+=("--exclude-from=${APHELION_EXCLUDES_FILE}")
  fi
  if [ -n "$APHELION_EXCLUDES" ]; then
    local pat
    set -f
    for pat in $APHELION_EXCLUDES; do
      RSYNC_EXCLUDES+=("--exclude=${pat}")
    done
    set +f
  fi
  if [ ${#CLI_EXCLUDES[@]} -gt 0 ]; then
    local pat
    for pat in "${CLI_EXCLUDES[@]}"; do
      RSYNC_EXCLUDES+=("--exclude=${pat}")
    done
  fi
}

# Build tar exclude arguments and optional cleaned temp exclude file (sets TAR_EXCLUDES and TAR_TMP_EXCL_FILE).
build_tar_exclude_args() {
  TAR_TMP_EXCL_FILE=""
  TAR_EXCLUDES=(
    "--exclude=.git"
    "--exclude=.aphelion.env"
    "--exclude=.aphelion.*.env"
    "--exclude=.aphelion-logs"
  )
  if [ -n "$APHELION_EXCLUDES_FILE" ] && [ -f "$APHELION_EXCLUDES_FILE" ]; then
    TAR_TMP_EXCL_FILE="$(mktemp)"
    grep -vE '^[[:space:]]*(#|$)' "$APHELION_EXCLUDES_FILE" > "$TAR_TMP_EXCL_FILE" || true
    if [ -s "$TAR_TMP_EXCL_FILE" ]; then
      TAR_EXCLUDES+=("-X" "$TAR_TMP_EXCL_FILE")
    fi
  fi
  if [ -n "$APHELION_EXCLUDES" ]; then
    local pat
    set -f
    for pat in $APHELION_EXCLUDES; do
      TAR_EXCLUDES+=("--exclude=${pat}")
    done
    set +f
  fi
  if [ ${#CLI_EXCLUDES[@]} -gt 0 ]; then
    local pat
    for pat in "${CLI_EXCLUDES[@]}"; do
      TAR_EXCLUDES+=("--exclude=${pat}")
    done
  fi
}

resolve_build_cmd() {
  local cli_type="$1"
  local cli_dir="$2"
  shift 2

  local eff_type="${cli_type:-$APHELION_BUILD_TYPE}"
  local eff_dir=""
  if [ -n "$cli_dir" ]; then
    eff_dir="$cli_dir"
  elif [ "$cli_type" = "Release" ]; then
    eff_dir="cmake-build-release"
  elif [ "$cli_type" = "Debug" ]; then
    eff_dir="cmake-build-debug"
  else
    eff_dir="$APHELION_BUILD_DIR"
  fi

  RESOLVED_BUILD_DIR="$eff_dir"
  RESOLVED_BUILD_TYPE="$eff_type"

  if [ -z "$APHELION_BUILD_CMD" ] || [ "$APHELION_BUILD_CMD" = "$DEFAULT_BUILD_CMD_LEGACY" ]; then
    local q_dir q_type cmd
    q_dir="$(sh_quote "$eff_dir")"
    q_type="$(sh_quote "$eff_type")"
    cmd="cmake -B ${q_dir} -DCMAKE_BUILD_TYPE=${q_type}"
    if [ -n "$APHELION_CMAKE_ARGS" ]; then
      cmd="${cmd} ${APHELION_CMAKE_ARGS}"
    fi
    cmd="${cmd} && cmake --build ${q_dir} -j"
    if [ $# -gt 0 ]; then
      cmd="${cmd} --target"
      local t
      for t in "$@"; do
        cmd="${cmd} $(sh_quote "$t")"
      done
    fi
    RESOLVED_BUILD_CMD="$cmd"
  else
    if [ -n "$cli_type" ] || [ -n "$cli_dir" ]; then
      log_info "WARNING: APHELION_BUILD_CMD is custom; ignoring --debug/--release/--build-dir override." >&2
    fi
    RESOLVED_BUILD_CMD="$APHELION_BUILD_CMD"
    if [ $# -gt 0 ]; then
      RESOLVED_BUILD_CMD="${RESOLVED_BUILD_CMD} --target"
      local t
      for t in "$@"; do
        RESOLVED_BUILD_CMD="${RESOLVED_BUILD_CMD} $(sh_quote "$t")"
      done
    fi
  fi
}

resolve_test_cmd() {
  local cli_type="$1"
  local cli_dir="$2"

  local eff_dir=""
  if [ -n "$cli_dir" ]; then
    eff_dir="$cli_dir"
  elif [ "$cli_type" = "Release" ]; then
    eff_dir="cmake-build-release"
  elif [ "$cli_type" = "Debug" ]; then
    eff_dir="cmake-build-debug"
  else
    eff_dir="$APHELION_BUILD_DIR"
  fi

  RESOLVED_TEST_DIR="$eff_dir"

  if [ -z "$APHELION_TEST_CMD" ] || [ "$APHELION_TEST_CMD" = "$DEFAULT_TEST_CMD_LEGACY" ]; then
    RESOLVED_TEST_CMD="ctest --test-dir $(sh_quote "$eff_dir") --output-on-failure"
  else
    if [ -n "$cli_type" ] || [ -n "$cli_dir" ]; then
      log_info "WARNING: APHELION_TEST_CMD is custom; ignoring --debug/--release/--build-dir override." >&2
    fi
    RESOLVED_TEST_CMD="$APHELION_TEST_CMD"
  fi
}

normalize_log_filename() {
  local name="$1"
  validate_identifier "$name" "log name"
  case "$name" in
    *.log) printf '%s' "$name" ;;
    *)     printf '%s.log' "$name" ;;
  esac
}

sanitize_tag() {
  local s="$1"
  printf '%s' "$s" | tr -c 'A-Za-z0-9._-' '_' | sed 's/^_*//;s/_*$//'
}

cmd_init() {
  local created=0
  if [ ! -f ".aphelion.env" ]; then
    local script_dir example_file=""
    script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    if [ -f "${script_dir}/../../../.aphelion.env.example" ]; then
      example_file="${script_dir}/../../../.aphelion.env.example"
    fi
    if [ -f ".aphelion.env.example" ]; then
      cp ".aphelion.env.example" ".aphelion.env"
    elif [ -n "$example_file" ]; then
      cp "$example_file" ".aphelion.env"
    else
      cat > ".aphelion.env" <<'EOF'
# Aphelion per-project remote configuration (gitignored).
# APHELION_HOST must match a Host alias in ~/.ssh/config with key-based auth.
# For multi-host setups, create .aphelion.<profile>.env and pass '-p <profile>'.

APHELION_HOST="u26"
APHELION_REMOTE_DIR="~/workspace/my-project"
APHELION_BUILD_TYPE="Debug"
APHELION_BUILD_DIR="cmake-build-debug"
APHELION_CMAKE_ARGS=""
# Leave APHELION_BUILD_CMD / APHELION_TEST_CMD empty to allow --debug / --release / --build-dir / --target switching.
APHELION_BUILD_CMD=""
APHELION_TEST_CMD=""
APHELION_RSYNC_DELETE="false"
APHELION_EXCLUDES_FILE=".aphelionignore"
APHELION_EXCLUDES=""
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
.aphelion.*.env
.aphelion-logs/
*.o
*.obj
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
  while [ $# -gt 0 ]; do
    case "$1" in
      -H|--host)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_HOST="$2"
        shift 2
        continue
        ;;
      --host=*)
        CLI_HOST="${1#*=}"
        shift
        continue
        ;;
      -p|--profile)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_PROFILE="$2"
        shift 2
        continue
        ;;
      --profile=*)
        CLI_PROFILE="${1#*=}"
        shift
        continue
        ;;
      -c|--config)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_CONFIG="$2"
        shift 2
        continue
        ;;
      --config=*)
        CLI_CONFIG="${1#*=}"
        shift
        continue
        ;;
      --help|-h)
        usage
        return 0
        ;;
      *)
        die "Unknown check option: $1"
        ;;
    esac
  done

  load_config
  validate_remote_config

  local q_remote
  q_remote="$(quote_remote_path "$APHELION_REMOTE_DIR")"

  log_info "Checking SSH connectivity to host '$APHELION_HOST' (BatchMode=yes)..."
  local rc=0
  run_ssh "set -e
printf 'REMOTE_HOST_OK\n'
printf 'OS: '
uname -srm
if command -v rsync >/dev/null 2>&1; then
  printf 'RSYNC: '
  rsync --version | head -n 1
else
  printf 'RSYNC: missing\n'
  printf 'RSYNC_HINT: Install rsync on remote (e.g. sudo apt-get install -y rsync or sudo dnf install -y rsync), or pass --tar to push.\n'
fi
if [ -d ${q_remote} ]; then
  printf 'REMOTE_DIR: exists (%s)\n' ${q_remote}
else
  printf 'REMOTE_DIR: missing (will be created on push)\n'
fi" || rc=$?
  if [ "$rc" -ne 0 ]; then
    printf 'SSH_HINT: Verify '\''Host %s'\'' in ~/.ssh/config (IdentityFile, IdentitiesOnly yes, ControlMaster auto, ControlPath ~/.ssh/cm-%%r@%%h:%%p, ControlPersist 10m), check '\''ssh-add -l'\'' for publickey errors, or run '\''ssh %s'\'' once to accept host key.\n' "$APHELION_HOST" "$APHELION_HOST" >&2
    return "$rc"
  fi
}

cmd_status() {
  while [ $# -gt 0 ]; do
    case "$1" in
      -H|--host)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_HOST="$2"
        shift 2
        continue
        ;;
      --host=*)
        CLI_HOST="${1#*=}"
        shift
        continue
        ;;
      -p|--profile)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_PROFILE="$2"
        shift 2
        continue
        ;;
      --profile=*)
        CLI_PROFILE="${1#*=}"
        shift
        continue
        ;;
      -c|--config)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_CONFIG="$2"
        shift 2
        continue
        ;;
      --config=*)
        CLI_CONFIG="${1#*=}"
        shift
        continue
        ;;
      --exclude)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_EXCLUDES+=("$2")
        shift 2
        continue
        ;;
      --exclude=*)
        CLI_EXCLUDES+=("${1#*=}")
        shift
        continue
        ;;
      --help|-h)
        usage
        return 0
        ;;
      *)
        die "Unknown status option: $1"
        ;;
    esac
  done

  load_config
  validate_remote_config
  validate_excludes_file
  resolve_build_cmd "" ""
  resolve_test_cmd "" ""

  local q_remote q_logdir transport
  q_remote="$(quote_remote_path "$APHELION_REMOTE_DIR")"
  q_logdir="$(sh_quote "$APHELION_LOG_DIR")"
  transport="$(build_rsync_ssh_transport)"
  build_rsync_exclude_args

  local prof_display="${CLI_PROFILE:-${APHELION_PROFILE:-<default>}}"
  log_info "Profile:    $prof_display"
  log_info "Host:       $APHELION_HOST"
  log_info "Remote dir: $APHELION_REMOTE_DIR"
  log_info "Delete:     $APHELION_RSYNC_DELETE"
  log_info "Excludes:   ${APHELION_EXCLUDES_FILE:-<none>} (+ built-in .git/, .aphelion*.env, .aphelion-logs/, ${#CLI_EXCLUDES[@]} CLI)"
  log_info "Build cmd:  $RESOLVED_BUILD_CMD"
  log_info "Test cmd:   $RESOLVED_TEST_CMD"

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
  ls -lt ${q_remote}/${q_logdir} | head -n 10
else
  printf 'No remote log directory yet (%s/%s)\n' ${q_remote} ${q_logdir}
fi"
}

run_push() {
  local dry_run="$1"
  local force_delete="$2"
  local use_tar="$3"
  local subpath="${4:-}"

  validate_excludes_file

  if [ -n "$subpath" ]; then
    case "$subpath" in
      /*|*../*|..|*/..)
        die "Refusing unsafe push subpath '$subpath'."
        ;;
    esac
    [ -e "./${subpath}" ] || die "Local push subpath not found: ./${subpath}"
  fi

  local q_remote
  q_remote="$(quote_remote_path "$APHELION_REMOTE_DIR")"

  if [ "$use_tar" = "true" ]; then
    if [ "$force_delete" = "true" ]; then
      die "--tar cannot be combined with --delete. Install rsync on ${APHELION_HOST} for --delete support."
    fi
    build_tar_exclude_args
    local tar_target="."
    [ -n "$subpath" ] && tar_target="./${subpath}"
    if [ "$dry_run" = "true" ]; then
      log_info "Dry-run tar sync ${tar_target} -> ${APHELION_HOST}:${APHELION_REMOTE_DIR}/"
      local rc=0
      COPYFILE_DISABLE=1 tar "${TAR_EXCLUDES[@]}" -cf - "$tar_target" | tar -tf - || rc=$?
      [ -n "$TAR_TMP_EXCL_FILE" ] && rm -f "$TAR_TMP_EXCL_FILE"
      return "$rc"
    fi
    log_info "Syncing via tar over SSH: ${tar_target} -> ${APHELION_HOST}:${APHELION_REMOTE_DIR}/"
    local rc=0
    COPYFILE_DISABLE=1 tar "${TAR_EXCLUDES[@]}" -czf - "$tar_target" | run_ssh "mkdir -p ${q_remote} && tar -xzf - -C ${q_remote}" || rc=$?
    [ -n "$TAR_TMP_EXCL_FILE" ] && rm -f "$TAR_TMP_EXCL_FILE"
    return "$rc"
  fi

  local transport
  transport="$(build_rsync_ssh_transport)"
  build_rsync_exclude_args

  local extra_flags=()
  if [ "$dry_run" = "true" ]; then
    extra_flags+=(--dry-run)
  fi
  if [ "$force_delete" = "true" ]; then
    extra_flags+=(--delete)
  fi

  local src="./"
  local dst="${APHELION_HOST}:${APHELION_REMOTE_DIR}/"
  local remote_mkdir="$APHELION_REMOTE_DIR"
  if [ -n "$subpath" ]; then
    src="./${subpath}"
    dst="${APHELION_HOST}:${APHELION_REMOTE_DIR}/${subpath}"
    local parent
    parent="$(dirname "$subpath")"
    if [ "$parent" != "." ]; then
      remote_mkdir="${APHELION_REMOTE_DIR}/${parent}"
    fi
  fi

  if [ "$dry_run" != "true" ]; then
    local q_mkdir
    q_mkdir="$(quote_remote_path "$remote_mkdir")"
    log_info "Ensuring remote directory exists: $remote_mkdir"
    run_ssh "mkdir -p ${q_mkdir}"
  fi

  log_info "Syncing ${src} -> ${dst} (dry_run=${dry_run}, delete=${force_delete})"
  local rc=0
  rsync -az --itemize-changes \
    -e "$transport" \
    "${RSYNC_EXCLUDES[@]}" \
    ${extra_flags[@]+"${extra_flags[@]}"} \
    "$src" "$dst" || rc=$?

  if [ "$rc" -eq 12 ] || [ "$rc" -eq 127 ]; then
    log_info "Hint: if rsync is missing on ${APHELION_HOST}, run '$SCRIPT_NAME check', install rsync remotely, or retry with '--tar'." >&2
  fi
  return "$rc"
}

cmd_push() {
  local dry_run="false"
  local cli_delete="false"
  local use_tar="false"
  local subpath=""

  while [ $# -gt 0 ]; do
    case "$1" in
      -H|--host)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_HOST="$2"
        shift 2
        continue
        ;;
      --host=*)
        CLI_HOST="${1#*=}"
        shift
        continue
        ;;
      -p|--profile)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_PROFILE="$2"
        shift 2
        continue
        ;;
      --profile=*)
        CLI_PROFILE="${1#*=}"
        shift
        continue
        ;;
      -c|--config)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_CONFIG="$2"
        shift 2
        continue
        ;;
      --config=*)
        CLI_CONFIG="${1#*=}"
        shift
        continue
        ;;
      --dry-run|-n)
        dry_run="true"
        ;;
      --delete)
        cli_delete="true"
        ;;
      --tar)
        use_tar="true"
        ;;
      --exclude)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_EXCLUDES+=("$2")
        shift 2
        continue
        ;;
      --exclude=*)
        CLI_EXCLUDES+=("${1#*=}")
        shift
        continue
        ;;
      --help|-h)
        usage
        return 0
        ;;
      -*)
        die "Unknown push option: $1"
        ;;
      *)
        if [ -n "$subpath" ]; then
          die "Unexpected extra argument to push: $1"
        fi
        subpath="$1"
        ;;
    esac
    shift
  done

  load_config
  validate_remote_config

  local force_delete="$APHELION_RSYNC_DELETE"
  if [ "$cli_delete" = "true" ]; then
    force_delete="true"
  fi

  run_push "$dry_run" "$force_delete" "$use_tar" "$subpath"
}

cmd_pull() {
  local dry_run="false"
  local subpath=""

  while [ $# -gt 0 ]; do
    case "$1" in
      -H|--host)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_HOST="$2"
        shift 2
        continue
        ;;
      --host=*)
        CLI_HOST="${1#*=}"
        shift
        continue
        ;;
      -p|--profile)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_PROFILE="$2"
        shift 2
        continue
        ;;
      --profile=*)
        CLI_PROFILE="${1#*=}"
        shift
        continue
        ;;
      -c|--config)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_CONFIG="$2"
        shift 2
        continue
        ;;
      --config=*)
        CLI_CONFIG="${1#*=}"
        shift
        continue
        ;;
      --dry-run|-n)
        dry_run="true"
        ;;
      --exclude)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_EXCLUDES+=("$2")
        shift 2
        continue
        ;;
      --exclude=*)
        CLI_EXCLUDES+=("${1#*=}")
        shift
        continue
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

  load_config
  validate_remote_config
  validate_excludes_file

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
  local custom_log_name="$2"
  local scope_tag="$3"
  local base_cmd="$4"
  shift 4

  local full_cmd="$base_cmd"
  if [ $# -gt 0 ]; then
    local arg
    for arg in "$@"; do
      full_cmd="${full_cmd} $(sh_quote "$arg")"
    done
  fi

  local q_remote q_logdir
  q_remote="$(quote_remote_path "$APHELION_REMOTE_DIR")"
  q_logdir="$(sh_quote "$APHELION_LOG_DIR")"

  local rc=0
  if [ -n "$custom_log_name" ]; then
    local log_file q_logfile remote_log_rel
    log_file="$(normalize_log_filename "$custom_log_name")"
    q_logfile="$(sh_quote "$log_file")"
    remote_log_rel="${APHELION_LOG_DIR}/${log_file}"
    log_info "Running remote ${label} on ${APHELION_HOST} (log: ${APHELION_REMOTE_DIR}/${remote_log_rel})"

    run_ssh "set -o pipefail
cd ${q_remote}
mkdir -p ${q_logdir}
bash -lc $(sh_quote "$full_cmd") 2>&1 | tee ${q_logdir}/${q_logfile}" || rc=$?

    log_info "Remote ${label} finished with exit code ${rc} (log: ${APHELION_REMOTE_DIR}/${remote_log_rel})"
    return "$rc"
  fi

  local latest_file hist_prefix ts hist_file q_latest q_hist q_prefix remote_latest_rel
  latest_file="${label}-latest.log"
  ts="$(date +%Y%m%d-%H%M%S)"
  if [ -n "$scope_tag" ]; then
    hist_prefix="${label}-${scope_tag}"
  else
    hist_prefix="${label}"
  fi
  hist_file="${hist_prefix}-${ts}.log"

  q_latest="$(sh_quote "$latest_file")"
  q_hist="$(sh_quote "$hist_file")"
  q_prefix="$(sh_quote "${label}-")"
  remote_latest_rel="${APHELION_LOG_DIR}/${latest_file}"

  log_info "Running remote ${label} on ${APHELION_HOST} (log: ${APHELION_REMOTE_DIR}/${APHELION_LOG_DIR}/${hist_file}, latest: ${remote_latest_rel})"

  run_ssh "set -o pipefail
cd ${q_remote}
mkdir -p ${q_logdir}
bash -lc $(sh_quote "$full_cmd") 2>&1 | tee ${q_logdir}/${q_hist}
ln -sf ${q_hist} ${q_logdir}/${q_latest}
old_logs=\$(ls -1t ${q_logdir}/${q_prefix}*.log 2>/dev/null | grep -vE \"(^|/)${latest_file}\$\" | tail -n +21 || true)
if [ -n \"\$old_logs\" ]; then
  printf '%s\n' \"\$old_logs\" | while IFS= read -r old_f; do rm -f -- \"\$old_f\"; done
fi" || rc=$?

  log_info "Remote ${label} finished with exit code ${rc} (log: ${APHELION_REMOTE_DIR}/${remote_latest_rel})"
  return "$rc"
}

cmd_build() {
  local do_sync="true"
  local use_tar="false"
  local cli_type=""
  local cli_dir=""
  local log_name=""
  local targets=()
  local extra_args=()

  while [ $# -gt 0 ]; do
    case "$1" in
      -H|--host)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_HOST="$2"
        shift 2
        continue
        ;;
      --host=*)
        CLI_HOST="${1#*=}"
        shift
        continue
        ;;
      -p|--profile)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_PROFILE="$2"
        shift 2
        continue
        ;;
      --profile=*)
        CLI_PROFILE="${1#*=}"
        shift
        continue
        ;;
      -c|--config)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_CONFIG="$2"
        shift 2
        continue
        ;;
      --config=*)
        CLI_CONFIG="${1#*=}"
        shift
        continue
        ;;
      --no-sync)
        do_sync="false"
        ;;
      --sync)
        do_sync="true"
        ;;
      --tar)
        use_tar="true"
        ;;
      --debug)
        cli_type="Debug"
        ;;
      --release)
        cli_type="Release"
        ;;
      --build-dir)
        [ $# -ge 2 ] || die "Missing value for $1"
        cli_dir="$2"
        shift 2
        continue
        ;;
      --build-dir=*)
        cli_dir="${1#*=}"
        shift
        continue
        ;;
      --target)
        [ $# -ge 2 ] || die "Missing value for $1"
        targets+=("$2")
        shift 2
        continue
        ;;
      --target=*)
        targets+=("${1#*=}")
        shift
        continue
        ;;
      --log-name|--log)
        [ $# -ge 2 ] || die "Missing value for $1"
        log_name="$2"
        shift 2
        continue
        ;;
      --log-name=*|--log=*)
        log_name="${1#*=}"
        shift
        continue
        ;;
      --exclude)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_EXCLUDES+=("$2")
        shift 2
        continue
        ;;
      --exclude=*)
        CLI_EXCLUDES+=("${1#*=}")
        shift
        continue
        ;;
      --help|-h)
        usage
        return 0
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

  load_config
  validate_remote_config
  resolve_build_cmd "$cli_type" "$cli_dir" ${targets[@]+"${targets[@]}"}

  if [ "$do_sync" = "true" ]; then
    run_push "false" "$APHELION_RSYNC_DELETE" "$use_tar"
  fi

  local host_tag dir_tag scope_tag
  host_tag="$(sanitize_tag "$APHELION_HOST")"
  dir_tag="$(sanitize_tag "$RESOLVED_BUILD_DIR")"
  scope_tag="${host_tag}-${dir_tag}"

  run_remote_logged "build" "$log_name" "$scope_tag" "$RESOLVED_BUILD_CMD" ${extra_args[@]+"${extra_args[@]}"}
}

cmd_test() {
  local do_sync="false"
  local use_tar="false"
  local cli_type=""
  local cli_dir=""
  local log_name=""
  local extra_args=()

  while [ $# -gt 0 ]; do
    case "$1" in
      -H|--host)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_HOST="$2"
        shift 2
        continue
        ;;
      --host=*)
        CLI_HOST="${1#*=}"
        shift
        continue
        ;;
      -p|--profile)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_PROFILE="$2"
        shift 2
        continue
        ;;
      --profile=*)
        CLI_PROFILE="${1#*=}"
        shift
        continue
        ;;
      -c|--config)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_CONFIG="$2"
        shift 2
        continue
        ;;
      --config=*)
        CLI_CONFIG="${1#*=}"
        shift
        continue
        ;;
      --sync)
        do_sync="true"
        ;;
      --no-sync)
        do_sync="false"
        ;;
      --tar)
        use_tar="true"
        ;;
      --debug)
        cli_type="Debug"
        ;;
      --release)
        cli_type="Release"
        ;;
      --build-dir)
        [ $# -ge 2 ] || die "Missing value for $1"
        cli_dir="$2"
        shift 2
        continue
        ;;
      --build-dir=*)
        cli_dir="${1#*=}"
        shift
        continue
        ;;
      --log-name|--log)
        [ $# -ge 2 ] || die "Missing value for $1"
        log_name="$2"
        shift 2
        continue
        ;;
      --log-name=*|--log=*)
        log_name="${1#*=}"
        shift
        continue
        ;;
      --exclude)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_EXCLUDES+=("$2")
        shift 2
        continue
        ;;
      --exclude=*)
        CLI_EXCLUDES+=("${1#*=}")
        shift
        continue
        ;;
      --help|-h)
        usage
        return 0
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

  load_config
  validate_remote_config
  resolve_test_cmd "$cli_type" "$cli_dir"

  if [ "$do_sync" = "true" ]; then
    run_push "false" "$APHELION_RSYNC_DELETE" "$use_tar"
  fi

  local host_tag dir_tag scope_tag
  host_tag="$(sanitize_tag "$APHELION_HOST")"
  dir_tag="$(sanitize_tag "$RESOLVED_TEST_DIR")"
  scope_tag="${host_tag}-${dir_tag}"

  run_remote_logged "test" "$log_name" "$scope_tag" "$RESOLVED_TEST_CMD" ${extra_args[@]+"${extra_args[@]}"}
}

cmd_exec() {
  local do_sync="false"
  local use_tar="false"
  local use_tty="false"
  local log_name=""
  local cmd_parts=()

  while [ $# -gt 0 ]; do
    case "$1" in
      -H|--host)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_HOST="$2"
        shift 2
        continue
        ;;
      --host=*)
        CLI_HOST="${1#*=}"
        shift
        continue
        ;;
      -p|--profile)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_PROFILE="$2"
        shift 2
        continue
        ;;
      --profile=*)
        CLI_PROFILE="${1#*=}"
        shift
        continue
        ;;
      -c|--config)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_CONFIG="$2"
        shift 2
        continue
        ;;
      --config=*)
        CLI_CONFIG="${1#*=}"
        shift
        continue
        ;;
      --sync)
        do_sync="true"
        ;;
      --tar)
        use_tar="true"
        ;;
      -t|--tty)
        use_tty="true"
        ;;
      --log|--log-name)
        [ $# -ge 2 ] || die "Missing value for $1"
        log_name="$2"
        shift 2
        continue
        ;;
      --log=*|--log-name=*)
        log_name="${1#*=}"
        shift
        continue
        ;;
      --exclude)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_EXCLUDES+=("$2")
        shift 2
        continue
        ;;
      --exclude=*)
        CLI_EXCLUDES+=("${1#*=}")
        shift
        continue
        ;;
      --help|-h)
        usage
        return 0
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
    die "Usage: $SCRIPT_NAME exec [--sync] [-t|--tty] [--log <name>] -- <command...>"
  fi

  if [ "$use_tty" = "true" ] && [ -n "$log_name" ]; then
    die "Cannot combine --tty with --log."
  fi

  load_config
  validate_remote_config

  if [ "$do_sync" = "true" ]; then
    run_push "false" "$APHELION_RSYNC_DELETE" "$use_tar"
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

  local q_remote rc=0
  q_remote="$(quote_remote_path "$APHELION_REMOTE_DIR")"
  if [ -n "$log_name" ]; then
    run_remote_logged "exec" "$log_name" "" "$joined" || rc=$?
  elif [ "$use_tty" = "true" ]; then
    run_ssh_tty "cd ${q_remote} && ${joined}" || rc=$?
  else
    run_ssh "cd ${q_remote} && ${joined}" || rc=$?
  fi
  if [ "$rc" -ne 0 ] && [ "$use_tty" = "false" ]; then
    for part in "${cmd_parts[@]}"; do
      if [ "$part" = "sudo" ]; then
        printf 'SUDO_HINT: BatchMode=yes disables password prompts; rerun with '\''exec --tty -- sudo ...'\'' interactively or configure NOPASSWD via '\''sudo visudo -f /etc/sudoers.d/<user>'\'' (chmod 0440, no '\''.'\'' or '\''~'\'' in filename).\n' >&2
        break
      fi
    done
  fi
  return "$rc"
}

cmd_bg_start() {
  local name=""
  local do_sync="false"
  local use_tar="false"
  local cmd_parts=()

  while [ $# -gt 0 ]; do
    case "$1" in
      -H|--host)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_HOST="$2"
        shift 2
        continue
        ;;
      --host=*)
        CLI_HOST="${1#*=}"
        shift
        continue
        ;;
      -p|--profile)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_PROFILE="$2"
        shift 2
        continue
        ;;
      --profile=*)
        CLI_PROFILE="${1#*=}"
        shift
        continue
        ;;
      -c|--config)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_CONFIG="$2"
        shift 2
        continue
        ;;
      --config=*)
        CLI_CONFIG="${1#*=}"
        shift
        continue
        ;;
      --name)
        [ $# -ge 2 ] || die "Missing value for $1"
        name="$2"
        shift 2
        continue
        ;;
      --name=*)
        name="${1#*=}"
        shift
        continue
        ;;
      --sync)
        do_sync="true"
        ;;
      --tar)
        use_tar="true"
        ;;
      --exclude)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_EXCLUDES+=("$2")
        shift 2
        continue
        ;;
      --exclude=*)
        CLI_EXCLUDES+=("${1#*=}")
        shift
        continue
        ;;
      --help|-h)
        usage
        return 0
        ;;
      --)
        shift
        while [ $# -gt 0 ]; do
          cmd_parts+=("$1")
          shift
        done
        break
        ;;
      -*)
        die "Unknown bg start option: $1"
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
    die "Usage: $SCRIPT_NAME bg start [--name <name>] [--sync] -- <command...>"
  fi

  if [ -z "$name" ]; then
    name="$(sanitize_tag "$(basename "${cmd_parts[0]}")")"
    [ -n "$name" ] || name="job"
  else
    validate_identifier "$name" "background job name"
  fi

  load_config
  validate_remote_config

  if [ "$do_sync" = "true" ]; then
    run_push "false" "$APHELION_RSYNC_DELETE" "$use_tar"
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

  local q_remote q_logdir q_pid q_log q_name q_cmd
  q_remote="$(quote_remote_path "$APHELION_REMOTE_DIR")"
  q_logdir="$(sh_quote "$APHELION_LOG_DIR")"
  q_pid="$(sh_quote "bg-${name}.pid")"
  q_log="$(sh_quote "bg-${name}.log")"
  q_name="$(sh_quote "$name")"
  q_cmd="$(sh_quote "$joined")"

  log_info "Starting remote background job '${name}' on ${APHELION_HOST} (log: ${APHELION_REMOTE_DIR}/${APHELION_LOG_DIR}/bg-${name}.log)"
  run_ssh "set -e
cd ${q_remote}
mkdir -p ${q_logdir}
pid_path=${q_logdir}/${q_pid}
log_path=${q_logdir}/${q_log}
if [ -f \"\$pid_path\" ]; then
  old_pid=\$(cat \"\$pid_path\" 2>/dev/null || true)
  case \"\$old_pid\" in
    *[!0-9]*|\"\") ;;
    *)
      if kill -0 \"\$old_pid\" 2>/dev/null; then
        printf 'ERROR: Background job %s is already running (pid=%s)\n' ${q_name} \"\$old_pid\" >&2
        exit 1
      fi
      ;;
  esac
  rm -f \"\$pid_path\"
fi
if command -v setsid >/dev/null 2>&1; then
  setsid bash -lc ${q_cmd} </dev/null >\"\$log_path\" 2>&1 &
else
  nohup bash -lc ${q_cmd} </dev/null >\"\$log_path\" 2>&1 &
fi
pid=\$!
printf '%s\n' \"\$pid\" > \"\$pid_path\"
sleep 0.2 2>/dev/null || sleep 1
if kill -0 \"\$pid\" 2>/dev/null; then
  printf 'BG_STARTED name=%s pid=%s log=%s\n' ${q_name} \"\$pid\" \"\$log_path\"
else
  printf 'ERROR: Background job %s exited immediately (pid=%s). Log tail:\n' ${q_name} \"\$pid\" >&2
  tail -n 30 \"\$log_path\" >&2 || true
  rm -f \"\$pid_path\"
  exit 1
fi"
}

cmd_bg_status() {
  local name=""

  while [ $# -gt 0 ]; do
    case "$1" in
      -H|--host)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_HOST="$2"
        shift 2
        continue
        ;;
      --host=*)
        CLI_HOST="${1#*=}"
        shift
        continue
        ;;
      -p|--profile)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_PROFILE="$2"
        shift 2
        continue
        ;;
      --profile=*)
        CLI_PROFILE="${1#*=}"
        shift
        continue
        ;;
      -c|--config)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_CONFIG="$2"
        shift 2
        continue
        ;;
      --config=*)
        CLI_CONFIG="${1#*=}"
        shift
        continue
        ;;
      --help|-h)
        usage
        return 0
        ;;
      -*)
        die "Unknown bg status option: $1"
        ;;
      *)
        [ -z "$name" ] || die "Unexpected extra argument to bg status: $1"
        name="$1"
        ;;
    esac
    shift
  done

  if [ -n "$name" ]; then
    validate_identifier "$name" "background job name"
  fi

  load_config
  validate_remote_config

  local q_remote q_logdir
  q_remote="$(quote_remote_path "$APHELION_REMOTE_DIR")"
  q_logdir="$(sh_quote "$APHELION_LOG_DIR")"

  if [ -n "$name" ]; then
    local q_pid q_name q_log
    q_pid="$(sh_quote "bg-${name}.pid")"
    q_log="$(sh_quote "bg-${name}.log")"
    q_name="$(sh_quote "$name")"
    run_ssh "cd ${q_remote} 2>/dev/null || exit 0
pid_path=${q_logdir}/${q_pid}
if [ ! -f \"\$pid_path\" ]; then
  printf 'BG_STATUS name=%s state=STOPPED\n' ${q_name}
  exit 0
fi
pid=\$(cat \"\$pid_path\" 2>/dev/null || true)
if [ -n \"\$pid\" ] && kill -0 \"\$pid\" 2>/dev/null; then
  printf 'BG_STATUS name=%s state=RUNNING pid=%s log=%s/%s\n' ${q_name} \"\$pid\" ${q_logdir} ${q_log}
else
  printf 'BG_STATUS name=%s state=EXITED pid=%s log=%s/%s\n' ${q_name} \"\${pid:-?}\" ${q_logdir} ${q_log}
fi"
  else
    run_ssh "cd ${q_remote} 2>/dev/null || { printf 'No background jobs (remote dir missing)\n'; exit 0; }
found=0
for pf in ${q_logdir}/bg-*.pid; do
  [ -f \"\$pf\" ] || continue
  found=1
  bname=\$(basename \"\$pf\" .pid)
  jname=\${bname#bg-}
  pid=\$(cat \"\$pf\" 2>/dev/null || true)
  if [ -n \"\$pid\" ] && kill -0 \"\$pid\" 2>/dev/null; then
    printf 'BG_STATUS name=%s state=RUNNING pid=%s log=%s/bg-%s.log\n' \"\$jname\" \"\$pid\" ${q_logdir} \"\$jname\"
  else
    printf 'BG_STATUS name=%s state=EXITED pid=%s log=%s/bg-%s.log\n' \"\$jname\" \"\${pid:-?}\" ${q_logdir} \"\$jname\"
  fi
done
if [ \"\$found\" -eq 0 ]; then
  printf 'No background jobs found.\n'
fi"
  fi
}

cmd_bg_logs() {
  local name=""
  local lines="100"
  local pos_args=()

  while [ $# -gt 0 ]; do
    case "$1" in
      -H|--host)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_HOST="$2"
        shift 2
        continue
        ;;
      --host=*)
        CLI_HOST="${1#*=}"
        shift
        continue
        ;;
      -p|--profile)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_PROFILE="$2"
        shift 2
        continue
        ;;
      --profile=*)
        CLI_PROFILE="${1#*=}"
        shift
        continue
        ;;
      -c|--config)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_CONFIG="$2"
        shift 2
        continue
        ;;
      --config=*)
        CLI_CONFIG="${1#*=}"
        shift
        continue
        ;;
      --help|-h)
        usage
        return 0
        ;;
      -*)
        die "Unknown bg logs option: $1"
        ;;
      *)
        pos_args+=("$1")
        ;;
    esac
    shift
  done

  if [ ${#pos_args[@]} -eq 1 ]; then
    case "${pos_args[0]}" in
      *[!0-9]*) name="${pos_args[0]}" ;;
      *)        lines="${pos_args[0]}" ;;
    esac
  elif [ ${#pos_args[@]} -eq 2 ]; then
    name="${pos_args[0]}"
    lines="${pos_args[1]}"
  elif [ ${#pos_args[@]} -gt 2 ]; then
    die "Usage: $SCRIPT_NAME bg logs [name] [lines]"
  fi

  case "$lines" in
    *[!0-9]*|"")
      die "Line count must be a positive integer (got '$lines')."
      ;;
  esac

  if [ -n "$name" ]; then
    validate_identifier "$name" "background job name"
  fi

  load_config
  validate_remote_config

  local q_remote q_logdir
  q_remote="$(quote_remote_path "$APHELION_REMOTE_DIR")"
  q_logdir="$(sh_quote "$APHELION_LOG_DIR")"

  if [ -n "$name" ]; then
    local q_log
    q_log="$(sh_quote "bg-${name}.log")"
    log_info "Tailing last ${lines} lines of ${APHELION_REMOTE_DIR}/${APHELION_LOG_DIR}/bg-${name}.log"
    run_ssh "if [ -f ${q_remote}/${q_logdir}/${q_log} ]; then
  tail -n ${lines} ${q_remote}/${q_logdir}/${q_log}
else
  printf 'Log file not found: %s/%s/%s\n' ${q_remote} ${q_logdir} ${q_log} >&2
  exit 1
fi"
  else
    run_ssh "cd ${q_remote}
count=0
target=''
for lf in ${q_logdir}/bg-*.log; do
  [ -f \"\$lf\" ] || continue
  count=\$((count + 1))
  target=\"\$lf\"
done
if [ \"\$count\" -eq 0 ]; then
  printf 'No background job logs found.\n' >&2
  exit 1
elif [ \"\$count\" -gt 1 ]; then
  printf 'Multiple background job logs exist; specify a job name:\n' >&2
  ls -1 ${q_logdir}/bg-*.log >&2
  exit 1
fi
tail -n ${lines} \"\$target\""
  fi
}

cmd_bg_stop() {
  local name=""
  local stop_all="false"
  local force="false"

  while [ $# -gt 0 ]; do
    case "$1" in
      -H|--host)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_HOST="$2"
        shift 2
        continue
        ;;
      --host=*)
        CLI_HOST="${1#*=}"
        shift
        continue
        ;;
      -p|--profile)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_PROFILE="$2"
        shift 2
        continue
        ;;
      --profile=*)
        CLI_PROFILE="${1#*=}"
        shift
        continue
        ;;
      -c|--config)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_CONFIG="$2"
        shift 2
        continue
        ;;
      --config=*)
        CLI_CONFIG="${1#*=}"
        shift
        continue
        ;;
      --all)
        stop_all="true"
        ;;
      --force|-9)
        force="true"
        ;;
      --help|-h)
        usage
        return 0
        ;;
      -*)
        die "Unknown bg stop option: $1"
        ;;
      *)
        [ -z "$name" ] || die "Unexpected extra argument to bg stop: $1"
        name="$1"
        ;;
    esac
    shift
  done

  if [ -n "$name" ]; then
    validate_identifier "$name" "background job name"
  fi

  load_config
  validate_remote_config

  local q_remote q_logdir q_name q_pid q_all q_force
  q_remote="$(quote_remote_path "$APHELION_REMOTE_DIR")"
  q_logdir="$(sh_quote "$APHELION_LOG_DIR")"
  q_name="$(sh_quote "$name")"
  q_pid="$(sh_quote "bg-${name}.pid")"
  q_all="$(sh_quote "$stop_all")"
  q_force="$(sh_quote "$force")"

  run_ssh "cd ${q_remote} 2>/dev/null || { printf 'Remote dir missing.\n'; exit 0; }
stop_one() {
  pf=\"\$1\"
  bname=\$(basename \"\$pf\" .pid)
  jname=\${bname#bg-}
  pid=\$(cat \"\$pf\" 2>/dev/null || true)
  if [ -z \"\$pid\" ] || ! kill -0 \"\$pid\" 2>/dev/null; then
    rm -f \"\$pf\"
    printf 'BG_STOPPED name=%s state=already_stopped\n' \"\$jname\"
    return 0
  fi
  kill -TERM -- \"-\${pid}\" 2>/dev/null || kill -TERM \"\${pid}\" 2>/dev/null || true
  i=0
  while [ \"\$i\" -lt 15 ] && kill -0 \"\$pid\" 2>/dev/null; do
    sleep 0.2 2>/dev/null || sleep 1
    i=\$((i + 1))
  done
  if kill -0 \"\$pid\" 2>/dev/null; then
    if [ ${q_force} = 'true' ]; then
      kill -KILL -- \"-\${pid}\" 2>/dev/null || kill -KILL \"\${pid}\" 2>/dev/null || true
      sleep 0.2 2>/dev/null || sleep 1
    fi
  fi
  if kill -0 \"\$pid\" 2>/dev/null; then
    printf 'ERROR: Background job %s (pid=%s) still running; retry with --force\n' \"\$jname\" \"\$pid\" >&2
    return 1
  fi
  rm -f \"\$pf\"
  printf 'BG_STOPPED name=%s pid=%s\n' \"\$jname\" \"\$pid\"
}

if [ ${q_all} = 'true' ]; then
  found=0
  for pf in ${q_logdir}/bg-*.pid; do
    [ -f \"\$pf\" ] || continue
    found=1
    stop_one \"\$pf\"
  done
  [ \"\$found\" -eq 1 ] || printf 'No background jobs to stop.\n'
elif [ -n ${q_name} ]; then
  pf=${q_logdir}/${q_pid}
  if [ ! -f \"\$pf\" ]; then
    printf 'BG_STOPPED name=%s state=not_found\n' ${q_name}
    exit 0
  fi
  stop_one \"\$pf\"
else
  count=0
  target=''
  for pf in ${q_logdir}/bg-*.pid; do
    [ -f \"\$pf\" ] || continue
    count=\$((count + 1))
    target=\"\$pf\"
  done
  if [ \"\$count\" -eq 0 ]; then
    printf 'No background jobs to stop.\n'
  elif [ \"\$count\" -eq 1 ]; then
    stop_one \"\$target\"
  else
    printf 'ERROR: Multiple background jobs exist; specify a name or pass --all.\n' >&2
    exit 1
  fi
fi"
}

cmd_bg() {
  if [ $# -eq 0 ]; then
    die "Usage: $SCRIPT_NAME bg <start|status|logs|stop> [options]"
  fi

  local action="$1"
  shift

  case "$action" in
    start)        cmd_bg_start "$@" ;;
    status)       cmd_bg_status "$@" ;;
    logs)         cmd_bg_logs "$@" ;;
    stop)         cmd_bg_stop "$@" ;;
    help|--help|-h) usage ;;
    *)            die "Unknown bg action '$action'. Expected: start, status, logs, stop." ;;
  esac
}

cmd_logs() {
  local list_only="false"
  local pos_args=()

  while [ $# -gt 0 ]; do
    case "$1" in
      -H|--host)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_HOST="$2"
        shift 2
        continue
        ;;
      --host=*)
        CLI_HOST="${1#*=}"
        shift
        continue
        ;;
      -p|--profile)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_PROFILE="$2"
        shift 2
        continue
        ;;
      --profile=*)
        CLI_PROFILE="${1#*=}"
        shift
        continue
        ;;
      -c|--config)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_CONFIG="$2"
        shift 2
        continue
        ;;
      --config=*)
        CLI_CONFIG="${1#*=}"
        shift
        continue
        ;;
      --list|-l)
        list_only="true"
        ;;
      --help|-h)
        usage
        return 0
        ;;
      -*)
        die "Unknown logs option: $1"
        ;;
      *)
        pos_args+=("$1")
        ;;
    esac
    shift
  done

  load_config
  validate_remote_config

  local q_remote q_logdir
  q_remote="$(quote_remote_path "$APHELION_REMOTE_DIR")"
  q_logdir="$(sh_quote "$APHELION_LOG_DIR")"

  local target="build"
  local lines="100"
  if [ ${#pos_args[@]} -ge 1 ]; then
    target="${pos_args[0]}"
  fi
  if [ ${#pos_args[@]} -ge 2 ]; then
    lines="${pos_args[1]}"
  fi
  if [ ${#pos_args[@]} -gt 2 ]; then
    die "Usage: $SCRIPT_NAME logs [build|test|list|name] [lines]"
  fi

  if [ "$list_only" = "true" ] || [ "$target" = "list" ]; then
    log_info "Listing remote logs in ${APHELION_REMOTE_DIR}/${APHELION_LOG_DIR}"
    run_ssh "if [ -d ${q_remote}/${q_logdir} ]; then
  ls -lt ${q_remote}/${q_logdir}
else
  printf 'No remote log directory yet (%s/%s)\n' ${q_remote} ${q_logdir}
fi"
    return 0
  fi

  case "$lines" in
    *[!0-9]*|"")
      die "Line count must be a positive integer (got '$lines')."
      ;;
  esac

  local log_name alt_name=""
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
    *.log)
      log_name="$target"
      ;;
    *)
      log_name="$target"
      alt_name="${target}.log"
      ;;
  esac

  local q_file q_alt
  q_file="$(sh_quote "$log_name")"
  q_alt="$(sh_quote "$alt_name")"

  log_info "Tailing last ${lines} lines of ${APHELION_REMOTE_DIR}/${APHELION_LOG_DIR}/${log_name}"
  run_ssh "if [ -f ${q_remote}/${q_logdir}/${q_file} ]; then
  tail -n ${lines} ${q_remote}/${q_logdir}/${q_file}
elif [ -n ${q_alt} ] && [ -f ${q_remote}/${q_logdir}/${q_alt} ]; then
  tail -n ${lines} ${q_remote}/${q_logdir}/${q_alt}
else
  printf 'Log file not found: %s/%s/%s\n' ${q_remote} ${q_logdir} ${q_file} >&2
  exit 1
fi"
}

main() {
  while [ $# -gt 0 ]; do
    case "$1" in
      -H|--host)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_HOST="$2"
        shift 2
        continue
        ;;
      --host=*)
        CLI_HOST="${1#*=}"
        shift
        continue
        ;;
      -p|--profile)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_PROFILE="$2"
        shift 2
        continue
        ;;
      --profile=*)
        CLI_PROFILE="${1#*=}"
        shift
        continue
        ;;
      -c|--config)
        [ $# -ge 2 ] || die "Missing value for $1"
        CLI_CONFIG="$2"
        shift 2
        continue
        ;;
      --config=*)
        CLI_CONFIG="${1#*=}"
        shift
        continue
        ;;
      help|--help|-h)
        usage
        exit 0
        ;;
      -*)
        die "Unknown global option: $1. Run '$SCRIPT_NAME --help' for usage."
        ;;
      *)
        break
        ;;
    esac
  done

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
    bg)             cmd_bg "$@" ;;
    logs)           cmd_logs "$@" ;;
    help|--help|-h) usage ;;
    *)
      die "Unknown command '$subcmd'. Run '$SCRIPT_NAME --help' for usage."
      ;;
  esac
}

main "$@"
