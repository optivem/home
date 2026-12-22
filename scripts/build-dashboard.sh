#!/usr/bin/env bash
# Build the workspace dashboard into site/index.html (optivem/home#46).
# The dashboard workflow runs it on GitHub every hour and publishes site/ to Cloudflare Pages
# (optivem/home#135); it also runs locally:
#   bash scripts/build-dashboard.sh [<repo>...]     (uses your gh login when GH_TOKEN is unset)
# <repo>: only these scope.json repos (e.g. greeter, for a quick test); default: all of scope.json.
#   bash scripts/build-dashboard.sh --from <data.json | URL>     (optivem/home#112)
# Re-renders site/index.html from saved data (a build's site/data.json, or the published
# https://workspace.optivem.com/data.json) with no repo reads, no plugin clone and no App token: to try a new look in
# seconds. It still needs GitHub to install gh-optivem (below), so it needs GH_TOKEN or a gh login.
# Each build saves the data it rendered as site/data.json, published next to the page, as are calls.log and checks.json
# (each check's state: the next build reads it to notify pipelines that have just turned red).
#
# Only what is specific to home lives here: the tracking repo, the plugin settings and the output folder. The page
# reads every active pipeline of each repo. `gh optivem dashboard` (optivem/gh-optivem) reads the repos and renders the
# page (optivem/home#276); the plugin's dashboard-setup.sh (optivem/claude-skills) first fetches missing tools and
# clones the scope.json repos side by side.
#
# Token (optivem/home#82): the build runs on its own API limit, a GitHub App's, not the owner's account.
# Set DASHBOARD_APP_ID (the App id) and the App's private key (PEM) in DASHBOARD_APP_KEY, or, when only
# GH_TOKEN is passed in, in GH_TOKEN. The script
# mints an installation token from them (a JWT, then POST /app/installations/<id>/access_tokens). The App is
# installed on the org with Contents, Issues, Pull requests and Actions for the scope.json repos
# (home also holds the implement runs, homeRepo) and claude-skills; no Project boards are read.
# The App holds Actions write too, used only by the dashboard-cron Worker to dispatch the workflow; the
# build asks for read-only permissions (contents, issues, pull_requests, actions, metadata) in its token request.
# On GitHub the key is the repo secret DASHBOARD_APP_KEY (optivem/home#97) and the dashboard workflow sets the
# App id. Without DASHBOARD_APP_ID, GH_TOKEN is used as is.
# PLUGIN_REF picks the optivem/claude-skills branch or tag of the plugin scripts (default: main).
# GH_OPTIVEM_VERSION picks the gh-optivem release (e.g. v1.15.2; default: the latest). Every build installs it into a
# throwaway folder, so a local run uses the same version as the hosted one and never touches your installed gh-optivem.
#
# Fails (exit 1, nothing in site/) when a tool, the plugin, a clone or any repo read fails:
# the workflow then skips the publish and the last good page stays live, so a half page is never published.
set -euo pipefail

die() { echo "build-dashboard: $*" >&2; exit 1; }

from=""
if [ "${1:-}" = "--from" ]; then
  [ -n "${2:-}" ] && [ "$#" -eq 2 ] || die "usage: build-dashboard.sh --from <data.json | URL>"
  from="$2"
fi

b64url() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }

