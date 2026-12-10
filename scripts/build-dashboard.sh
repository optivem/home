#!/usr/bin/env bash
# Build the workspace dashboard into site/index.html (optivem/home#46).
# Cloudflare Pages runs this as the build command (output directory: site); the dashboard-build-check
# workflow runs it on GitHub to catch a broken build; it also runs locally:
#   bash scripts/build-dashboard.sh [<repo>...]     (uses your gh login when GH_TOKEN is unset)
# <repo>: only these scope.json repos (e.g. greeter, for a quick test); default: all of scope.json.
#
# Needs GH_TOKEN: a token that reads every scope.json repo (home also holds the implement runs, homeRepo);
# no Project boards are read (repoBoard: none below). On GitHub that is the repo secret READ_REPO_TOKEN (fine-grained, read-only),
# the same PAT as the GH_TOKEN variable on Cloudflare.
# PLUGIN_REF picks the optivem/claude-skills branch or tag of the plugin scripts (default: main).
#
# Fails (exit 1, nothing in site/) when a tool, the plugin, a clone or any repo read fails:
# Cloudflare then keeps the last good page live, so a stale or half page is never published.
set -euo pipefail

die() { echo "build-dashboard: $*" >&2; exit 1; }

# Locally, your own gh login is the token; elsewhere (Cloudflare, CI) GH_TOKEN must be set.
if [ -z "${GH_TOKEN:-}" ]; then
  # Names only, never values: shows which variables the build host passed in (e.g. a Cloudflare secret
  # saved under another name, or not passed to builds at all).
  echo "build-dashboard: GH_TOKEN is empty; variables with TOKEN in the name: $(env | cut -d= -f1 | grep -i token | sort | tr '\n' ' ')" >&2
  GH_TOKEN="$(gh auth token 2>/dev/null)" || die "GH_TOKEN is not set and gh is not logged in (locally: gh auth login; Cloudflare Pages: add the secret GH_TOKEN under Settings > Variables and Secrets, Production, then retry the deployment; GitHub: the READ_REPO_TOKEN secret)"
  [ -n "$GH_TOKEN" ] || die "GH_TOKEN is not set and gh auth token printed nothing (run: gh auth login)"
fi
export GH_TOKEN

repo_root="$(git rev-parse --show-toplevel)"
out_dir="$repo_root/site"
plugin_ref="${PLUGIN_REF:-main}"
gh_version="2.106.1"
jq_version="1.7.1"
tracking_repo="optivem/home"

ws="$(mktemp -d)"
trap 'rm -rf "$ws"' EXIT
mkdir -p "$ws/bin" "$ws/root" "$ws/out"
export PATH="$ws/bin:$PATH"

# Tools: the Cloudflare build image may lack gh and jq; fetch pinned Linux builds when missing.
if ! command -v jq >/dev/null; then
  echo "build-dashboard: installing jq $jq_version"
  curl -fsSL -o "$ws/bin/jq" "https://github.com/jqlang/jq/releases/download/jq-$jq_version/jq-linux-amd64" \
    || die "could not download jq $jq_version"
  chmod +x "$ws/bin/jq"
fi
if ! command -v gh >/dev/null; then
  echo "build-dashboard: installing gh $gh_version"
  curl -fsSL "https://github.com/cli/cli/releases/download/v$gh_version/gh_${gh_version}_linux_amd64.tar.gz" \
    | tar -xz -C "$ws" || die "could not download gh $gh_version"
  mv "$ws/gh_${gh_version}_linux_amd64/bin/gh" "$ws/bin/gh"
fi

all="$(jq -r '.repos[]' "$repo_root/scope.json" | tr -d '\r')" || die "could not read scope.json"
if [ $# -gt 0 ]; then
  for r in "$@"; do grep -qx "$r" <<<"$all" || die "$r is not in scope.json"; done
  repos=("$@")
else
  mapfile -t repos <<<"$all"
fi

# The workspace: home and the scope.json repos side by side, as on a developer machine (the plugin's
# workspace.sh finds the repos next to home). The plugin reads only each repo's .claude/ settings and
# origin remote, so the clones are shallow and blob-less.
cp -R "$repo_root" "$ws/root/home"
# The plugin names each repo after its origin remote. Cloudflare's checkout has no github.com origin
# (the repo was named "-" and its issues could not be read), so set it here, the same on every host.
if git -C "$ws/root/home" remote get-url origin >/dev/null 2>&1; then
  git -C "$ws/root/home" remote set-url origin "https://github.com/$tracking_repo"
else
  git -C "$ws/root/home" remote add origin "https://github.com/$tracking_repo"
fi || die "could not set the origin remote of the home copy to $tracking_repo"
for r in "${repos[@]}"; do
  [ "$r" = home ] && continue
  gh repo clone "optivem/$r" "$ws/root/$r" -- --depth 1 --filter=blob:none --quiet \
    || die "could not clone optivem/$r (does GH_TOKEN read it?)"
done
gh repo clone optivem/claude-skills "$ws/plugin" -- --depth 1 --branch "$plugin_ref" --quiet \
  || die "could not get the plugin scripts (optivem/claude-skills $plugin_ref)"
echo "build-dashboard: plugin $(jq -r .version "$ws/plugin/.claude-plugin/plugin.json" | tr -d '\r') at $(git -C "$ws/plugin" rev-parse --short HEAD)"

# The user-level plugin settings the dashboard depends on, in a throwaway HOME so a local run never
# touches ~/.claude: the tracking repo of implement runs, statuses from labels and the review status.
# actionsStatusCommand stays unset, so the plugin's actions.sh reads the pipelines.
mkdir -p "$ws/home/.claude"
printf '{ "homeRepo": "%s", "repoBoard": "none", "statuses": { "inReview": "In Review" } }\n' "$tracking_repo" > "$ws/home/.claude/optivem.json"

# The plugin's dashboard.sh reads the repos in parallel (status.sh) and renders the page: scope.json's
# repos by default, else the named ones.
scope=()
if [ $# -gt 0 ]; then for r in "${repos[@]}"; do scope+=(--repo "$r"); done; fi
HOME="$ws/home" bash "$ws/plugin/scripts/dashboard.sh" -C "$ws/root/home" "${scope[@]}" -o "$ws/out/index.html" --json \
  --generated "$(date -u '+%Y-%m-%d %H:%M UTC')" \
  || die "dashboard.sh failed"

# dashboard.sh writes the page even when a repo can't be read (the error is on the page);
# a published page must be whole, so any read error fails the build.
errors="$(jq -r '(.repos[] | .repo as $r | .errors[] | "\($r): \(.)"), (.runErrors[] | "runs: \(.)")' "$ws/out/index.html.json" | tr -d '\r')" \
  || die "could not read the dashboard data"
if [ -n "$errors" ]; then
  echo "$errors" >&2
  die "the dashboard has read errors (above); nothing was published (check GH_TOKEN's access)"
fi
n="$(jq '.repos | length' "$ws/out/index.html.json" | tr -d '\r')"
[ "$n" -eq "${#repos[@]}" ] || die "the dashboard has $n repos, expected ${#repos[@]}"

rm -rf "$out_dir" && mkdir -p "$out_dir"
cp "$ws/out/index.html" "$out_dir/index.html"
echo "build-dashboard: $n repos read, no errors; wrote site/index.html"
