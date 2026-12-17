#!/usr/bin/env bats
# Behavior tests for watchdog/cm-watchdog.sh. docker, synopkg, curl and flock are fakes; nothing real is touched.
# The script keeps going when a command fails (curl down, state file unwritable), so every path ends the same way.

setup() {
  T="$BATS_TEST_TMPDIR"
  mkdir -p "$T/bin" "$T/run"
  STATE="$T/state"
  # The NAS paths are constants at the top of the script; the test copy points them into the temp folder.
  sed -e "s|^STATE_FILE=.*|STATE_FILE=\"$STATE\"|" \
    -e "s|^LOCK_FILE=.*|LOCK_FILE=\"$T/lock\"|" \
    -e "s|^SYNOPKG=.*|SYNOPKG=\"$T/bin/synopkg\"|" \
    -e "s|^DOCKER=.*|DOCKER=\"$T/bin/docker\"|" \
    "$BATS_TEST_DIRNAME/../watchdog/cm-watchdog.sh" >"$T/run/cm-watchdog.sh"
  [ "$(grep -c "$T" "$T/run/cm-watchdog.sh")" -eq 4 ]
  fake docker 'exit "${FAKE_DOCKER_EXIT:-0}"'
  # Like the real flock, it fails when the file descriptor it is asked to lock is not open.
  fake flock '[ "${FAKE_FLOCK_EXIT:-0}" -eq 0 ] || exit "$FAKE_FLOCK_EXIT"; { true >&"$2"; } 2>/dev/null || exit 1'
  fake synopkg 'echo "$*" >>"$FAKE_LOG_DIR/synopkg.log"; [ "$1" = status ] && echo stop; exit "${FAKE_SYNOPKG_EXIT:-0}"'
  fake curl 'echo "$*" >>"$FAKE_LOG_DIR/curl.log"; exit "${FAKE_CURL_EXIT:-0}"'
  export FAKE_LOG_DIR="$T"
  export PATH="$T/bin:$PATH"
  unset NTFY_URL
}

fake() {
  printf '#!/usr/bin/env bash\n%s\n' "$2" >"$T/bin/$1"
  chmod +x "$T/bin/$1"
}

run_watchdog() {
  run bash "$T/run/cm-watchdog.sh"
}

curl_calls() { wc -l <"$T/curl.log" 2>/dev/null || echo 0; }

wait_for_restart() {
  local i
  for i in $(seq 1 50); do
    grep -q "^start ContainerManager" "$T/synopkg.log" 2>/dev/null && return 0
    sleep 0.1
  done
  return 1
}

write_state() { # STATUS INCIDENT ALERT_TS ATTEMPTED
  printf 'LAST_STATUS="%s"\nINCIDENT_ID="%s"\nLAST_ALERT_TS=%s\nRESTART_ATTEMPTED=%s\n' "$1" "$2" "$3" "$4" >"$STATE"
}

@test "docker up with no state saves running and sends nothing" {
  run_watchdog
  [ "$status" -eq 0 ]
  grep -q '^LAST_STATUS="running"' "$STATE"
  [ ! -e "$T/curl.log" ]
}

@test "docker down starts an incident: two notices, a restart, state saved" {
  export FAKE_DOCKER_EXIT=1
  run_watchdog
  [ "$status" -eq 0 ]
  [ "$(curl_calls)" -eq 2 ]
  grep -q "Title: .*ContainerManager down on NAS" "$T/curl.log"
  grep -q "Tags: incident-detected" "$T/curl.log"
  wait_for_restart
  grep -q '^LAST_STATUS="down"' "$STATE"
  grep -q '^RESTART_ATTEMPTED=1' "$STATE"
  grep -Eq '^INCIDENT_ID="[0-9]+"' "$STATE"
}

@test "a dead ntfy server does not stop the incident from being saved" {
  export FAKE_DOCKER_EXIT=1 FAKE_CURL_EXIT=7
  run_watchdog
  [ "$status" -eq 0 ]
  wait_for_restart
  grep -q '^LAST_STATUS="down"' "$STATE"
  grep -q '^RESTART_ATTEMPTED=1' "$STATE"
}

@test "a failing synopkg does not stop the incident from being saved" {
  export FAKE_DOCKER_EXIT=1 FAKE_SYNOPKG_EXIT=1
  run_watchdog
  [ "$status" -eq 0 ]
  grep -q '^LAST_STATUS="down"' "$STATE"
}

