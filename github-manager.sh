#!/usr/bin/env bash
set -euo pipefail

SCRIPT_NAME="${0##*/}"
CONFIG_FILE="${GITHUB_REPO_CONFIG:-$HOME/.config/git-repo-manager/github-config.env}"
LEGACY_CONFIG_FILE="$HOME/.config/github-repo-manager/config.env"
ACCOUNT_OPT=""
ACCOUNT_NAME=""
declare -A CFG=()
CFG_SECTIONS=()
ACCOUNT_KEYS=( GITHUB_TOKEN GITHUB_TOKEN_FILE GITHUB_OWNER GITHUB_OWNER_TYPE )
CONFIG_KEYS=( "${ACCOUNT_KEYS[@]}" DEFAULT_VISIBILITY DEFAULT_BRANCH ACTIVE_ACCOUNT )
DEFAULT_BRANCH_FALLBACK="main"
ASSUME_YES=0
ASKPASS_FILE=""
TMP_PATHS=()

cleanup() {
  if [[ -n "${ASKPASS_FILE}" && -f "${ASKPASS_FILE}" ]]; then
    rm -f "${ASKPASS_FILE}"
  fi
  if [[ ${#TMP_PATHS[@]} -gt 0 ]]; then
    rm -rf "${TMP_PATHS[@]}"
  fi
}
trap cleanup EXIT

err() {
  printf '%s\n' "$*" >&2
}

die() {
  err "$*"
  exit 1
}

# Print the command about to run, shell-quoted, to stderr so piped output
# stays clean. Git calls that authenticate show the askpass helper too.
show_cmd() {
  local line="" arg

  if [[ "$1" == "git" && -n "${ASKPASS_FILE}" ]]; then
    line=" GIT_ASKPASS=<token-helper>"
  fi
  for arg in "$@"; do
    if [[ "$arg" =~ ^[A-Za-z0-9_./:=@%+,-]+$ ]]; then
      line+=" $arg"
    else
      line+=" '${arg//\'/\'\\\'\'}'"
    fi
  done
  printf '$%s\n' "$line" >&2
}

run() {
  show_cmd "$@"
  "$@"
}

usage() {
  cat <<USAGE
GitHub repo manager

Config:
  init-config [path]      Write a config template and exit.
  Config file defaults to ~/.config/git-repo-manager/github-config.env
  (override with GITHUB_REPO_CONFIG=/path/to/file)

Accounts (all kept in the config file: the top is the account "default",
each further account is a [name] section):
  accounts                List accounts; * marks the one in use.
  account-add <name> <owner> [--org] [--token-file <path>]
                          Add an account. Without --token-file the token is
                          read from stdin (hidden prompt on a terminal).
  account-use <name>      Make <name> the active account (ACTIVE_ACCOUNT line).
  account-remove <name> [--yes]
                          Delete an account's section.
  whoami                  Show the selected account and the token's GitHub login.
  -a, --account <name>    Use <name> for this one command (any position).
  Selection order: --account, then GITHUB_ACCOUNT, then ACTIVE_ACCOUNT, then default.

Commands:
  list                    List repos for the configured owner.
  create <dir> [repo] [visibility]
                          Create a repo and point a local folder at it.
  push <dir> [repo] [branch] [visibility]
                          Ensure repo exists, point the local folder at it, and push.
  publish-copy <dir> [repo] [--dry-run] [--force]
                          Push a cleaned copy of a folder's history to the
                          selected account (own author, files left out, text
                          replaced), by the rules in copies/<owner>/<repo>.conf
                          beside the config file. The folder is not changed.
  rename <dir> <new-repo>  Rename the GitHub repo and sync local origin.
  sync-name <dir>         Rename the GitHub repo to match the local folder name.
  private <repo>           Set an existing repository to private.
  public <repo>            Set an existing repository to public.
  verify <repo>            Show repository name, visibility, and URL.
  delete <repo> [--yes]    Delete a GitHub repo.

Local git:
  clone <repo|owner/repo|url> [dir] [branch]
                          Clone a repo (token is used for private GitHub HTTPS repos).
  pull <dir> [branch] [--rebase]
                          Pull from origin (fast-forward only unless --rebase).
  fetch <dir>             Fetch origin, prune deleted branches, and fetch tags.
  status <dir>            Show branch, ahead/behind, and working tree changes.

Browse (a git work tree path reads local refs, anything else queries GitHub):
  branches <dir|repo>     List branches (current/default marked with *).
  tags <dir|repo>         List tags, newest first.
  log <dir|repo> [count] [branch]
                          Show recent commits (default 20).
  releases <repo>         List GitHub releases.

  <repo> is a name under GITHUB_OWNER or an explicit owner/repo.

Examples:
  ${SCRIPT_NAME} init-config
  ${SCRIPT_NAME} account-add work my-company --org --token-file ~/work_token.txt
  ${SCRIPT_NAME} account-add side my-other-user < ~/side_token.txt
  ${SCRIPT_NAME} account-use work
  ${SCRIPT_NAME} --account side list
  ${SCRIPT_NAME} list
  ${SCRIPT_NAME} create /home/user/github/myapp myapp private
  ${SCRIPT_NAME} push /home/user/github/myapp
  ${SCRIPT_NAME} rename /home/user/github/myapp myapp-new
  ${SCRIPT_NAME} sync-name /home/user/github/myapp
  ${SCRIPT_NAME} private myapp
  ${SCRIPT_NAME} public myapp
  ${SCRIPT_NAME} verify myapp
  ${SCRIPT_NAME} delete myapp --yes
  ${SCRIPT_NAME} clone myapp /home/user/github/myapp
  ${SCRIPT_NAME} clone torvalds/linux
  ${SCRIPT_NAME} pull /home/user/github/myapp
  ${SCRIPT_NAME} branches /home/user/github/myapp
  ${SCRIPT_NAME} tags octocat/Hello-World
  ${SCRIPT_NAME} log myapp 10 main
USAGE
}

write_config_template() {
  local path="${1:-$CONFIG_FILE}"
  mkdir -p "$(dirname "$path")"
  cat >"$path" <<'CFG'
# GitHub repo manager config
# Fill these values in before using the script. The file is read as
# KEY="value" lines, not run as shell code; $HOME and a leading ~ expand.

# Personal access token with repo permissions.
GITHUB_TOKEN=""

# Optional token file. Used when GITHUB_TOKEN is empty.
# GITHUB_TOKEN_FILE="/home/user/Downloads/codex/github_token.txt"

# GitHub account or organization name.
GITHUB_OWNER="nano-rex"

# user = /user/repos API, org = /orgs/<org>/repos API.
GITHUB_OWNER_TYPE="user"

# Default visibility for new repositories.
DEFAULT_VISIBILITY="public"

# Default branch name used when initializing a local git repo.
DEFAULT_BRANCH="main"

# Account used when no --account or GITHUB_ACCOUNT is given
# (set by 'account-use'; empty = the settings above, "default").
# ACTIVE_ACCOUNT="work"

# More accounts: one [name] section each, below everything else. A section
# needs its own token and owner; DEFAULT_VISIBILITY and DEFAULT_BRANCH carry
# over from the top unless the section sets them.
#
# [work]
# GITHUB_TOKEN_FILE="$HOME/work_token.txt"
# GITHUB_OWNER="my-company"
# GITHUB_OWNER_TYPE="org"
# DEFAULT_VISIBILITY="private"
CFG
  chmod 600 "$path" 2>/dev/null || true
  printf 'Wrote config template to %s\n' "$path"
}

# Fall back to the pre-rename config location until it has been moved.
use_legacy_config_if_needed() {
  if [[ -z "${GITHUB_REPO_CONFIG:-}" && ! -f "$CONFIG_FILE" && -f "$LEGACY_CONFIG_FILE" ]]; then
    err "Note: using legacy config $LEGACY_CONFIG_FILE; move it to $CONFIG_FILE"
    CONFIG_FILE="$LEGACY_CONFIG_FILE"
  fi
}

valid_account_name() {
  [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]
}

is_config_key() {
  local key="$1" known

  for known in "${CONFIG_KEYS[@]}"; do
    [[ "$key" == "$known" ]] && return 0
  done
  return 1
}

# Turn the right-hand side of KEY=value into the value: strip one pair of
# quotes or a trailing " # comment", and expand $HOME, ${HOME} and a leading ~.
config_value() {
  local raw="$1" value

  raw="${raw#"${raw%%[![:space:]]*}"}"
  if [[ "$raw" =~ ^\"([^\"]*)\"[[:space:]]*(#.*)?$ ]]; then
    value="${BASH_REMATCH[1]}"
  elif [[ "$raw" =~ ^\'([^\']*)\'[[:space:]]*(#.*)?$ ]]; then
    value="${BASH_REMATCH[1]}"
  else
    value="${raw%%[[:space:]]#*}"
    value="${value%"${value##*[![:space:]]}"}"
  fi
  value="${value//\$\{HOME\}/$HOME}"
  value="${value//\$HOME/$HOME}"
  [[ "$value" == "~" || "$value" == "~/"* ]] && value="${HOME}${value:1}"
  printf '%s' "$value"
}

# Read the config into CFG["<section>|KEY"]; the top of the file is section ""
# (the account "default"). The file is parsed, never sourced.
parse_config() {
  local file="$1"
  local section="" line lineno=0 key

  CFG=()
  CFG_SECTIONS=()
  while IFS= read -r line || [[ -n "$line" ]]; do
    lineno=$((lineno + 1))
    line="${line%$'\r'}"
    [[ "$line" =~ ^[[:space:]]*(#.*)?$ ]] && continue
    if [[ "$line" =~ ^[[:space:]]*\[([^]]*)\][[:space:]]*$ ]]; then
      section="${BASH_REMATCH[1]}"
      valid_account_name "$section" && [[ "$section" != "default" ]] \
        || die "$file:$lineno: invalid account section [$section]"
      [[ -z "${CFG["$section|"]+x}" ]] || die "$file:$lineno: duplicate section [$section]"
      CFG["$section|"]=1
      CFG_SECTIONS+=( "$section" )
      continue
    fi
    # The line may hold a token, so errors name the line number, not its text.
    [[ "$line" =~ ^[[:space:]]*(export[[:space:]]+)?([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]] \
      || die "$file:$lineno: expected KEY=\"value\" or [account]"
    key="${BASH_REMATCH[2]}"
    if ! is_config_key "$key"; then
      err "$file:$lineno: ignoring unknown setting $key"
      continue
    fi
    if [[ -n "$section" && "$key" == "ACTIVE_ACCOUNT" ]]; then
      err "$file:$lineno: ACTIVE_ACCOUNT belongs at the top of the file; ignored in [$section]"
      continue
    fi
    CFG["$section|$key"]="$(config_value "${BASH_REMATCH[3]}")"
  done <"$file"
}

account_exists() {
  [[ "$1" == "default" || -n "${CFG["$1|"]+x}" ]]
}

# --account, then GITHUB_ACCOUNT, then ACTIVE_ACCOUNT in the config, then "default".
selected_account() {
  local name=""

  if [[ -n "$ACCOUNT_OPT" ]]; then
    name="$ACCOUNT_OPT"
  elif [[ -n "${GITHUB_ACCOUNT:-}" ]]; then
    name="$GITHUB_ACCOUNT"
  else
    name="${CFG["|ACTIVE_ACCOUNT"]:-}"
  fi
  printf '%s\n' "${name:-default}"
}

# Set shell variables from one section; only keys present there are set.
apply_section() {
  local section="$1" key

  for key in "${CONFIG_KEYS[@]}"; do
    [[ "$key" == "ACTIVE_ACCOUNT" ]] && continue
    if [[ -n "${CFG["$section|$key"]+x}" ]]; then
      printf -v "$key" '%s' "${CFG["$section|$key"]}"
    fi
  done
}

# Apply the top of the config, then the selected account's section. A section
# replaces the token and owner settings entirely, so the default token is
# never paired with another account's owner; DEFAULT_VISIBILITY and
# DEFAULT_BRANCH carry over unless the section sets them.
# $1 = 1 when the config file must exist.
source_config_layers() {
  local strict="$1"
  local key

  use_legacy_config_if_needed
  if [[ -f "$CONFIG_FILE" ]]; then
    parse_config "$CONFIG_FILE"
  elif [[ "$strict" == "1" ]]; then
    die "Missing config: $CONFIG_FILE. Run '$SCRIPT_NAME init-config'."
  fi

  ACCOUNT_NAME="$(selected_account)"
  if [[ "$ACCOUNT_NAME" != "default" ]]; then
    valid_account_name "$ACCOUNT_NAME" || die "Invalid account name: $ACCOUNT_NAME"
    account_exists "$ACCOUNT_NAME" \
      || die "Unknown account: $ACCOUNT_NAME (no [$ACCOUNT_NAME] in $CONFIG_FILE; see '$SCRIPT_NAME accounts')"
  fi

  apply_section ""
  if [[ "$ACCOUNT_NAME" != "default" ]]; then
    for key in "${ACCOUNT_KEYS[@]}"; do
      unset "$key"
    done
    apply_section "$ACCOUNT_NAME"
    err "# account ${ACCOUNT_NAME} (${GITHUB_OWNER:-no owner})"
  fi
}

load_config() {
  source_config_layers 1
  if [[ -z "${GITHUB_TOKEN:-}" && -n "${GITHUB_TOKEN_FILE:-}" ]]; then
    [[ -r "$GITHUB_TOKEN_FILE" ]] || die "Token file is not readable: $GITHUB_TOKEN_FILE"
    GITHUB_TOKEN="$(tr -d '\r\n' < "$GITHUB_TOKEN_FILE")"
  fi
  : "${GITHUB_TOKEN:?GITHUB_TOKEN or GITHUB_TOKEN_FILE is required for account $ACCOUNT_NAME in $CONFIG_FILE}"
  : "${GITHUB_OWNER:?GITHUB_OWNER is required for account $ACCOUNT_NAME in $CONFIG_FILE}"
  GITHUB_OWNER_TYPE="${GITHUB_OWNER_TYPE:-user}"
  DEFAULT_VISIBILITY="${DEFAULT_VISIBILITY:-public}"
  DEFAULT_BRANCH="${DEFAULT_BRANCH:-$DEFAULT_BRANCH_FALLBACK}"
}

# One accounts row, never showing the token itself.
describe_account() {
  local name="$1" section="$1"
  local token_source="missing" token_file

  [[ "$name" == "default" ]] && section=""
  token_file="${CFG["$section|GITHUB_TOKEN_FILE"]:-}"
  if [[ -n "${CFG["$section|GITHUB_TOKEN"]:-}" ]]; then
    token_source="inline"
  elif [[ -n "$token_file" ]]; then
    token_source="file $token_file"
    [[ -r "$token_file" ]] || token_source+=" (unreadable)"
  fi
  printf '%s\t%s\t%s\t%s\n' "$name" "${CFG["$section|GITHUB_OWNER"]:--}" \
    "${CFG["$section|GITHUB_OWNER_TYPE"]:-user}" "$token_source"
}

list_accounts() {
  local current name owner type token_source mark

  use_legacy_config_if_needed
  [[ -f "$CONFIG_FILE" ]] || die "Missing config: $CONFIG_FILE. Run '$SCRIPT_NAME init-config'."
  parse_config "$CONFIG_FILE"
  current="$(selected_account)"
  printf '  %-16s %-24s %-5s %s\n' "ACCOUNT" "OWNER" "TYPE" "TOKEN"
  for name in default "${CFG_SECTIONS[@]}"; do
    IFS=$'\t' read -r name owner type token_source < <(describe_account "$name")
    mark=" "
    [[ "$name" == "$current" ]] && mark="*"
    printf '%s %-16s %-24s %-5s %s\n' "$mark" "$name" "$owner" "$type" "$token_source"
  done
  printf 'Config: %s\n' "$CONFIG_FILE"
  account_exists "$current" || err "Warning: selected account '$current' has no [$current] section"
}

# Replace the config with the text on stdin, keeping its permissions.
replace_config() {
  local tmp

  tmp="$(mktemp "${CONFIG_FILE}.XXXXXX")"
  TMP_PATHS+=( "$tmp" )
  cat >"$tmp"
  chmod --reference="$CONFIG_FILE" "$tmp" 2>/dev/null || chmod 600 "$tmp"
  mv -f "$tmp" "$CONFIG_FILE"
}

# Print the config with the [name] section removed ("" = none), and the top
# ACTIVE_ACCOUNT line set to $2 (empty = removed).
rewrite_config() {
  local drop="$1" active="$2"
  local section="" line done_active=0 skipping=0

  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" =~ ^[[:space:]]*\[([^]]*)\][[:space:]]*$ ]]; then
      if [[ -z "$section" && "$done_active" == "0" && -n "$active" ]]; then
        printf 'ACTIVE_ACCOUNT="%s"\n\n' "$active"
        done_active=1
      fi
      section="${BASH_REMATCH[1]}"
      skipping=0
      [[ -n "$drop" && "$section" == "$drop" ]] && skipping=1
    fi
    [[ "$skipping" == "1" ]] && continue
    if [[ -z "$section" && "$line" =~ ^[[:space:]]*(export[[:space:]]+)?ACTIVE_ACCOUNT= ]]; then
      if [[ "$done_active" == "0" && -n "$active" ]]; then
        printf 'ACTIVE_ACCOUNT="%s"\n' "$active"
        done_active=1
      fi
      continue
    fi
    printf '%s\n' "$line"
  done <"$CONFIG_FILE"
  if [[ "$done_active" == "0" && -n "$active" ]]; then
    printf '\nACTIVE_ACCOUNT="%s"\n' "$active"
  fi
}

add_account() {
  local name="" owner="" owner_type="user" token_file="" token=""
  local arg

  while [[ $# -gt 0 ]]; do
    arg="$1"
    case "$arg" in
      --org) owner_type="org" ;;
      --user) owner_type="user" ;;
      --token-file)
        [[ $# -ge 2 ]] || die "--token-file needs a path"
        token_file="$2"
        shift
        ;;
      --token-file=*) token_file="${arg#*=}" ;;
      -*) die "Unknown option: $arg" ;;
      *)
        if [[ -z "$name" ]]; then name="$arg"
        elif [[ -z "$owner" ]]; then owner="$arg"
        else die "Unexpected argument: $arg"
        fi
        ;;
    esac
    shift
  done

  [[ -n "$name" && -n "$owner" ]] || die "Usage: $SCRIPT_NAME account-add <name> <owner> [--org] [--token-file <path>]"
  valid_account_name "$name" || die "Invalid account name: $name (letters, digits, . _ -)"
  [[ "$name" != "default" ]] || die "'default' is the top of $CONFIG_FILE; edit it there"
  [[ "$owner" =~ ^[A-Za-z0-9-]+$ ]] || die "Invalid GitHub owner: $owner"

  use_legacy_config_if_needed
  if [[ ! -f "$CONFIG_FILE" ]]; then
    mkdir -p "$(dirname "$CONFIG_FILE")"
    ( umask 077; printf '# GitHub repo manager config (see %s init-config for all settings)\n' "$SCRIPT_NAME" >"$CONFIG_FILE" )
  fi
  parse_config "$CONFIG_FILE"
  account_exists "$name" && die "Account already exists: [$name] in $CONFIG_FILE"

  if [[ -n "$token_file" ]]; then
    token_file="$(realpath -m -- "${token_file/#\~/$HOME}")"
    [[ -r "$token_file" ]] || die "Token file is not readable: $token_file"
    [[ "$token_file" != *[\"\'$'\n']* ]] || die "Token file path must not contain quotes"
  else
    if [[ -t 0 ]]; then
      read -rs -p "Token for ${name} (input hidden, empty to fill in later): " token
      printf '\n' >&2
    else
      IFS= read -r token || true
    fi
    token="$(printf '%s' "$token" | tr -d '[:space:]')"
    [[ -z "$token" || "$token" =~ ^[A-Za-z0-9_.-]+$ ]] || die "Token has unexpected characters"
  fi

  {
    cat "$CONFIG_FILE"
    [[ -z "$(tail -c 1 "$CONFIG_FILE")" ]] || printf '\n'
    printf '\n[%s]\n' "$name"
    if [[ -n "$token_file" ]]; then
      printf 'GITHUB_TOKEN_FILE="%s"\n' "$token_file"
    else
      printf 'GITHUB_TOKEN="%s"\n' "$token"
    fi
    printf 'GITHUB_OWNER="%s"\n' "$owner"
    printf 'GITHUB_OWNER_TYPE="%s"\n' "$owner_type"
  } | replace_config
  printf 'Added account [%s] (%s %s) to %s\n' "$name" "$owner_type" "$owner" "$CONFIG_FILE"
  if [[ -z "$token" && -z "$token_file" ]]; then
    printf 'No token given: set GITHUB_TOKEN or GITHUB_TOKEN_FILE under [%s]\n' "$name"
  fi
  printf "Switch with '%s account-use %s' or run one command with '--account %s'\n" "$SCRIPT_NAME" "$name" "$name"
}

use_account() {
  local name="$1"

  use_legacy_config_if_needed
  [[ -f "$CONFIG_FILE" ]] || die "Missing config: $CONFIG_FILE. Run '$SCRIPT_NAME init-config'."
  parse_config "$CONFIG_FILE"
  if [[ "$name" != "default" ]]; then
    valid_account_name "$name" || die "Invalid account name: $name"
    account_exists "$name" || die "Unknown account: $name (see '$SCRIPT_NAME accounts')"
    rewrite_config "" "$name" | replace_config
  else
    rewrite_config "" "" | replace_config
  fi
  printf 'Active account: %s\n' "$name"
  if [[ -n "${GITHUB_ACCOUNT:-}" ]]; then
    err "Note: GITHUB_ACCOUNT=${GITHUB_ACCOUNT} is set and overrides this in the current shell"
  fi
}

remove_account() {
  local name="$1"
  local confirm active

  [[ "$name" != "default" ]] || die "Refusing to remove the default account (the top of $CONFIG_FILE)"
  valid_account_name "$name" || die "Invalid account name: $name"
  use_legacy_config_if_needed
  [[ -f "$CONFIG_FILE" ]] || die "Missing config: $CONFIG_FILE"
  parse_config "$CONFIG_FILE"
  account_exists "$name" || die "Unknown account: $name"

  if [[ "$ASSUME_YES" != "1" ]]; then
    printf 'Type %s to remove its section from %s (a token file it points to is kept): ' "$name" "$CONFIG_FILE" >&2
    read -r confirm
    [[ "$confirm" == "$name" ]] || die "Removal cancelled"
  fi
  active="${CFG["|ACTIVE_ACCOUNT"]:-}"
  if [[ "$active" == "$name" ]]; then
    rewrite_config "$name" "" | replace_config
    printf 'Removed account %s; active account is now default\n' "$name"
  else
    rewrite_config "$name" "$active" | replace_config
    printf 'Removed account %s\n' "$name"
  fi
}

whoami_account() {
  local login

  login="$(gh_api GET "https://api.github.com/user" \
    | python3 -c 'import json, sys; print(json.load(sys.stdin).get("login", ""))')"
  printf 'account %s\n' "$ACCOUNT_NAME"
  printf 'config  %s%s\n' "$CONFIG_FILE" "$([[ "$ACCOUNT_NAME" == default ]] || printf ' [%s]' "$ACCOUNT_NAME")"
  printf 'owner   %s (%s)\n' "$GITHUB_OWNER" "$GITHUB_OWNER_TYPE"
  printf 'login   %s\n' "$login"
  if [[ "$GITHUB_OWNER_TYPE" == "user" && "${login,,}" != "${GITHUB_OWNER,,}" ]]; then
    err "Warning: token belongs to '$login' but GITHUB_OWNER is '$GITHUB_OWNER'"
  fi
}

require_commands() {
  local cmd

  for cmd in git curl python3; do
    command -v "$cmd" >/dev/null 2>&1 || die "Missing required command: $cmd"
  done
}

make_askpass() {
  ASKPASS_FILE="$(mktemp)"
  python3 - "$ASKPASS_FILE" "$GITHUB_TOKEN" <<'PY'
import pathlib
import shlex
import sys

path = pathlib.Path(sys.argv[1])
token = sys.argv[2]
quoted = shlex.quote(token)
path.write_text(
    "#!/usr/bin/env bash\n"
    "case \"$1\" in\n"
    "  *Username*) printf '%s\\n' 'x-access-token' ;;\n"
    f"  *) printf '%s\\n' {quoted} ;;\n"
    "esac\n",
    encoding="utf-8",
)
path.chmod(0o700)
PY
}

git_env() {
  make_askpass
  export GIT_ASKPASS="$ASKPASS_FILE"
  export GIT_TERMINAL_PROMPT=0
}

gh_api() {
  local method="$1"
  local url="$2"
  local data="${3:-}"

  local args=(
    -fsSL
    -H "Authorization: Bearer ${GITHUB_TOKEN}"
    -H "Accept: application/vnd.github+json"
    -H "X-GitHub-Api-Version: 2022-11-28"
  )

  if [[ "$method" != "GET" ]]; then
    args+=( -X "$method" -H "Content-Type: application/json" -d "$data" )
  fi

  local -a shown=( curl -X "$method" -H 'Authorization: Bearer ***' )
  [[ "$method" != "GET" ]] && shown+=( -d "$data" )
  show_cmd "${shown[@]}" "$url"
  curl "${args[@]}" "$url"
}

repo_api_base() {
  printf 'https://api.github.com/repos/%s' "$GITHUB_OWNER"
}

repo_api_url() {
  printf '%s/%s\n' "$(repo_api_base)" "$1"
}

list_api_url() {
  if [[ "$GITHUB_OWNER_TYPE" == "org" ]]; then
    printf 'https://api.github.com/orgs/%s/repos?per_page=100&type=all&sort=updated&page=%s' "$GITHUB_OWNER" "$1"
  else
    printf 'https://api.github.com/user/repos?per_page=100&affiliation=owner&sort=updated&page=%s' "$1"
  fi
}

repo_exists() {
  local repo_name="$1"
  gh_api GET "$(repo_api_base)/${repo_name}" >/dev/null 2>&1
}

create_repo() {
  local repo_name="$1"
  local visibility="${2:-$DEFAULT_VISIBILITY}"
  local endpoint data

  if [[ "$GITHUB_OWNER_TYPE" == "org" ]]; then
    endpoint="https://api.github.com/orgs/${GITHUB_OWNER}/repos"
  else
    endpoint="https://api.github.com/user/repos"
  fi

  data="$(python3 - "$repo_name" "$visibility" <<'PY'
import json
import sys

repo_name = sys.argv[1]
visibility = sys.argv[2]
print(json.dumps({
    "name": repo_name,
    "private": visibility == "private",
    "auto_init": False,
}))
PY
)"

  gh_api POST "$endpoint" "$data" >/dev/null
  printf 'Created %s/%s (%s)\n' "$GITHUB_OWNER" "$repo_name" "$visibility"
}

ensure_repo_exists() {
  local repo_name="$1"
  local visibility="${2:-$DEFAULT_VISIBILITY}"

  if repo_exists "$repo_name"; then
    return 0
  fi

  create_repo "$repo_name" "$visibility"
}

ensure_local_git_repo() {
  local dir="$1"
  local branch="${2:-$DEFAULT_BRANCH}"

  if ! git -C "$dir" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    run git -C "$dir" init -b "$branch" >/dev/null
  fi
}

set_origin_url() {
  local dir="$1"
  local owner="$2"
  local repo_name="$3"
  local url="https://github.com/${owner}/${repo_name}.git"

  if git -C "$dir" remote get-url origin >/dev/null 2>&1; then
    run git -C "$dir" remote set-url origin "$url"
  else
    run git -C "$dir" remote add origin "$url"
  fi
}

current_branch() {
  local dir="$1"
  local branch

  branch="$(git -C "$dir" symbolic-ref --quiet --short HEAD 2>/dev/null || true)"
  if [[ -z "$branch" || "$branch" == "HEAD" ]]; then
    branch="$(git -C "$dir" rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
  fi
  if [[ -z "$branch" || "$branch" == "HEAD" ]]; then
    branch="$DEFAULT_BRANCH"
  fi
  printf '%s\n' "$branch"
}

repo_name_from_dir() {
  local dir="$1"
  basename "${dir%/}"
}

repo_from_origin() {
  local origin="$1"
  python3 - "$origin" <<'PY'
import re
import sys

origin = sys.argv[1]
patterns = [
    r'^git@github\.com:(?P<owner>[^/]+)/(?P<repo>[^/]+?)(?:\.git)?$',
    r'^https?://(?:[^@/]+@)?github\.com/(?P<owner>[^/]+)/(?P<repo>[^/]+?)(?:\.git)?$',
]
for pattern in patterns:
    match = re.match(pattern, origin)
    if match:
        print(match.group('owner'))
        print(match.group('repo'))
        break
else:
    sys.exit(1)
PY
}

local_repo_owner_and_name() {
  local dir="$1"
  local origin owner repo_name
  local -a parsed

  if origin="$(git -C "$dir" remote get-url origin 2>/dev/null)"; then
    if mapfile -t parsed < <(repo_from_origin "$origin"); then
      owner="${parsed[0]}"
      repo_name="${parsed[1]}"
      printf '%s\t%s\n' "$owner" "$repo_name"
      return 0
    fi
  fi

  printf '%s\t%s\n' "$GITHUB_OWNER" "$(repo_name_from_dir "$dir")"
}

push_local_repo() {
  local dir="$1"
  local repo_name="${2:-}"
  local branch="${3:-}"
  local visibility="${4:-$DEFAULT_VISIBILITY}"
  local owner="$GITHUB_OWNER"

  [[ -d "$dir" ]] || die "Local folder not found: $dir"
  ensure_local_git_repo "$dir" "$DEFAULT_BRANCH"

  if [[ -z "$repo_name" ]]; then
    repo_name="$(local_repo_owner_and_name "$dir" | cut -f2)"
  fi
  if [[ -z "$branch" ]]; then
    branch="$(current_branch "$dir")"
  fi

  ensure_repo_exists "$repo_name" "$visibility"
  set_origin_url "$dir" "$owner" "$repo_name"

  if ! git -C "$dir" rev-parse --verify HEAD >/dev/null 2>&1; then
    die "${dir} has no commits yet. Create at least one commit before pushing."
  fi

  git_env
  run git -C "$dir" push -u origin "$branch"
}

create_local_repo() {
  local dir="$1"
  local repo_name="${2:-}"
  local visibility="${3:-$DEFAULT_VISIBILITY}"
  local owner="$GITHUB_OWNER"

  [[ -d "$dir" ]] || die "Local folder not found: $dir"
  ensure_local_git_repo "$dir" "$DEFAULT_BRANCH"

  if [[ -z "$repo_name" ]]; then
    repo_name="$(repo_name_from_dir "$dir")"
  fi

  ensure_repo_exists "$repo_name" "$visibility"
  set_origin_url "$dir" "$owner" "$repo_name"
  printf 'Pointed %s at %s/%s\n' "$dir" "$owner" "$repo_name"
}

rename_remote_repo() {
  local dir="$1"
  local new_repo_name="$2"
  local owner old_repo
  local origin
  local -a parsed

  [[ -d "$dir" ]] || die "Local folder not found: $dir"
  ensure_local_git_repo "$dir" "$DEFAULT_BRANCH"

  if origin="$(git -C "$dir" remote get-url origin 2>/dev/null)"; then
    if mapfile -t parsed < <(repo_from_origin "$origin"); then
      owner="${parsed[0]}"
      old_repo="${parsed[1]}"
    else
      owner="$GITHUB_OWNER"
      old_repo="$(repo_name_from_dir "$dir")"
    fi
  else
    owner="$GITHUB_OWNER"
    old_repo="$(repo_name_from_dir "$dir")"
  fi

  if [[ "$old_repo" == "$new_repo_name" ]]; then
    printf 'Repo already named %s\n' "$new_repo_name"
    set_origin_url "$dir" "$owner" "$new_repo_name"
    return 0
  fi

  local data
  data="$(python3 - "$new_repo_name" <<'PY'
import json
import sys

print(json.dumps({"name": sys.argv[1]}))
PY
)"

  gh_api PATCH "$(repo_api_base)/${old_repo}" "$data" >/dev/null
  set_origin_url "$dir" "$owner" "$new_repo_name"
  printf 'Renamed %s/%s -> %s/%s\n' "$owner" "$old_repo" "$owner" "$new_repo_name"
}

set_private_repo() {
  local repo_name="$1"

  gh_api PATCH "$(repo_api_url "$repo_name")" '{"private":true}' >/dev/null
  printf 'Set %s/%s to private\n' "$GITHUB_OWNER" "$repo_name"
}

set_public_repo() {
  local repo_name="$1"

  gh_api PATCH "$(repo_api_url "$repo_name")" '{"private":false}' >/dev/null
  printf 'Set %s/%s to public\n' "$GITHUB_OWNER" "$repo_name"
}

verify_repo() {
  local repo_name="$1"

  gh_api GET "$(repo_api_url "$repo_name")" | python3 -c '
import json
import sys

data = json.load(sys.stdin)
for key in ("full_name", "private", "html_url"):
    print(f"{key} {json.dumps(data[key])}")
'
}

sync_name_from_dir() {
  local dir="$1"
  rename_remote_repo "$dir" "$(repo_name_from_dir "$dir")"
}

delete_repo() {
  local repo_name="$1"

  if [[ "$ASSUME_YES" != "1" ]]; then
    printf 'Type %s to confirm deletion: ' "$repo_name" >&2
    local confirm
    read -r confirm
    [[ "$confirm" == "$repo_name" ]] || die "Deletion cancelled"
  fi

  gh_api DELETE "$(repo_api_base)/${repo_name}" >/dev/null
  printf 'Deleted %s/%s\n' "$GITHUB_OWNER" "$repo_name"
}

list_repos() {
  local page=1
  local total=0
  local url count tmp

  printf '%-32s %-8s %-16s %s\n' "REPO" "VIS" "BRANCH" "URL"

  while :; do
    url="$(list_api_url "$page")"
    tmp="$(mktemp)"
    gh_api GET "$url" >"$tmp"

    count="$(python3 - "$tmp" <<'PY'
import json
import sys

with open(sys.argv[1], encoding='utf-8') as handle:
    data = json.load(handle)
print(len(data))
PY
)"

    if [[ "$count" == "0" ]]; then
      rm -f "$tmp"
      break
    fi

    python3 - "$tmp" <<'PY'
import json
import sys

with open(sys.argv[1], encoding='utf-8') as handle:
    data = json.load(handle)

for repo in data:
    visibility = 'private' if repo.get('private') else 'public'
    print(f"{repo.get('name', '')}\t{visibility}\t{repo.get('default_branch', '')}\t{repo.get('html_url', '')}")
PY

    total=$((total + count))
    rm -f "$tmp"
    [[ "$count" -lt 100 ]] && break
    page=$((page + 1))
  done

  printf 'Total: %s\n' "$total"
}

# Like load_config, but a missing config or token is fine: public repos and
# SSH remotes work without one.
try_load_config() {
  source_config_layers 0
  if [[ -z "${GITHUB_TOKEN:-}" && -n "${GITHUB_TOKEN_FILE:-}" && -r "${GITHUB_TOKEN_FILE}" ]]; then
    GITHUB_TOKEN="$(tr -d '\r\n' < "$GITHUB_TOKEN_FILE")"
  fi
  GITHUB_TOKEN="${GITHUB_TOKEN:-}"
  GITHUB_OWNER="${GITHUB_OWNER:-}"
  DEFAULT_BRANCH="${DEFAULT_BRANCH:-$DEFAULT_BRANCH_FALLBACK}"
}

is_github_https_url() {
  [[ "$1" =~ ^https://([^@/]+@)?github\.com/ ]]
}

# Only hand the token to git when the remote is GitHub over HTTPS, so it is
# never offered to another host.
git_env_for_url() {
  if [[ -n "${GITHUB_TOKEN:-}" ]] && is_github_https_url "$1"; then
    git_env
  fi
}

# Turn "repo" or "owner/repo" into "owner/repo".
resolve_repo_spec() {
  local spec="$1"

  [[ "$spec" =~ ^[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)?$ ]] || die "Invalid repo: $spec"
  if [[ "$spec" == */* ]]; then
    printf '%s\n' "${spec%.git}"
  else
    [[ -n "${GITHUB_OWNER:-}" ]] || die "GITHUB_OWNER is not set; use owner/repo or set it in $CONFIG_FILE"
    printf '%s/%s\n' "$GITHUB_OWNER" "${spec%.git}"
  fi
}

is_work_tree() {
  [[ -d "$1" ]] && git -C "$1" rev-parse --is-inside-work-tree >/dev/null 2>&1
}

require_work_tree() {
  is_work_tree "$1" || die "Not a git work tree: $1"
}

urlencode() {
  python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$1"
}

# Fetch every page of a GitHub list endpoint and print one merged JSON array.
gh_api_all() {
  local base="$1"
  local page=1
  local sep='?'
  local tmpdir count

  [[ "$base" == *\?* ]] && sep='&'
  tmpdir="$(mktemp -d)"
  TMP_PATHS+=( "$tmpdir" )

  while :; do
    gh_api GET "${base}${sep}per_page=100&page=${page}" >"${tmpdir}/$(printf '%05d' "$page").json"
    count="$(python3 -c 'import json, sys; print(len(json.load(open(sys.argv[1], encoding="utf-8"))))' \
      "${tmpdir}/$(printf '%05d' "$page").json")"
    [[ "$count" -lt 100 ]] && break
    page=$((page + 1))
  done

  python3 - "$tmpdir" <<'PY'
import json
import pathlib
import sys

merged = []
for path in sorted(pathlib.Path(sys.argv[1]).glob('*.json')):
    merged.extend(json.loads(path.read_text(encoding='utf-8')))
json.dump(merged, sys.stdout)
PY
}

clone_repo() {
  local source="$1"
  local dir="${2:-}"
  local branch="${3:-}"
  local url
  local -a args=( clone )

  if [[ "$source" == *://* || "$source" == git@* ]]; then
    url="$source"
  else
    url="https://github.com/$(resolve_repo_spec "$source").git"
  fi

  [[ -n "$branch" ]] && args+=( --branch "$branch" )
  args+=( "$url" )
  [[ -n "$dir" ]] && args+=( "$dir" )

  git_env_for_url "$url"
  run git "${args[@]}"
}

pull_repo() {
  local dir="$1"
  local branch="${2:-}"
  local mode="${3:---ff-only}"
  local origin

  require_work_tree "$dir"
  origin="$(git -C "$dir" remote get-url origin 2>/dev/null)" || die "${dir} has no origin remote"

  git_env_for_url "$origin"
  if [[ -n "$branch" ]]; then
    run git -C "$dir" pull "$mode" origin "$branch"
  else
    run git -C "$dir" pull "$mode"
  fi
}

fetch_repo() {
  local dir="$1"
  local origin

  require_work_tree "$dir"
  origin="$(git -C "$dir" remote get-url origin 2>/dev/null)" || die "${dir} has no origin remote"

  git_env_for_url "$origin"
  run git -C "$dir" fetch --prune --tags origin
}

status_repo() {
  local dir="$1"
  local origin

  require_work_tree "$dir"
  origin="$(git -C "$dir" remote get-url origin 2>/dev/null || printf '(none)')"
  printf 'origin  %s\n' "$origin"
  printf 'last    %s\n' "$(git -C "$dir" log -1 --format='%h %cs %s' 2>/dev/null || printf '(no commits)')"
  run git -C "$dir" status --short --branch
}

list_branches() {
  local target="$1"
  local spec default_branch

  if is_work_tree "$target"; then
    run git -C "$target" for-each-ref --sort=refname \
      --format='%(if)%(symref)%(then)%(else)%(HEAD) %(refname:short)%09%(objectname:short)%09%(committerdate:short)%09%(subject)%(end)' \
      refs/heads refs/remotes | awk 'NF' | column -t -s $'\t'
    return 0
  fi

  load_config
  spec="$(resolve_repo_spec "$target")"
  default_branch="$(gh_api GET "https://api.github.com/repos/${spec}" \
    | python3 -c 'import json, sys; print(json.load(sys.stdin).get("default_branch", ""))')"
  gh_api_all "https://api.github.com/repos/${spec}/branches" | python3 -c '
import json
import sys

default = sys.argv[1]
branches = json.load(sys.stdin)
print("  %-40s %-9s %s" % ("BRANCH", "SHA", "PROTECTED"))
for branch in branches:
    mark = "*" if branch["name"] == default else " "
    protected = "yes" if branch.get("protected") else ""
    print("%s %-40s %-9s %s" % (mark, branch["name"], branch["commit"]["sha"][:7], protected))
print("Total: %d" % len(branches))
' "$default_branch"
}

list_tags() {
  local target="$1"
  local spec

  if is_work_tree "$target"; then
    run git -C "$target" for-each-ref --sort=-creatordate \
      --format='%(refname:short)%09%(objectname:short)%09%(creatordate:short)%09%(subject)' \
      refs/tags | column -t -s $'\t'
    return 0
  fi

  load_config
  spec="$(resolve_repo_spec "$target")"
  gh_api_all "https://api.github.com/repos/${spec}/tags" | python3 -c '
import json
import sys

tags = json.load(sys.stdin)
print("%-40s %s" % ("TAG", "SHA"))
for tag in tags:
    print("%-40s %s" % (tag["name"], tag["commit"]["sha"][:7]))
print("Total: %d" % len(tags))
'
}

show_log() {
  local target="$1"
  local count="${2:-20}"
  local branch="${3:-}"
  local spec url

  [[ "$count" =~ ^[0-9]+$ && "$count" -gt 0 ]] || die "Count must be a positive number: $count"

  if is_work_tree "$target"; then
    local -a args=( log --format='%h %cs %<(16,trunc)%an %s%d' -n "$count" )
    [[ -n "$branch" ]] && args+=( "$branch" )
    run git -C "$target" "${args[@]}"
    return 0
  fi

  load_config
  spec="$(resolve_repo_spec "$target")"
  [[ "$count" -le 100 ]] || die "GitHub log is limited to 100 commits"
  url="https://api.github.com/repos/${spec}/commits?per_page=${count}"
  [[ -n "$branch" ]] && url+="&sha=$(urlencode "$branch")"
  gh_api GET "$url" | python3 -c '
import json
import sys

for item in json.load(sys.stdin):
    commit = item["commit"]
    author = (commit.get("author") or {}).get("name", "")[:16]
    date = (commit.get("committer") or {}).get("date", "")[:10]
    subject = commit.get("message", "").splitlines()[0] if commit.get("message") else ""
    print("%s %s %-16s %s" % (item["sha"][:7], date, author, subject))
'
}

list_releases() {
  local spec

  spec="$(resolve_repo_spec "$1")"
  gh_api_all "https://api.github.com/repos/${spec}/releases" | python3 -c '
import json
import sys

releases = json.load(sys.stdin)
print("%-24s %-10s %-16s %s" % ("TAG", "DATE", "FLAGS", "NAME"))
for rel in releases:
    flags = ",".join(f for f, on in (("draft", rel.get("draft")), ("prerelease", rel.get("prerelease"))) if on)
    date = (rel.get("published_at") or rel.get("created_at") or "")[:10]
    print("%-24s %-10s %-16s %s" % (rel.get("tag_name", ""), date, flags, rel.get("name") or ""))
print("Total: %d" % len(releases))
'
}

# ---- cleaned copies ---------------------------------------------------------

copy_rules_file() {
  printf '%s/copies/%s/%s.conf\n' "$(dirname "$CONFIG_FILE")" "$GITHUB_OWNER" "$1"
}

write_copy_rules_template() {
  local path="$1"

  mkdir -p "$(dirname "$path")"
  cat >"$path" <<'RULES'
# Rules for a cleaned copy (publish-copy). KEY="value" lines; all are optional,
# and AUTHOR_FROM, DROP, and REPLACE can be given more than once.
# The same rules always give the same commits: changing them later rewrites the
# copy's history, which then needs --force once.

# Who the commits are by in the copy. Without AUTHOR_FROM every commit is;
# with it, only those by these email addresses.
# AUTHOR="name <id+name@users.noreply.github.com>"
# AUTHOR_FROM="old@example.com"

# Files or folders left out of every version.
# DROP="docs"

# Text replaced in every file and commit message (upper/lower case ignored),
# in this order. Nothing after => removes the text.
# REPLACE="old name=>new name"

# Versions before this commit show its README.md instead of their own.
# README_FROM="commit id"
RULES
  chmod 600 "$path"
}

# Rebuild <branch> of <dir> by the rules into the bare repository <out>, then
# check that nothing the rules leave out is still there.
build_clean_copy() {
  python3 - "$@" <<'PY'
import re
import subprocess
import sys

source, branch, out, rules_path = sys.argv[1:5]
GIT = ["git", "-c", "safe.directory=*"]


def git(repo, *args, data=None):
    return subprocess.run(GIT + ["-C", repo, *args], input=data, stdout=subprocess.PIPE, check=True).stdout


rules = {"AUTHOR": [], "AUTHOR_FROM": [], "DROP": [], "REPLACE": [], "README_FROM": []}
with open(rules_path, encoding="utf-8") as handle:
    for number, line in enumerate(handle, 1):
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        found = re.fullmatch(r'(\w+)="(.*)"', line)
        if not found or found[1] not in rules or not found[2]:
            sys.exit(f"{rules_path}, line {number}: not a rule")
        rules[found[1]].append(found[2])
for key in ("AUTHOR", "README_FROM"):
    if len(rules[key]) > 1:
        sys.exit(f"{rules_path}: {key} can be given only once")
if rules["AUTHOR"] and not re.fullmatch(r"[^<>]+ <[^<> ]+>", rules["AUTHOR"][0]):
    sys.exit(f'{rules_path}: AUTHOR is "name <email>"')
if rules["AUTHOR_FROM"] and not rules["AUTHOR"]:
    sys.exit(f"{rules_path}: AUTHOR_FROM needs an AUTHOR")

author = rules["AUTHOR"][0].encode() if rules["AUTHOR"] else None
senders = {email.encode().lower() for email in rules["AUTHOR_FROM"]}
drops = [path.strip("/").encode() for path in rules["DROP"]]
swaps = []
for rule in rules["REPLACE"]:
    old, arrow, new = rule.partition("=>")
    if not arrow or not old:
        sys.exit(f'{rules_path}: REPLACE is "old=>new"')
    swaps.append((re.compile(re.escape(old.encode()), re.I), new.encode()))
pin = readme = None
if rules["README_FROM"]:
    pin = git(source, "rev-parse", "--verify", rules["README_FROM"][0] + "^{commit}").strip()
    readme = git(source, "show", pin.decode() + ":README.md")
    if subprocess.run(GIT + ["-C", source, "merge-base", "--is-ancestor", pin.decode(), branch]).returncode:
        sys.exit(f"{rules_path}: README_FROM is not in {branch}")


def left_out(path):
    return any(path == drop or path.startswith(drop + b"/") for drop in drops)


def clean(data):
    if b"\0" not in data:  # never inside a binary file
        for old, new in swaps:
            data = old.sub(lambda _match, new=new: new, data)
    return data


def unquote(path):
    if not path.startswith(b'"'):
        return path
    plain = {b"n": b"\n", b"t": b"\t", b"r": b"\r", b"a": b"\a", b"b": b"\b", b"f": b"\f", b"v": b"\v"}
    return re.sub(rb"\\([0-7]{3}|.)", lambda m: bytes([int(m[1], 8)]) if len(m[1]) == 3 else plain.get(m[1], m[1]), path[1:-1])


subprocess.run(["git", "init", "-q", "--bare", "-b", branch, out], check=True)
export = subprocess.Popen(GIT + ["-C", source, "fast-export", "--show-original-ids", "--signed-tags=strip", "refs/heads/" + branch], stdout=subprocess.PIPE)
load = subprocess.Popen(["git", "-C", out, "fast-import", "--quiet"], stdin=subprocess.PIPE)
read, write = export.stdout, load.stdin.write


def block(line):
    data = clean(read.read(int(line[5:])))
    return b"data %d\n" % len(data) + data


parents = {}  # a commit left empty -> the commit before it


def real(mark):
    while mark in parents:
        mark = parents[mark]
    return mark


first, pinned, emptied = True, pin is None, 0
line = read.readline()
while line:
    if not line.startswith(b"commit "):
        if line.startswith(b"data "):
            write(block(line))
        elif line.startswith(b"from "):
            write(b"from " + real(line[5:].strip()) + b"\n")
        elif not line.startswith(b"original-oid "):
            write(line)
        line = read.readline()
        continue
    head, changes, had, mark, parent, merge, here = [line], [], False, None, None, False, False
    line = read.readline()
    while line and not re.match(rb"(commit|blob|reset|tag|done)\b", line):
        if line.startswith(b"mark "):
            mark = line[5:].strip()
            head.append(line)
        elif line.startswith(b"original-oid "):
            here = line.split()[1] == pin
        elif line.startswith(b"data "):
            head.append(block(line))
        elif line.startswith(b"from "):
            parent = real(line[5:].strip())
            head.append(b"from " + parent + b"\n")
        elif line.startswith(b"merge "):
            merge = True
            head.append(b"merge " + real(line[6:].strip()) + b"\n")
        elif line.startswith((b"M ", b"D ")):
            had = True
            path = unquote(line.rstrip(b"\n").split(b" ", 3 if line[:1] == b"M" else 1)[-1])
            if not left_out(path) and (pinned or here or path != b"README.md"):
                changes.append(line)
        elif line.startswith((b"author ", b"committer ")):
            role, _, rest = line.partition(b" ")
            email = rest[rest.rindex(b"<") + 1:rest.rindex(b">")].lower()
            if author and (not senders or email in senders):
                line = role + b" " + author + rest[rest.rindex(b">") + 1:]
            head.append(line)
        elif line.startswith(b"encoding "):
            head.append(line)
        elif line.strip():
            sys.exit(f"Unexpected line from git fast-export: {line[:60]!r}")
        line = read.readline()
    pinned = pinned or here
    if first and pin and not left_out(b"README.md"):
        body = clean(readme)
        changes.append(b"M 100644 inline README.md\ndata %d\n" % len(body) + body + b"\n")
    first = False
    if had and not changes and parent and not merge:
        parents[mark] = parent
        emptied += 1
        continue
    write(b"".join(head) + b"".join(changes) + b"\n")
load.stdin.close()
if export.wait() or load.wait():
    sys.exit("Building the copy failed")

# Look at the result itself, not at what the filter meant to do.
objects = [entry.split(b" ", 1) for entry in git(out, "rev-list", "--objects", branch).splitlines()]
kept = sorted({entry[1].decode("utf-8", "replace") for entry in objects if len(entry) > 1 and left_out(entry[1])})
if kept:
    sys.exit("Still in the copy: " + ", ".join(kept[:5]))
everything = git(out, "cat-file", "--batch", data=b"\n".join(entry[0] for entry in objects) + b"\n") if swaps else b""
for old, new in swaps:
    if not old.search(new) and old.search(everything):
        sys.exit("Still in the copy (in a file name, an author, or a binary file): " + rules["REPLACE"][[s[0] for s in swaps].index(old)].partition("=>")[0])
count = int(git(out, "rev-list", "--count", branch))
print(f"Cleaned copy: {count} commits" + (f" ({emptied} left out: nothing in them is kept)" if emptied else ""))
PY
}

publish_copy() {
  local dir="$1"
  local repo_name="${2:-}"
  local dry_run="$3" force="$4"
  local branch="$DEFAULT_BRANCH"
  local rules work url new old lease
  local -a source=()

  [[ -d "$dir" ]] || die "Local folder not found: $dir"
  git -c safe.directory='*' -C "$dir" rev-parse --verify --quiet "refs/heads/$branch" >/dev/null \
    || die "$dir has no branch $branch"
  if mapfile -t source < <(repo_from_origin "$(git -c safe.directory='*' -C "$dir" remote get-url origin 2>/dev/null)" 2>/dev/null); then
    repo_name="${repo_name:-${source[1]:-}}"
  fi
  repo_name="${repo_name:-$(repo_name_from_dir "$dir")}"
  if [[ "${source[0]:-}" == "$GITHUB_OWNER" && "${source[1]:-}" == "$repo_name" ]]; then
    die "$GITHUB_OWNER/$repo_name is the origin of $dir: a copy goes to another account (--account) or repo name"
  fi

  rules="$(copy_rules_file "$repo_name")"
  if [[ ! -f "$rules" ]]; then
    write_copy_rules_template "$rules"
    die "No rules yet for $GITHUB_OWNER/$repo_name: set them in $rules, then run this again"
  fi

  work="$(mktemp -d)"
  TMP_PATHS+=( "$work" )
  build_clean_copy "$dir" "$branch" "$work/copy.git" "$rules"
  new="$(git -C "$work/copy.git" rev-parse "$branch")"

  url="https://github.com/${GITHUB_OWNER}/${repo_name}.git"
  git_env
  if repo_exists "$repo_name"; then
    old="$(run git ls-remote "$url" "refs/heads/$branch" | cut -f1)"
  else
    old=""
    if [[ "$dry_run" == 1 ]]; then
      printf 'Dry run: would create %s/%s (%s) and push %s\n' "$GITHUB_OWNER" "$repo_name" "$DEFAULT_VISIBILITY" "${new:0:7}"
      return 0
    fi
    create_repo "$repo_name" "$DEFAULT_VISIBILITY"
  fi

  if [[ "$old" == "$new" ]]; then
    printf '%s/%s is up to date (%s)\n' "$GITHUB_OWNER" "$repo_name" "${new:0:7}"
    return 0
  fi
  if [[ -n "$old" ]] && ! git -C "$work/copy.git" merge-base --is-ancestor "$old" "$new" 2>/dev/null; then
    [[ "$force" == 1 ]] || die "$GITHUB_OWNER/$repo_name ($branch at ${old:0:7}) has commits this copy does not: the rules or the history changed, or someone pushed there. Look first; --force replaces it"
  fi
  if [[ "$dry_run" == 1 ]]; then
    printf 'Dry run: would push %s to %s/%s (now %s)\n' "${new:0:7}" "$GITHUB_OWNER" "$repo_name" "${old:-empty}"
    return 0
  fi
  # The lease: only if the branch is still where it was a moment ago.
  lease="--force-with-lease=${branch}:${old}"
  if [[ "$force" == 1 ]]; then
    run git -C "$work/copy.git" push "$lease" "$url" "$branch:$branch"
  else
    run git -C "$work/copy.git" push "$url" "$branch:$branch"
  fi
  printf 'Published %s to %s/%s (%s)\n' "$dir" "$GITHUB_OWNER" "$repo_name" "${new:0:7}"
}

# Pull -a/--account out of the arguments wherever it appears.
parse_global_options() {
  ARGS=()
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -a|--account)
        [[ $# -ge 2 && -n "$2" ]] || die "$1 needs an account name"
        ACCOUNT_OPT="$2"
        shift 2
        ;;
      --account=*)
        ACCOUNT_OPT="${1#*=}"
        [[ -n "$ACCOUNT_OPT" ]] || die "--account needs an account name"
        shift
        ;;
      *)
        ARGS+=( "$1" )
        shift
        ;;
    esac
  done
}

main() {
  local cmd="${1:-}"

  case "$cmd" in
    accounts)
      list_accounts
      ;;
    account-add)
      add_account "${@:2}"
      ;;
    account-use)
      [[ $# -eq 2 ]] || die "Usage: $SCRIPT_NAME account-use <name>"
      use_account "${2}"
      ;;
    account-remove)
      [[ $# -ge 2 ]] || die "Usage: $SCRIPT_NAME account-remove <name> [--yes]"
      if [[ "${3:-}" == "--yes" ]]; then
        ASSUME_YES=1
      fi
      remove_account "${2}"
      ;;
    whoami)
      require_commands
      load_config
      whoami_account
      ;;
    init-config)
      write_config_template "${2:-$CONFIG_FILE}"
      ;;
    list)
      require_commands
      load_config
      list_repos
      ;;
    create)
      require_commands
      load_config
      [[ $# -ge 2 ]] || die "Usage: $SCRIPT_NAME create <dir> [repo] [visibility]"
      create_local_repo "${2}" "${3:-}" "${4:-$DEFAULT_VISIBILITY}"
      ;;
    push)
      require_commands
      load_config
      [[ $# -ge 2 ]] || die "Usage: $SCRIPT_NAME push <dir> [repo] [branch] [visibility]"
      push_local_repo "${2}" "${3:-}" "${4:-}" "${5:-$DEFAULT_VISIBILITY}"
      ;;
    publish-copy)
      require_commands
      load_config
      local -a names=()
      local arg dry_run=0 force=0
      for arg in "${@:2}"; do
        case "$arg" in
          --dry-run) dry_run=1 ;;
          --force) force=1 ;;
          -*) die "Unknown option: $arg" ;;
          *) names+=( "$arg" ) ;;
        esac
      done
      [[ ${#names[@]} -ge 1 && ${#names[@]} -le 2 ]] || die "Usage: $SCRIPT_NAME publish-copy <dir> [repo] [--dry-run] [--force]"
      publish_copy "${names[0]}" "${names[1]:-}" "$dry_run" "$force"
      ;;
    rename)
      require_commands
      load_config
      [[ $# -ge 3 ]] || die "Usage: $SCRIPT_NAME rename <dir> <new-repo>"
      rename_remote_repo "${2}" "${3}"
      ;;
    sync-name)
      require_commands
      load_config
      [[ $# -ge 2 ]] || die "Usage: $SCRIPT_NAME sync-name <dir>"
      sync_name_from_dir "${2}"
      ;;
    private)
      require_commands
      load_config
      [[ $# -eq 2 ]] || die "Usage: $SCRIPT_NAME private <repo>"
      set_private_repo "${2}"
      ;;
    public)
      require_commands
      load_config
      [[ $# -eq 2 ]] || die "Usage: $SCRIPT_NAME public <repo>"
      set_public_repo "${2}"
      ;;
    verify)
      require_commands
      load_config
      [[ $# -eq 2 ]] || die "Usage: $SCRIPT_NAME verify <repo>"
      verify_repo "${2}"
      ;;
    delete)
      require_commands
      load_config
      [[ $# -ge 2 ]] || die "Usage: $SCRIPT_NAME delete <repo> [--yes]"
      if [[ "${3:-}" == "--yes" ]]; then
        ASSUME_YES=1
      fi
      delete_repo "${2}"
      ;;
    clone)
      require_commands
      try_load_config
      [[ $# -ge 2 ]] || die "Usage: $SCRIPT_NAME clone <repo|owner/repo|url> [dir] [branch]"
      clone_repo "${2}" "${3:-}" "${4:-}"
      ;;
    pull)
      require_commands
      try_load_config
      local mode="--ff-only"
      local -a rest=()
      local arg
      for arg in "${@:2}"; do
        case "$arg" in
          --rebase) mode="--rebase" ;;
          --ff-only) mode="--ff-only" ;;
          *) rest+=( "$arg" ) ;;
        esac
      done
      [[ ${#rest[@]} -ge 1 ]] || die "Usage: $SCRIPT_NAME pull <dir> [branch] [--rebase]"
      pull_repo "${rest[0]}" "${rest[1]:-}" "$mode"
      ;;
    fetch)
      require_commands
      try_load_config
      [[ $# -eq 2 ]] || die "Usage: $SCRIPT_NAME fetch <dir>"
      fetch_repo "${2}"
      ;;
    status)
      [[ $# -eq 2 ]] || die "Usage: $SCRIPT_NAME status <dir>"
      status_repo "${2}"
      ;;
    branches)
      require_commands
      try_load_config
      [[ $# -eq 2 ]] || die "Usage: $SCRIPT_NAME branches <dir|repo>"
      list_branches "${2}"
      ;;
    tags)
      require_commands
      try_load_config
      [[ $# -eq 2 ]] || die "Usage: $SCRIPT_NAME tags <dir|repo>"
      list_tags "${2}"
      ;;
    log)
      require_commands
      try_load_config
      [[ $# -ge 2 ]] || die "Usage: $SCRIPT_NAME log <dir|repo> [count] [branch]"
      show_log "${2}" "${3:-20}" "${4:-}"
      ;;
    releases)
      require_commands
      load_config
      [[ $# -eq 2 ]] || die "Usage: $SCRIPT_NAME releases <repo>"
      list_releases "${2}"
      ;;
    -h|--help|help|"")
      usage
      ;;
    *)
      die "Unknown command: $cmd"
      ;;
  esac
}

ARGS=()
parse_global_options "$@"
main "${ARGS[@]+"${ARGS[@]}"}"
