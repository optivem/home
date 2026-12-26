#!/usr/bin/env bash
# This repo's own cloud session setup, drafted by /optivem:setup from its build files (optivem/claude-skills#712).
# The cloud environment's setup script runs it from the repo root through the plugin's scripts/cloud-setup.sh;
# edit and review it like code. The environment's network settings must allow: nodejs.org registry.npmjs.org.
set -euo pipefail

# node
command -v node >/dev/null 2>&1 || { curl -fsSL https://nodejs.org/dist/v22.11.0/node-v22.11.0-linux-x64.tar.xz | tar -xJ -C /usr/local --strip-components=1; }
