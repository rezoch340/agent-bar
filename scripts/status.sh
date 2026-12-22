#!/usr/bin/env bash
set -euo pipefail
if pgrep -x AgentBar >/dev/null 2>&1; then
  echo "AgentBar.app: RUNNING (PID $(pgrep -x AgentBar | tr '\n' ' '))"
else
  echo "AgentBar.app: STOPPED"
fi
ls -l /dev/cu.usbmodem* 2>/dev/null || echo "USB display serial port not detected"
