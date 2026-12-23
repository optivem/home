#!/usr/bin/env bash
# STOPGAP until optivem/gh-optivem#577 ships (gh optivem environment verify/setup do this); delete it then.
# Check, and renew where needed, the GitHub tokens gh optivem reads:
#
#   WORKFLOW_TOKEN  repo, workflow
#   REPO_TOKEN      repo
#   GHCR_TOKEN      write:packages, read:packages, delete:packages
#
# (scopes from docs/setup.md of optivem/gh-optivem)
#
# First it checks each token with GitHub: valid (and until when), expiring
# within $WARN_DAYS days, expired or revoked, missing a scope, or not set.
# Then, for each one that needs it: when GitHub rejects the stored value, it
# asks for the current one first (the token may be fine and only this computer's
# copy old), and to regenerate only without it; an expiring one is regenerated;
# one that is not set is reported as not found, with a link to GitHub's "new
# token" form, scopes ticked. The value you paste is hidden and not kept in the
# shell history. A new token is checked with GitHub
# before it is saved: a rejected one is never stored. It is saved as a user
# environment variable (Windows: setx; macOS/Linux: an export line in
# ~/.bashrc). At the end it runs `gh optivem environment verify`.
#
# Usage:
#   ./scripts/set-gh-optivem-tokens.sh              # check all, renew the ones that need it
#   ./scripts/set-gh-optivem-tokens.sh --check      # only check and report (exit 1 if any needs renewing)
#   ./scripts/set-gh-optivem-tokens.sh --all        # ask for every token, also the valid ones
#   ./scripts/set-gh-optivem-tokens.sh GHCR_TOKEN   # only the tokens named
#
# Restart VS Code and your terminals after a change so they see the new values.
set -euo pipefail

WARN_DAYS=${WARN_DAYS:-14}
TOKENS_URL="https://github.com/settings/tokens"
check_only=0
ask_all=0
names=()
for arg in "$@"; do
  case "$arg" in
    --check) check_only=1 ;;
    --all) ask_all=1 ;;
    -h | --help) sed -n '2,29p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) echo "❌ unknown option $arg (valid: --check, --all, --help)" >&2; exit 2 ;;
    *) names+=("$arg") ;;
  esac
done
[ ${#names[@]} -eq 0 ] && names=(WORKFLOW_TOKEN REPO_TOKEN GHCR_TOKEN)

# scopes_of NAME: the classic scopes the token needs, comma-separated.
scopes_of() {
  case "$1" in
    WORKFLOW_TOKEN) echo "repo,workflow" ;;
    REPO_TOKEN) echo "repo" ;;
    GHCR_TOKEN) echo "write:packages,read:packages,delete:packages" ;;
    *) echo "❌ no known scopes for $1 (known: WORKFLOW_TOKEN, REPO_TOKEN, GHCR_TOKEN)" >&2; exit 2 ;;
  esac
}

# new_token_link NAME: GitHub's "new classic token" form, scopes ticked.
new_token_link() {
  echo "https://github.com/settings/tokens/new?scopes=$(scopes_of "$1")&description=$1%20for%20gh%20optivem"
}

case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN*) windows=1 ;;
  *) windows=0 ;;
esac

# current NAME: the stored value. On Windows the user variable in the
# registry, which is newer than this shell's copy after a setx; else this
# shell's environment.
current() {
  local v="" out
  if [ "$windows" = 1 ]; then
    # MSYS2_ARG_CONV_EXCL: else Git Bash rewrites /v into a path and reg fails.
    if out=$(MSYS2_ARG_CONV_EXCL='*' reg query 'HKCU\Environment' 2>&1); then
      v=$(printf '%s\n' "$out" | tr -d '\r' | sed -n "s/^ *$1  *REG_[A-Z_]*  *//p")
    else
      echo "❌ could not read the user environment variables from the registry (reg query HKCU\\Environment): $out" >&2
      exit 1
    fi
  fi
  [ -z "$v" ] && v=${!1:-}
  printf '%s' "$v"
}

# probe VALUE: asks GitHub about the token. Sets code, granted (scopes) and
# expires (the expiry, empty when none).
probe() {
  local headers
  # The header goes in on stdin, so the token is never in curl's arguments.
  headers=$(printf 'Authorization: token %s\n' "$1" | curl -sS -o /dev/null -D - -w '%{http_code}' -H @- \
    -H 'User-Agent: set-gh-optivem-tokens' https://api.github.com/user) \
    || { echo "❌ could not reach GitHub (api.github.com) to check the tokens; check your network and run this again." >&2; exit 1; }
  headers=$(printf '%s' "$headers" | tr -d '\r')
  code=${headers##*$'\n'}
  granted=$(printf '%s\n' "$headers" | sed -n 's/^[Xx]-[Oo][Aa]uth-[Ss]copes: *//p')
  expires=$(printf '%s\n' "$headers" | sed -n 's/^[Gg]ithub-[Aa]uthentication-[Tt]oken-[Ee]xpiration: *//p')
}

# missing_scopes NAME: the needed scopes GitHub did not report as granted.
missing_scopes() {
  local s miss=()
  IFS=',' read -r -a need <<< "$(scopes_of "$1")"
  for s in "${need[@]}"; do
    # repo implies its sub-scopes; write:packages implies read:packages.
    case ",${granted// /}," in
      *",$s,"*) ;;
      *) [ "$s" = read:packages ] && [[ ",${granted// /}," == *",write:packages,"* ]] || miss+=("$s") ;;
    esac
  done
  echo "${miss[*]:-}"
}

