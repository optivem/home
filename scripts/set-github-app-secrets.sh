#!/usr/bin/env bash
set -euo pipefail

# Stores a GitHub App's credentials as repository secrets: <PREFIX>_APP_ID and <PREFIX>_APP_PRIVATE_KEY, for both
# GitHub Actions and Dependabot, in each repo given. Then deletes the private key file, so it is kept nowhere but in
# the secrets. The key is read from the file by gh and never printed.
#
# Usage: bash scripts/set-github-app-secrets.sh --app-id <id> --prefix <PREFIX> --pem <path> [--keep-pem] <owner/repo>...
#   --app-id    the App ID from the app's settings page
#   --prefix    the secret name prefix, e.g. DEPENDABOT gives DEPENDABOT_APP_ID and DEPENDABOT_APP_PRIVATE_KEY
#   --pem       the private key file the app's page downloaded ("Generate a private key")
#   --keep-pem  don't delete the key file afterwards
#
# Example (optivem/shop#529):
#   bash scripts/set-github-app-secrets.sh --app-id 6343380 --prefix DEPENDABOT \
#     --pem ~/Downloads/optivem-dependabot.2026-12-22.private-key.pem optivem/shop

die() { echo "❌ $*" >&2; exit 1; }

app_id="" prefix="" pem="" keep_pem=false repos=()
while [ $# -gt 0 ]; do
  case "$1" in
    --app-id|--prefix|--pem) [ $# -ge 2 ] || die "$1 needs a value (see --help)" ;;
  esac
  case "$1" in
    --app-id) app_id="${2:-}"; shift 2 ;;
    --prefix) prefix="${2:-}"; shift 2 ;;
    --pem) pem="${2:-}"; shift 2 ;;
    --keep-pem) keep_pem=true; shift ;;
    -h|--help) sed -n '4,17p' "$0"; exit 0 ;;
    -*) die "unknown option $1 (see --help)" ;;
    *) repos+=("$1"); shift ;;
  esac
done

[[ "$app_id" =~ ^[0-9]+$ ]] || die "--app-id must be the numeric App ID (got '$app_id')"
[[ "$prefix" =~ ^[A-Z][A-Z0-9_]*$ ]] || die "--prefix must be upper case letters, digits and _ (got '$prefix')"
[ -n "$pem" ] || die "--pem <path> is required"
[ -f "$pem" ] || die "no file at $pem"
grep -q "BEGIN RSA PRIVATE KEY" "$pem" || die "$pem is not a GitHub App private key (no BEGIN RSA PRIVATE KEY line)"
[ ${#repos[@]} -gt 0 ] || die "name at least one <owner/repo>"
command -v gh >/dev/null || die "gh is not installed"

for repo in "${repos[@]}"; do
  for app in actions dependabot; do
    gh secret set "${prefix}_APP_ID" -R "$repo" --app "$app" --body "$app_id" || die "setting ${prefix}_APP_ID ($app) in $repo failed"
    gh secret set "${prefix}_APP_PRIVATE_KEY" -R "$repo" --app "$app" < "$pem" || die "setting ${prefix}_APP_PRIVATE_KEY ($app) in $repo failed"
  done
done

if [ "$keep_pem" = false ]; then
  rm -f -- "$pem"
  echo "✅ ${prefix}_APP_ID and ${prefix}_APP_PRIVATE_KEY set in ${repos[*]} (actions and dependabot); $pem deleted"
else
  echo "✅ ${prefix}_APP_ID and ${prefix}_APP_PRIVATE_KEY set in ${repos[*]} (actions and dependabot); $pem kept"
fi
