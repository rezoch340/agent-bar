#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
if [[ ! -d "/Applications/AgentBar.app" ]]; then
  "$ROOT/scripts/bundle-app.sh"
fi
open "/Applications/AgentBar.app"
echo "Launched /Applications/AgentBar.app (check macOS menu bar)"