# days_left EXPIRY: whole days until the expiry, empty when it can't be read.
days_left() {
  local then now
  then=$(date -d "$1" +%s 2> /dev/null) || { echo ""; return; }
  now=$(date +%s)
  echo $(((then - now) / 86400))
}

# status NAME VALUE: prints one line and returns 0 when the token is fine, 3 when
# it is valid but expires soon (a warning only), 1 when it can't be used.
status() {
  local name=$1 value=$2 miss left
  if [ -z "$value" ]; then
    echo "  ❌ $name: not found on this computer"
    return 1
  fi
  probe "$value"
  if [ "$code" = 401 ]; then
    echo "  ❌ $name: the value stored on this computer is not valid (GitHub says 401); the token itself may still be"
    return 1
  fi
  if [ "$code" != 200 ]; then
    echo "❌ $name: GitHub answered HTTP $code, so its state is unknown; run this again later." >&2
    exit 1
  fi
  miss=$(missing_scopes "$name")
  if [ -n "$miss" ]; then
    echo "  ❌ $name: valid but missing the scope(s): $miss (it has: ${granted:-none})"
    return 1
  fi
  if [ -z "$expires" ]; then
    echo "  ✅ $name: valid, never expires"
    return 0
  fi
  left=$(days_left "$expires")
  if [ -n "$left" ] && [ "$left" -lt "$WARN_DAYS" ]; then
    echo "  ⚠️  $name: valid, but expires in $left day(s) ($expires)"
    return 3
  fi
  echo "  ✅ $name: valid until $expires${left:+ ($left days)}"
  return 0
}

# how_to_renew NAME: what to do about the token, by its state: rejected, not
# good enough (expiring, missing a scope), or not found.
how_to_renew() {
  local value miss=""
  value=$(current "$1")
  if [ -z "$value" ]; then
    echo "$1 was not found on this computer. Make a new one, the scopes are ticked for you:"
    echo "  $(new_token_link "$1")"
    return
  fi
  probe "$value"
  [ "$code" = 200 ] && miss=$(missing_scopes "$1")
  if [ "$code" = 401 ]; then
    echo "$1: this computer has an old value. The token itself may still be valid:"
    echo "  1. Have its current value (another computer, password manager)? Paste that. No need to regenerate."
    echo "  2. Don't have it, or $TOKENS_URL shows it as expired? Click $1 there -> Regenerate token."
  else
    echo "$1 exists: regenerate it (keeps its name and scopes):"
    echo "  $TOKENS_URL -> click $1 -> Regenerate token"
    [ -n "$miss" ] && echo "  First tick the missing scope(s) there and click Update token: $miss"
  fi
  echo "  ⚠️  Regenerating stops the old value everywhere: update your other computers and any GitHub Actions secrets that use it."
}

# store NAME VALUE: persist the variable for new shells.
store() {
  if [ "$windows" = 1 ]; then
    setx "$1" "$2" > /dev/null || { echo "❌ setx $1 failed; nothing more was set." >&2; exit 1; }
  else
    local rc="$HOME/.bashrc" tmp
    touch "$rc"
    tmp=$(mktemp)
    grep -v "^export $1=" "$rc" > "$tmp" || true # grep exits 1 when no line is left; that is fine here
    printf 'export %s=%q\n' "$1" "$2" >> "$tmp"
    cat "$tmp" > "$rc" && rm -f "$tmp"
  fi
}

echo "Checking the gh optivem tokens with GitHub:"
todo=()
for name in "${names[@]}"; do
  scopes_of "$name" > /dev/null
  value=$(current "$name")
  if [ -n "$value" ] && [ "$value" != "${!name:-}" ]; then
    echo "  ℹ️  $name: this terminal has an older copy than the saved value; checking the saved one. Restart VS Code and your terminals."
    export "$name=$value" # so the verify at the end uses it too
  fi
  if ! status "$name" "$value" || [ "$ask_all" = 1 ]; then
    todo+=("$name")
  fi
done

if [ ${#todo[@]} -eq 0 ]; then
  echo
  echo "All tokens are valid. Nothing to do."
  exit 0
fi

if [ "$check_only" = 1 ]; then
  echo
  echo "To renew: run ./scripts/set-gh-optivem-tokens.sh (without --check), or:"
  for name in "${todo[@]}"; do how_to_renew "$name"; done
  exit 1
fi

changed=()
for name in "${todo[@]}"; do
  echo
  how_to_renew "$name"
  read -r -s -p "Paste the $name value, or press Enter to skip it: " value
  echo
  value=$(printf '%s' "$value" | tr -d '[:space:]')
  if [ -z "$value" ]; then
    echo "  $name skipped."
    continue
  fi
  case "$value" in
    ghp_* | github_pat_*) ;;
    *) echo "❌ $name does not look like a GitHub token (it should start with ghp_ or github_pat_); it was not saved." >&2; exit 1 ;;
  esac
  rc=0
  status "$name" "$value" || rc=$?
  if [ "$rc" != 0 ] && [ "$rc" != 3 ]; then # 3: expires soon, still valid, so saved
    echo "❌ the new $name is not good enough (see above); it was not saved. Make another and run this again." >&2
    exit 1
  fi
  store "$name" "$value"
  export "$name=$value"
  echo "  ✅ $name saved."
  changed+=("$name")
done

if [ ${#changed[@]} -eq 0 ]; then
  echo
  echo "Nothing changed."
  exit 1
fi

echo
echo "Saved: ${changed[*]}. Restart VS Code and your terminals so they see the new values."
echo
echo "gh optivem environment verify:"
gh optivem environment verify
