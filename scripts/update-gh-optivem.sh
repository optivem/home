#!/usr/bin/env bash
set -euo pipefail

# Updates gh-optivem (`gh optivem`) to the latest release: installs it when missing, upgrades it when old, and
# reinstalls it when the installed copy is damaged or the upgrade fails.
#
# It changes nothing while gh-optivem is running. Windows can't delete a running .exe, so an upgrade or remove can then
# stop halfway: manifest.yml is gone, the .exe stays, and every later `gh extension upgrade optivem` fails with
# "unable to retrieve latest version".
#
# Usage: bash scripts/update-gh-optivem.sh

REPO=optivem/gh-optivem

die() { echo "❌ $*" >&2; exit 1; }

# The folder gh keeps its extensions in
extensions_dir() {
  if [[ -n "${XDG_DATA_HOME:-}" ]]; then echo "$XDG_DATA_HOME/gh/extensions"
  elif [[ -n "${LOCALAPPDATA:-}" ]]; then echo "$LOCALAPPDATA/GitHub CLI/extensions"
  else echo "$HOME/.local/share/gh/extensions"
  fi
}

# Stops when a gh-optivem process is running, or when that can't be checked
require_not_running() {
  local out rc=0
  if command -v tasklist > /dev/null 2>&1; then
    out=$(MSYS_NO_PATHCONV=1 tasklist /FI "IMAGENAME eq gh-optivem.exe" /NH 2>&1) || die "Could not check for a running gh-optivem: $out"
    grep -qi '^gh-optivem' <<< "$out" || return 0
  else
    out=$(pgrep -fl 'extensions/gh-optivem/gh-optivem' 2>&1) || rc=$?
    if (( rc == 1 )); then return 0; fi   # pgrep: 1 = no match, above 1 = error
    (( rc == 0 )) || die "Could not check for a running gh-optivem: $out"
  fi
  echo "$out" >&2
  die "gh-optivem is running (another terminal or Claude session). Wait for it to finish, then run this again."
}

installed_version() { sed -n 's/^tag: *//p' "$EXT/manifest.yml" | tr -d '\r'; }

reinstall() {
  require_not_running
  if [[ -e "$EXT" ]]; then
    gh extension remove optivem || die "Could not remove the old copy in $EXT. 'Access is denied' means gh-optivem is in use."
  fi
  gh extension install "$REPO" || die "Could not install $REPO, so gh-optivem is not installed now. Run this again."
}

command -v gh > /dev/null 2>&1 || die "The gh CLI is not installed: https://cli.github.com"
EXT="$(extensions_dir)/gh-optivem"

# A link to a local clone (gh-optivem's scripts/install.sh) is a file or symlink, not a folder
if [[ -L "$EXT" || -f "$EXT" ]]; then
  die "gh-optivem is linked to a local clone, so it was left alone. To use releases: gh extension remove optivem, then run this again."
fi

latest=$(gh release view -R "$REPO" --json tagName --jq .tagName) || die "Could not read the latest release of $REPO (see gh's error above)."

if [[ ! -d "$EXT" ]]; then
  echo "gh-optivem is not installed: installing $latest..."
  reinstall
elif [[ ! -f "$EXT/manifest.yml" ]]; then
  echo "The installed gh-optivem is damaged (no manifest.yml): reinstalling $latest..."
  reinstall
elif [[ "$(installed_version)" == "$latest" ]]; then
  echo "✅ gh-optivem is up to date ($latest)"
  exit 0
else
  echo "Upgrading gh-optivem $(installed_version) -> $latest..."
  require_not_running
  if ! gh extension upgrade optivem; then
    echo "The upgrade failed: reinstalling..."
    reinstall
  fi
fi

[[ -f "$EXT/manifest.yml" ]] || die "gh-optivem has no manifest.yml after the update: $EXT"
now=$(installed_version)
[[ "$now" == "$latest" ]] || die "gh-optivem is at '$now' after the update, expected $latest."
echo "✅ gh-optivem is now $now"
