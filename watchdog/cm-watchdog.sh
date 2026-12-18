#!/usr/bin/env bash
# Detects Synology ContainerManager going down, attempts an auto-restart,
# and notifies ntfy at every state transition. Runs as root via cron every
# 5 minutes on the NAS. See ../README.md for the full pipeline this feeds.
# A tick must always run to the end: a dead ntfy server, a failing synopkg or an unwritable state
# file may not skip the state save. Under -e, each command that can fail on its own ends in `|| true`.
set -euo pipefail

# NTFY_URL is env-driven with a safe loopback default, never a hardcoded LAN
# address: this script is cloned by anyone who clones the repo, and a
# hardcoded address would silently point their box at Preston's infra (or,
# before this fix, expose it). Real deployments set NTFY_URL either via the
# environment cron already carries, or an untracked `.env` file next to this
# script (see .env.example beside it) -- both approaches keep the
# actual value out of git.
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=/dev/null
if [ -f "$SCRIPT_DIR/.env" ]; then source "$SCRIPT_DIR/.env" || true; fi
NTFY_URL="${NTFY_URL:-http://127.0.0.1:8080/homelab-ops}"
STATE_FILE="/var/services/homes/agent/.cm-watchdog.state"
LOCK_FILE="/var/services/homes/agent/.cm-watchdog.lock"
STILL_DOWN_REMINDER_SECS=1800 # 30 min between repeat "still down" alerts
SYNOPKG=/usr/syno/bin/synopkg
DOCKER=/var/packages/ContainerManager/target/usr/bin/docker

# No lock file, no run.
exec 200>"$LOCK_FILE" || exit 0
flock -n 200 || exit 0 # a previous run is still in flight, skip this tick

# --- state ---
LAST_STATUS="unknown"
INCIDENT_ID=""
LAST_ALERT_TS=0
RESTART_ATTEMPTED=0
# shellcheck source=/dev/null
if [ -f "$STATE_FILE" ]; then source "$STATE_FILE" || true; fi

save_state() {
  cat >"$STATE_FILE" <<EOF
LAST_STATUS="$LAST_STATUS"
INCIDENT_ID="$INCIDENT_ID"
LAST_ALERT_TS=$LAST_ALERT_TS
RESTART_ATTEMPTED=$RESTART_ATTEMPTED
EOF
}

notify() {
  # notify TITLE MESSAGE TAGS [PRIORITY]
  local title="$1" message="$2" tags="$3" priority="${4:-default}"
  curl -sS -m 10 \
    -H "Title: ${title}" \
    -H "Tags: ${tags}" \
    -H "Priority: ${priority}" \
    -d "${message}" \
    "$NTFY_URL" >/dev/null 2>&1 || true
}

notify_incident_detected() {
  # Machine-readable trigger the desktop poller filters on via ?tags=incident-detected.
  local incident_id="$1"
  curl -sS -m 10 \
    -H "Title: ContainerManager incident $incident_id" \
    -H "Tags: incident-detected" \
    -H "Priority: high" \
    -d "{\"event\":\"incident-detected\",\"incident_id\":\"${incident_id}\",\"host\":\"nas\",\"summary\":\"ContainerManager auto-stopped, restart attempted\"}" \
    "$NTFY_URL" >/dev/null 2>&1 || true
}

current_status() {
  # Ground truth is a functional probe, not synopkg's own status wrapper --
  # `synopkg status ContainerManager` has been observed to flap between
  # "stop"/"starting" for its own internal reasons even while dockerd has
  # been running fine, uninterrupted, for hours (containers all healthy).
  # Trusting that field directly caused a false-positive restart trigger
  # during testing. `docker info` actually talking to the daemon is the
  # real signal.
  if "$DOCKER" info >/dev/null 2>&1; then
    echo "running"
  else
    echo "down"
  fi
}

synopkg_detail() {
  "$SYNOPKG" status ContainerManager 2>/dev/null
}

now() { date +%s; }

STATUS="$(current_status)"

if [ "$STATUS" = "running" ]; then
  if [ "$LAST_STATUS" != "running" ] && [ -n "$INCIDENT_ID" ]; then
    notify "✅ ContainerManager restored" \
      "Back up after incident ${INCIDENT_ID}." \
      "white_check_mark"
  fi
  LAST_STATUS="running"
  INCIDENT_ID=""
  RESTART_ATTEMPTED=0
  LAST_ALERT_TS=0
  save_state || true
  exit 0
fi

# STATUS is down/starting/anything-not-running
if [ "$LAST_STATUS" = "running" ] || [ -z "$INCIDENT_ID" ]; then
  # fresh incident
  INCIDENT_ID="$(now)"
  LAST_ALERT_TS="$(now)"
  notify "⚠️ ContainerManager down on NAS" \
    "docker info failed. synopkg says: $(synopkg_detail). Attempting auto-restart (incident ${INCIDENT_ID})." \
    "warning" "high"
  notify_incident_detected "$INCIDENT_ID"
  "$SYNOPKG" start ContainerManager >/dev/null 2>&1 &
  disown || true
  RESTART_ATTEMPTED=1
  LAST_STATUS="$STATUS"
  save_state || true
  exit 0
fi

# ongoing incident, still down — debounced reminder only
ELAPSED=$(($(now) - LAST_ALERT_TS))
if [ "$ELAPSED" -ge "$STILL_DOWN_REMINDER_SECS" ]; then
  notify "❌ ContainerManager still down" \
    "Incident ${INCIDENT_ID} still unresolved (status=${STATUS}). May need manual help." \
    "x" "high"
  LAST_ALERT_TS="$(now)"
fi
LAST_STATUS="$STATUS"
save_state