# Mint an installation token from the App id and private key; any failure stops the build.
mint_app_token() {
  local key="$1" keyfile now header payload sig jwt resp id tok
  command -v openssl >/dev/null || die "openssl is needed to sign the App JWT"
  command -v curl >/dev/null || die "curl is needed to mint the App installation token"
  case "$key" in *'\n'*) key="$(printf '%b' "$key")" ;; esac   # a key stored with literal \n
  if [[ "$key" != *$'\n'* ]]; then   # a key whose line breaks turned into spaces (e.g. pasted into a one-line variable)
    key="$(printf '%s' "$key" | sed -E 's/(-----BEGIN [A-Z ]+-----) */\1\n/; s/ *(-----END [A-Z ]+-----)/\n\1/' \
      | awk 'NR==2 { gsub(/ +/, "\n") } 1')"
  fi
  now="$(date +%s)"
  header="$(printf '{"alg":"RS256","typ":"JWT"}' | b64url)"
  payload="$(printf '{"iat":%s,"exp":%s,"iss":"%s"}' "$((now - 60))" "$((now + 540))" "$DASHBOARD_APP_ID" | b64url)"
  keyfile="$(mktemp)"; (umask 077; printf '%s\n' "$key" > "$keyfile")
  sig="$(printf '%s.%s' "$header" "$payload" | openssl dgst -sha256 -sign "$keyfile" -binary | b64url)" \
    || { rm -f "$keyfile"; die "could not sign the App JWT (is DASHBOARD_APP_KEY the App's PEM private key?)"; }
  rm -f "$keyfile"
  jwt="$header.$payload.$sig"
  resp="$(curl -fsS -H "Authorization: Bearer $jwt" -H "Accept: application/vnd.github+json" \
    "https://api.github.com/repos/$tracking_repo/installation")" \
    || die "could not find the App installation on $tracking_repo (is the App $DASHBOARD_APP_ID installed on the org?)"
  id="$(sed -nE 's/^ *"id": *([0-9]+),.*/\1/p' <<<"$resp" | head -1)"
  [ -n "$id" ] || die "the installation lookup returned no id"
  resp="$(curl -fsS -X POST -H "Authorization: Bearer $jwt" -H "Accept: application/vnd.github+json" \
    -H "Content-Type: application/json" -d '{"permissions":{"contents":"read","issues":"read","pull_requests":"read","actions":"read","metadata":"read"}}' \
    "https://api.github.com/app/installations/$id/access_tokens")" \
    || die "could not create the installation token (installation $id)"
  tok="$(sed -nE 's/.*"token": *"([^"]+)".*/\1/p' <<<"$resp" | head -1)"
  [ -n "$tok" ] || die "the access_tokens response held no token"
  printf '%s' "$tok"
}

tracking_repo="optivem/home"

if [ -n "${DASHBOARD_APP_ID:-}" ] && [ -z "$from" ]; then
  app_key="${DASHBOARD_APP_KEY:-${GH_TOKEN:-}}"
  [ -n "$app_key" ] || die "DASHBOARD_APP_ID is set but neither DASHBOARD_APP_KEY nor GH_TOKEN holds the private key"
  GH_TOKEN="$(mint_app_token "$app_key")"
  unset app_key DASHBOARD_APP_KEY
  echo "build-dashboard: minted an installation token for App $DASHBOARD_APP_ID"
fi

# Locally, your own gh login is the token; on GitHub (CI) GH_TOKEN must be set.
if [ -z "${GH_TOKEN:-}" ]; then
  # Names only, never values: shows which variables the host passed in (e.g. a secret saved under another name).
  echo "build-dashboard: GH_TOKEN is empty; variables with TOKEN in the name: $(env | cut -d= -f1 | grep -i token | sort | tr '\n' ' ')" >&2
  GH_TOKEN="$(gh auth token 2>/dev/null)" || die "GH_TOKEN is not set and gh is not logged in (locally: gh auth login; GitHub: set the DASHBOARD_APP_KEY secret)"
  [ -n "$GH_TOKEN" ] || die "GH_TOKEN is not set and gh auth token printed nothing (run: gh auth login)"
fi
export GH_TOKEN

repo_root="$(git rev-parse --show-toplevel)"
out_dir="$repo_root/site"
plugin_ref="${PLUGIN_REF:-main}"

ws="$(mktemp -d)"
trap 'rm -rf "$ws"' EXIT
mkdir -p "$ws/src" "$ws/out" "$ws/home/.claude"

# gh-optivem in a throwaway data folder (gh keeps its extensions there), never the one installed on this computer.
# LOCALAPPDATA too: on Windows, gh installs into XDG_DATA_HOME but also deletes the copy it finds under LOCALAPPDATA.
install_gh_optivem() {
  local pin=()
  [ -z "${GH_OPTIVEM_VERSION:-}" ] || pin=(--pin "$GH_OPTIVEM_VERSION")
  export XDG_DATA_HOME="$ws/data" LOCALAPPDATA="$ws/data"
  mkdir -p "$XDG_DATA_HOME"
  gh extension install optivem/gh-optivem ${pin[@]+"${pin[@]}"} >&2 \
    || die "could not install gh-optivem ${GH_OPTIVEM_VERSION:-(latest release)}"
  gh optivem dashboard --help >/dev/null \
    || die "the installed gh-optivem has no dashboard command (it needs v1.15.2 or newer)"
  echo "build-dashboard: $(gh optivem --version | head -1)"
}

# Runs `gh optivem dashboard` with the throwaway home folder, so it never reads this computer's ~/.claude settings
# (USERPROFILE is the home folder on Windows).
dashboard() { HOME="$ws/home" USERPROFILE="$ws/home" gh optivem dashboard "$@"; }

if [ -n "$from" ]; then
  # Re-render from saved data: no scope, no plugin or repo clone, no repo read (gh optivem dashboard --from).
  case "$from" in
    http://*|https://*) curl -fsS --max-time 60 -o "$ws/data.json" "$from" || die "could not download $from" ;;
    *) [ -f "$from" ] || die "$from is not a file"; cp "$from" "$ws/data.json" ;;
  esac
  command -v gh >/dev/null || die "gh is needed to render the page (https://cli.github.com)"
  install_gh_optivem
  dashboard --from "$ws/data.json" -o "$ws/out/index.html" || die "gh optivem dashboard --from failed"
  rm -rf "$out_dir" && mkdir -p "$out_dir"   # no calls.log of another build stays next to the page
  cp "$ws/out/index.html" "$out_dir/index.html"
  cp "$ws/data.json" "$out_dir/data.json"
  echo "build-dashboard: re-rendered site/index.html from $from"
  exit 0
