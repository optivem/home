#!/usr/bin/env bash
# Set the GitHub tokens gh optivem reads as user environment variables.
#
# Asks for each token without echoing it or keeping it in the shell history,
# checks it with GitHub, stores it (Windows: a user environment variable via
# setx; macOS/Linux: an export line in ~/.bashrc), and runs
# `gh optivem environment verify` at the end.
#
# Make each token first at https://github.com/settings/tokens
# (Generate new token (classic)), with these scopes (docs/setup.md of
# optivem/gh-optivem):
#
#   WORKFLOW_TOKEN  repo, workflow
#   REPO_TOKEN      repo
#   GHCR_TOKEN      write:packages, read:packages, delete:packages
#
# Press Enter on a token to keep its current value. Restart VS Code and your
# terminals afterwards so they see the new values.
#
# Usage:
#   ./scripts/set-gh-optivem-tokens.sh                 # all three
#   ./scripts/set-gh-optivem-tokens.sh GHCR_TOKEN      # only the ones named
set -euo pipefail

names=("$@")
[ ${#names[@]} -eq 0 ] && names=(WORKFLOW_TOKEN REPO_TOKEN GHCR_TOKEN)

scopes_of() {
  case "$1" in
    WORKFLOW_TOKEN) echo "repo, workflow" ;;
    REPO_TOKEN) echo "repo" ;;
    GHCR_TOKEN) echo "write:packages, read:packages, delete:packages" ;;
    *) echo "see docs/setup.md of optivem/gh-optivem" ;;
  esac
}

case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN*) windows=1 ;;
  *) windows=0 ;;
esac

# store NAME VALUE: persist the variable for new shells.
store() {
  if [ "$windows" = 1 ]; then
    setx "$1" "$2" > /dev/null || { echo "❌ setx $1 failed; nothing more was set." >&2; exit 1; }
  else
    local rc="$HOME/.bashrc" tmp
    touch "$rc"
    tmp=$(mktemp)
    grep -v "^export $1=" "$rc" > "$tmp" || true # grep exits 1 when every line matched or the file is empty
    printf 'export %s=%q\n' "$1" "$2" >> "$tmp"
    cat "$tmp" > "$rc" && rm -f "$tmp"
  fi
}

changed=()
for name in "${names[@]}"; do
  read -r -s -p "$name (scopes: $(scopes_of "$name")) - paste the new token, or Enter to keep the current one: " value
  echo
  value=$(printf '%s' "$value" | tr -d '[:space:]')
  if [ -z "$value" ]; then
    echo "  $name kept."
    continue
  fi
  case "$value" in
    ghp_* | github_pat_*) ;;
    *) echo "❌ $name does not look like a GitHub token (it should start with ghp_ or github_pat_); nothing more was set." >&2; exit 1 ;;
  esac
  # Check it with GitHub before storing it: a rejected token is never saved.
  # The header is read from stdin, so the token is not in curl's arguments.
  headers=$(printf 'Authorization: token %s\n' "$value" | curl -sS -o /dev/null -D - -w '%{http_code}' -H @- \
    -H 'User-Agent: set-gh-optivem-tokens' https://api.github.com/user) \
    || { echo "❌ could not reach GitHub to check $name; nothing more was set." >&2; exit 1; }
  code=${headers##*$'\n'}
  if [ "$code" != 200 ]; then
    echo "❌ GitHub rejected $name (HTTP $code); it was not saved. Make a new token and run this again." >&2
    exit 1
  fi
  granted=$(printf '%s\n' "$headers" | tr -d '\r' | sed -n 's/^[Xx]-[Oo][Aa]uth-[Ss]copes: *//p')
  store "$name" "$value"
  export "$name=$value"
  echo "  ✅ $name saved (GitHub accepts it; scopes: ${granted:-none reported})."
  changed+=("$name")
done

if [ ${#changed[@]} -eq 0 ]; then
  echo "Nothing changed."
  exit 0
fi

echo
echo "Saved: ${changed[*]}. Restart VS Code and your terminals so they see the new values."
echo
echo "gh optivem environment verify:"
gh optivem environment verify
