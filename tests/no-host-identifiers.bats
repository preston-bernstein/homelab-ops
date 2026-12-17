#!/usr/bin/env bats
# Behavior tests for tests/test_no_host_identifiers.sh. Each test builds a small git repo around a copy of the script.
# The private address is assembled at run time so this file holds no address literal for the scan to find.

setup() {
  REPO="$BATS_TEST_TMPDIR/repo"
  mkdir -p "$REPO/tests" "$REPO/skills/incident-triage/scripts"
  cp "$BATS_TEST_DIRNAME/test_no_host_identifiers.sh" "$REPO/tests/"
  cp "$BATS_TEST_DIRNAME/../skills/incident-triage/scripts/redact.sh" "$REPO/skills/incident-triage/scripts/"
  git -C "$REPO" init -q
  printf 'plain text\n' >"$REPO/notes.md"
}

run_check() {
  git -C "$REPO" add -A
  run bash "$REPO/tests/test_no_host_identifiers.sh"
}

@test "a clean repo passes both checks" {
  run_check
  [ "$status" -eq 0 ]
  [[ "$output" == *"PASS: no RFC1918 literal in tracked files"* ]]
  [[ "$output" == *"PASS: redact.sh output is clean"* ]]
}

@test "a private address in a tracked file fails and names the file" {
  printf 'host=%s.%s\n' 10 0.0.5 >"$REPO/notes.md"
  run_check
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL: literal RFC1918 address(es) found in tracked files"* ]]
  [[ "$output" == *"notes.md"* ]]
}

@test "a missing redact.sh fails" {
  rm "$REPO/skills/incident-triage/scripts/redact.sh"
  run_check
  [ "$status" -eq 1 ]
  [[ "$output" == *"missing or not executable"* ]]
}

@test "a redact.sh that leaves an address in its output fails" {
  printf '#!/usr/bin/env bash\ncat\n' >"$REPO/skills/incident-triage/scripts/redact.sh"
  run_check
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL: redact.sh left an RFC1918 address in its output"* ]]
}

@test "a redact.sh that exits non-zero but prints clean text still passes" {
  printf '#!/usr/bin/env bash\ncat >/dev/null\necho clean\nexit 3\n' >"$REPO/skills/incident-triage/scripts/redact.sh"
  run_check
  [ "$status" -eq 0 ]
}
