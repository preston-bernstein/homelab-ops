<!-- last-reviewed: 2026-12-16 -->
# Agent guide: homelab-ops

A NAS watchdog script and an incident-triage skill. This repo is public.

## Commands

- The gates: `bash scripts/gates.sh run core shell gha writing layout repo-governance logging agent-safety supply-chain`. CI runs the same list. The first run downloads the bundle pinned in `.gates-pin`.
- The address check: `bash tests/test_no_host_identifiers.sh`.
- Set up once per clone: `git config core.hooksPath .githooks`. Never commit with `--no-verify`.

## Layout

- `watchdog/cm-watchdog.sh`: root's cron runs it on the NAS every 5 minutes. A merge does not deploy it; `README.md` has the copy command.
- `skills/incident-triage/`: a Claude Code skill that reads the NAS and opens a PR with a report. `skills/incident-triage/scripts/redact.sh` cleans each report first.
- `incidents/`: the reports.

## Rules

- Put no hostname, IP address, ntfy topic, vault path or key in this repo.
- Keep `cm-watchdog.sh` able to finish when a command fails. It has no strict mode on purpose, and it has no test yet.
- The triage skill only reads. It never restarts or edits a live system.
- Never edit a limit to make a gate pass. Fix the code.