@test "recovery sends the restored notice and clears the incident" {
  write_state down 1700000000 1700000000 1
  run_watchdog
  [ "$status" -eq 0 ]
  grep -q "ContainerManager restored" "$T/curl.log"
  grep -q "incident 1700000000" "$T/curl.log"
  grep -q '^LAST_STATUS="running"' "$STATE"
  grep -q '^INCIDENT_ID=""' "$STATE"
  grep -q '^RESTART_ATTEMPTED=0' "$STATE"
}

@test "recovery still clears the incident when ntfy is down" {
  write_state down 1700000000 1700000000 1
  export FAKE_CURL_EXIT=7
  run_watchdog
  [ "$status" -eq 0 ]
  grep -q '^LAST_STATUS="running"' "$STATE"
  grep -q '^INCIDENT_ID=""' "$STATE"
}

@test "still down inside the reminder window sends nothing" {
  export FAKE_DOCKER_EXIT=1
  now="$(date +%s)"
  write_state down "$now" "$now" 1
  run_watchdog
  [ "$status" -eq 0 ]
  [ ! -e "$T/curl.log" ]
  grep -q "^LAST_ALERT_TS=$now" "$STATE"
}

@test "still down past 30 minutes sends one reminder and moves the alert time" {
  export FAKE_DOCKER_EXIT=1
  write_state down 1700000000 1700000000 1
  run_watchdog
  [ "$status" -eq 0 ]
  [ "$(curl_calls)" -eq 1 ]
  grep -q "ContainerManager still down" "$T/curl.log"
  ! grep -q "^LAST_ALERT_TS=1700000000" "$STATE"
}

@test "a reminder that cannot be sent still saves the state" {
  export FAKE_DOCKER_EXIT=1 FAKE_CURL_EXIT=7
  write_state down 1700000000 1700000000 1
  run_watchdog
  [ "$status" -eq 0 ]
  grep -q '^LAST_STATUS="down"' "$STATE"
  ! grep -q "^LAST_ALERT_TS=1700000000" "$STATE"
}

@test "a run that cannot take the lock exits 0 and does nothing" {
  export FAKE_FLOCK_EXIT=1 FAKE_DOCKER_EXIT=1
  run_watchdog
  [ "$status" -eq 0 ]
  [ ! -e "$T/curl.log" ]
  [ ! -e "$STATE" ]
}

@test "a lock file that cannot be opened exits 0" {
  sed -i.bak "s|^LOCK_FILE=.*|LOCK_FILE=\"$T/no-such-dir/lock\"|" "$T/run/cm-watchdog.sh"
  run_watchdog
  [ "$status" -eq 0 ]
  [ ! -e "$STATE" ]
}

@test "a state file that cannot be written does not fail a healthy run" {
  sed -i.bak "s|^STATE_FILE=.*|STATE_FILE=\"$T/no-such-dir/state\"|" "$T/run/cm-watchdog.sh"
  run_watchdog
  [ "$status" -eq 0 ]
}

@test "an NTFY_URL from the environment is the address curl posts to" {
  export FAKE_DOCKER_EXIT=1 NTFY_URL=http://ntfy.invalid/topic
  run_watchdog
  [ "$status" -eq 0 ]
  grep -q "http://ntfy.invalid/topic" "$T/curl.log"
}

@test "without NTFY_URL curl posts to the loopback default" {
  export FAKE_DOCKER_EXIT=1
  run_watchdog
  grep -q "http://127.0.0.1:8080/homelab-ops" "$T/curl.log"
}

@test "an untracked .env next to the script sets NTFY_URL" {
  export FAKE_DOCKER_EXIT=1
  echo 'NTFY_URL=http://from-dotenv.invalid/t' >"$T/run/.env"
  run_watchdog
  grep -q "http://from-dotenv.invalid/t" "$T/curl.log"
}

@test "a .env whose last command fails does not stop the run" {
  export FAKE_DOCKER_EXIT=1
  printf 'NTFY_URL=http://from-dotenv.invalid/t\nfalse\n' >"$T/run/.env"
  run_watchdog
  [ "$status" -eq 0 ]
  grep -q "http://from-dotenv.invalid/t" "$T/curl.log"
  grep -q '^LAST_STATUS="down"' "$STATE"
}
