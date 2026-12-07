#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APHELION_BIN="${REPO_ROOT}/skills/aphelion/scripts/aphelion.sh"

FAIL_COUNT=0
fail() {
  printf 'LINT FAIL: %s\n' "$*" >&2
  FAIL_COUNT=$((FAIL_COUNT + 1))
}

# 1. Bash 3.2 syntax check on all shell scripts and bin/aphelion
while IFS= read -r -d '' f; do
  if ! /bin/bash -n "$f"; then
    fail "bash -n syntax error in $f"
  fi
done < <(find "$REPO_ROOT" -not -path '*/.git/*' -type f -name '*.sh' -print0)

if [ ! -L "${REPO_ROOT}/bin/aphelion" ] || [ ! -x "${REPO_ROOT}/bin/aphelion" ]; then
  fail "bin/aphelion must be an executable symlink"
elif ! /bin/bash -n "${REPO_ROOT}/bin/aphelion"; then
  fail "bash -n syntax error in bin/aphelion"
fi

# 2. Optional shellcheck
if command -v shellcheck >/dev/null 2>&1; then
  while IFS= read -r -d '' f; do
    if ! shellcheck -s bash "$f"; then
      fail "shellcheck failed on $f"
    fi
  done < <(find "$REPO_ROOT" -not -path '*/.git/*' -type f -name '*.sh' -print0)
fi

# 3. Bash 3.2 portability, plugin.json schema, CLI/config parity, secret/auth anti-patterns, and relative MD links
python3 - "$REPO_ROOT" "$APHELION_BIN" <<'PY' || FAIL_COUNT=$((FAIL_COUNT + 1))
import json
import os
import re
import subprocess
import sys

repo_root, aphelion_bin = sys.argv[1], sys.argv[2]
errors = []

# 3a. Ban Bash 4+ constructs in .sh files
bash4_patterns = [
    (re.compile(r'\b(?:declare|local)\s+-[A-Za-z]*A'), 'Bash 4+ associative array (declare/local -A)'),
    (re.compile(r'\b(?:readarray|mapfile)\b'), 'Bash 4+ readarray/mapfile'),
    (re.compile(r'\$\{[A-Za-z_][A-Za-z0-9_]*,,'), 'Bash 4+ lowercase expansion ${var,,}'),
    (re.compile(r'\$\{[A-Za-z_][A-Za-z0-9_]*\^\^'), 'Bash 4+ uppercase expansion ${var^^}'),
    (re.compile(r'(?<!\|)\|\&(?!\&)'), 'Bash 4+ |& redirect'),
    (re.compile(r'\&>>'), 'Bash 4+ &>> redirect'),
]
for root, dirs, files in os.walk(repo_root):
    dirs[:] = [d for d in dirs if d != '.git']
    for fn in files:
        if not fn.endswith('.sh'):
            continue
        p = os.path.join(root, fn)
        if os.path.relpath(p, repo_root) == 'tests/lint_repo.sh':
            continue
        with open(p, 'r', encoding='utf-8') as f:
            for idx, line in enumerate(f, 1):
                if line.lstrip().startswith('#'):
                    continue
                for pat, msg in bash4_patterns:
                    if pat.search(line):
                        errors.append(f'{os.path.relpath(p, repo_root)}:{idx}: {msg}')

# 3b. plugin.json schema
plugin_path = os.path.join(repo_root, 'plugin.json')
try:
    with open(plugin_path, 'r', encoding='utf-8') as f:
        pdata = json.load(f)
    for k in ('name', 'version', 'description'):
        if not isinstance(pdata.get(k), str) or not pdata[k].strip():
            errors.append(f'plugin.json missing non-empty string key: {k}')
except Exception as e:
    errors.append(f'plugin.json invalid JSON: {e}')

# 3c. CLI subcommand parity between main() and usage()
with open(aphelion_bin, 'r', encoding='utf-8') as f:
    sh_src = f.read()

usage_m = re.search(r'usage\(\)\s*\{\s*cat <<EOF(.*?)^EOF', sh_src, re.S | re.M)
main_m = re.search(r'case "\$subcmd" in(.*?)^\s*esac', sh_src, re.S | re.M)
if not usage_m or not main_m:
    errors.append('Could not locate usage() or main() subcmd case in aphelion.sh')
else:
    usage_txt = usage_m.group(1)
    main_cmds = re.findall(r'^\s*([a-z][a-z0-9_-]*)\)', main_m.group(1), re.M)
    for cmd in main_cmds:
        if cmd == 'help':
            continue
        if not re.search(rf'^\s*{re.escape(cmd)}\b', usage_txt, re.M):
            errors.append(f'Subcommand "{cmd}" in main() is missing from usage()')

# 3d. Config key parity between load_config() and .aphelion.env.example
example_path = os.path.join(repo_root, '.aphelion.env.example')
with open(example_path, 'r', encoding='utf-8') as f:
    ex_keys = set(re.findall(r'^(APHELION_[A-Z0-9_]+)=', f.read(), re.M))
load_m = re.search(r'load_config\(\)\s*\{(.*?)^\}', sh_src, re.S | re.M)
if not load_m:
    errors.append('Could not locate load_config() in aphelion.sh')