fi

# The plugin scripts, with git only (gh may not be installed yet: dashboard-setup.sh fetches it).
auth="$(printf 'x-access-token:%s' "$GH_TOKEN" | base64 | tr -d '\n')"
git -c "http.https://github.com/.extraheader=AUTHORIZATION: basic $auth" \
  clone --depth 1 --branch "$plugin_ref" --quiet "https://github.com/optivem/claude-skills" "$ws/plugin" \
  || die "could not get the plugin scripts (optivem/claude-skills $plugin_ref)"
echo "build-dashboard: plugin $(sed -nE 's/^ *"version": *"([^"]*)".*/\1/p' "$ws/plugin/.claude-plugin/plugin.json" | head -1) at $(git -C "$ws/plugin" rev-parse --short HEAD)"

# The plugin names each repo after its origin remote. A local clone may have no github.com origin (a fork, another
# remote name), so a copy named home gets it, the same on every host.
cp -R "$repo_root" "$ws/src/home"
if git -C "$ws/src/home" remote get-url origin >/dev/null 2>&1; then
  git -C "$ws/src/home" remote set-url origin "https://github.com/$tracking_repo"
else
  git -C "$ws/src/home" remote add origin "https://github.com/$tracking_repo"
fi || die "could not set the origin remote of the home copy to $tracking_repo"

scope=()
for r in "$@"; do scope+=(--repo "$r"); done
setup="$(bash "$ws/plugin/scripts/dashboard-setup.sh" --into "$ws/ws" -C "$ws/src/home" ${scope[@]+"${scope[@]}"})" \
  || die "dashboard-setup.sh failed"
bin="$(sed -n 's/^bin //p' <<<"$setup")"
home="$(sed -n 's/^home //p' <<<"$setup")"
[ -n "$bin" ] && [ -n "$home" ] || die "dashboard-setup.sh printed no workspace"
export PATH="$bin:$PATH"
install_gh_optivem

# The user-level plugin settings, in a throwaway HOME so a local run never touches ~/.claude:
# the tracking repo of implement runs.
printf '{ "homeRepo": "%s" }\n' "$tracking_repo" > "$ws/home/.claude/optivem.json"

# The command exits 3 when the page has read errors (one line each on stderr): a published page must be whole.
rc=0
cd "$home"   # its scope.json and settings are the ones the command reads
dashboard ${scope[@]+"${scope[@]}"} -o "$ws/out/index.html" --json \
  --generated "$(date -u '+%Y-%m-%d %H:%M UTC')" || rc=$?
[ "$rc" -ne 3 ] || die "the dashboard has read errors (above); nothing was published (check the App's access)"
[ "$rc" -eq 0 ] || die "gh optivem dashboard failed (exit $rc)"

rm -rf "$out_dir" && mkdir -p "$out_dir"
cp "$ws/out/index.html" "$out_dir/index.html"
# data.json: the data this page was rendered from, published next to it so a restyle can start from it
# (build-dashboard.sh --from, optivem/home#112).
cp "$ws/out/index.html.json" "$out_dir/data.json" || die "gh optivem dashboard wrote no data file next to the page"
# calls.log: every GitHub call of this build, linked from the page's footer (optivem/claude-skills#676).
cp "$ws/out/calls.log" "$out_dir/calls.log" || die "gh optivem dashboard wrote no calls.log next to the page"
# checks.json: the next build reads the published copy to see which checks have just turned red.
cp "$ws/out/checks.json" "$out_dir/checks.json" || die "gh optivem dashboard wrote no checks.json next to the page"
echo "build-dashboard: no read errors; wrote site/index.html, site/data.json, site/checks.json and site/calls.log ($(grep -c "$(printf '\t')" "$out_dir/calls.log") calls)"
