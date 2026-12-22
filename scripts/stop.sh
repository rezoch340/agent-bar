#!/usr/bin/env bash
set -euo pipefail
pkill -x AgentBar 2>/dev/null && echo "Stopped AgentBar.app" || echo "AgentBar.app is not running"