else:
    load_keys = set(re.findall(r'^\s*(APHELION_[A-Z0-9_]+)="\$\{', load_m.group(1), re.M))
    missing_in_ex = sorted(load_keys - ex_keys)
    extra_in_ex = sorted(ex_keys - load_keys)
    if missing_in_ex:
        errors.append(f'.aphelion.env.example missing keys from load_config(): {missing_in_ex}')
    if extra_in_ex:
        errors.append(f'.aphelion.env.example has keys not defaulted in load_config(): {extra_in_ex}')

# 3e. Static secret / auth / env-prefix anti-pattern scan on repo files
bad_code_patterns = [
    (re.compile(r'(?<!\*)BatchMode=no(?!\*)'), 'BatchMode=no disables fail-fast SSH'),
    (re.compile(r'(?<!\*)PasswordAuthentication=yes(?!\*)'), 'PasswordAuthentication=yes weakens key-only auth'),
    (re.compile(r'\bsshpass\b'), 'sshpass usage is forbidden'),
    (re.compile(r'BEGIN [A-Z ]*PRIVATE KEY'), 'Private key material detected'),
]
for root, dirs, files in os.walk(repo_root):
    dirs[:] = [d for d in dirs if d != '.git']
    for fn in files:
        p = os.path.join(root, fn)
        rel = os.path.relpath(p, repo_root)
        if rel in ('tests/lint_repo.sh', 'tests/test_aphelion.sh') or fn.endswith('.md'):
            continue
        try:
            with open(p, 'r', encoding='utf-8') as f:
                txt = f.read()
        except UnicodeDecodeError:
            continue
        for pat, msg in bad_code_patterns:
            if pat.search(txt):
                errors.append(f'{rel}: {msg}')
        if fn.endswith('.sh') and re.search(r'APHELION_HOST=\S+\s+(?:\./bin/)?aphelion\b', txt):
            errors.append(f'{rel}: Use -H/-p/-c flags instead of APHELION_HOST=... prefix')

# 3f. Validate relative markdown links in any existing .md files
link_re = re.compile(r'\[[^\]]+\]\((\./[^)#]+)')
for root, dirs, files in os.walk(repo_root):
    dirs[:] = [d for d in dirs if d != '.git']
    for fn in files:
        if not fn.endswith('.md'):
            continue
        p = os.path.join(root, fn)
        with open(p, 'r', encoding='utf-8') as f:
            txt = f.read()
        for m in link_re.finditer(txt):
            target = os.path.normpath(os.path.join(root, m.group(1)))
            if not os.path.exists(target):
                errors.append(f'{os.path.relpath(p, repo_root)}: broken relative link {m.group(1)}')

# 3g. Prevent sh_quote("$APHELION_REMOTE_DIR") regression (must use quote_remote_path to preserve ~/)
if re.search(r'sh_quote\s+"?\$APHELION_REMOTE_DIR"?', sh_src):
    errors.append('aphelion.sh: use quote_remote_path instead of sh_quote for $APHELION_REMOTE_DIR')

# 3h. Enforce SKILL.md entrypoint, frontmatter schema, no reference prose, and per-file byte budgets
skill_path = os.path.join(repo_root, 'skills/aphelion/SKILL.md')
if not os.path.isfile(skill_path):
    errors.append('skills/aphelion/SKILL.md is required for plugin registration')
else:
    with open(skill_path, 'r', encoding='utf-8') as f:
        stxt = f.read()
    fm = re.match(r'^---\n(.*?)\n---\n', stxt, re.S)
    if not fm:
        errors.append('skills/aphelion/SKILL.md missing YAML frontmatter')
    else:
        fm_txt = fm.group(1)
        if not re.search(r'^name:\s*aphelion\s*$', fm_txt, re.M):
            errors.append('skills/aphelion/SKILL.md frontmatter missing name: aphelion')
        if not re.search(r'^description:\s*\S+', fm_txt, re.M):
            errors.append('skills/aphelion/SKILL.md frontmatter missing non-empty description')

host_setup_path = os.path.join(repo_root, 'skills/aphelion/references/host-setup.md')
if not os.path.isfile(host_setup_path):
    errors.append('skills/aphelion/references/host-setup.md is required')

MD_CAPS = {
    'skills/aphelion/SKILL.md': 1350,
    'skills/aphelion/references/host-setup.md': 1024,
    'AGENTS.md': 512,
    'README.md': 2048,
}
for root, dirs, files in os.walk(repo_root):
    dirs[:] = [d for d in dirs if d != '.git']
    for fn in files:
        if not fn.endswith('.md'):
            continue
        p = os.path.join(root, fn)
        rel = os.path.relpath(p, repo_root)
        if rel not in MD_CAPS:
            errors.append(f'{rel}: unexpected markdown file')
        else:
            sz = os.path.getsize(p)
            if sz > MD_CAPS[rel]:
                errors.append(f'{rel}: byte budget exceeded ({sz} > {MD_CAPS[rel]} bytes)')

if errors:
    for e in errors:
        print(f'LINT FAIL: {e}', file=sys.stderr)
    sys.exit(1)
PY

if [ "$FAIL_COUNT" -ne 0 ]; then
  exit 1
fi
printf 'Lint passed.\n'
