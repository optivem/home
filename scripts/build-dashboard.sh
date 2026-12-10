#!/usr/bin/env bash
# Build the workspace dashboard into site/index.html (optivem/home#46).
# Cloudflare Pages runs this as the build command (output directory: site); the dashboard-build-check
# workflow runs it on GitHub to catch a broken build; it also runs locally:
#   bash scripts/build-dashboard.sh [<repo>...]     (uses your gh login when GH_TOKEN is unset)
# <repo>: only these scope.json repos (e.g. greeter, for a quick test); default: all of scope.json.
#
# Only what is specific to home lives here: the tracking repo, the plugin settings and the output folder. Which
# workflows the page reads per repo is home's `dashboard.readList` setting (.claude/optivem.json), read from the
# home copy below: it keeps a build at about 80 GitHub calls.
# The general steps come from the plugin (optivem/claude-skills): dashboard-setup.sh fetches missing tools and
# clones the scope.json repos side by side, dashboard.sh reads them and renders the page.
#
# Needs GH_TOKEN: a token that reads every scope.json repo (home also holds the implement runs, homeRepo);
# no Project boards are read. On GitHub that is the repo secret READ_REPO_TOKEN (fine-grained, read-only),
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
tracking_repo="optivem/home"

ws="$(mktemp -d)"
trap 'rm -rf "$ws"' EXIT
mkdir -p "$ws/src" "$ws/out" "$ws/home/.claude"

# The plugin scripts, with git only (gh may not be installed yet: dashboard-setup.sh fetches it).
auth="$(printf 'x-access-token:%s' "$GH_TOKEN" | base64 | tr -d '\n')"
git -c "http.https://github.com/.extraheader=AUTHORIZATION: basic $auth" \
  clone --depth 1 --branch "$plugin_ref" --quiet "https://github.com/optivem/claude-skills" "$ws/plugin" \
  || die "could not get the plugin scripts (optivem/claude-skills $plugin_ref)"
echo "build-dashboard: plugin $(sed -nE 's/^ *"version": *"([^"]*)".*/\1/p' "$ws/plugin/.claude-plugin/plugin.json" | head -1) at $(git -C "$ws/plugin" rev-parse --short HEAD)"

# The plugin names each repo after its origin remote. Cloudflare's checkout has no github.com origin
# (the repo was named "-" and its issues could not be read), so a copy named home gets it, the same on every host.
cp -R "$repo_root" "$ws/src/home"
if git -C "$ws/src/home" remote get-url origin >/dev/null 2>&1; then
  git -C "$ws/src/home" remote set-url origin "https://github.com/$tracking_repo"
else
  git -C "$ws/src/home" remote add origin "https://github.com/$tracking_repo"
fi || die "could not set the origin remote of the home copy to $tracking_repo"

scope=()
for r in "$@"; do scope+=(--repo "$r"); done
setup="$(bash "$ws/plugin/scripts/dashboard-setup.sh" --into "$ws/ws" -C "$ws/src/home" "${scope[@]}")" \
  || die "dashboard-setup.sh failed"
bin="$(sed -n 's/^bin //p' <<<"$setup")"
home="$(sed -n 's/^home //p' <<<"$setup")"
[ -n "$bin" ] && [ -n "$home" ] || die "dashboard-setup.sh printed no workspace"
export PATH="$bin:$PATH"

# The user-level plugin settings, in a throwaway HOME so a local run never touches ~/.claude:
# the tracking repo of implement runs. actionsStatusCommand stays unset, so the plugin's actions.sh reads the pipelines.
printf '{ "homeRepo": "%s" }\n' "$tracking_repo" > "$ws/home/.claude/optivem.json"

# dashboard.sh exits 3 when the page has read errors (one line each on stderr): a published page must be whole.
rc=0
HOME="$ws/home" bash "$ws/plugin/scripts/dashboard.sh" -C "$home" "${scope[@]}" -o "$ws/out/index.html" \
  --generated "$(date -u '+%Y-%m-%d %H:%M UTC')" || rc=$?
[ "$rc" -ne 3 ] || die "the dashboard has read errors (above); nothing was published (check GH_TOKEN's access)"
[ "$rc" -eq 0 ] || die "dashboard.sh failed (exit $rc)"

rm -rf "$out_dir" && mkdir -p "$out_dir"
cp "$ws/out/index.html" "$out_dir/index.html"
# calls.log: every GitHub call of this build, linked from the page's footer (optivem/claude-skills#676).
cp "$ws/out/calls.log" "$out_dir/calls.log" || die "dashboard.sh wrote no calls.log next to the page"
echo "build-dashboard: no read errors; wrote site/index.html and site/calls.log ($(grep -c "$(printf '\t')" "$out_dir/calls.log") calls)"
