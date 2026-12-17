---
reviewed: 2026-12-16
---
# Threat model

This covers the NAS watchdog, the incident-triage skill and this public repo.

## Assets
- Root on the NAS: cron runs `watchdog/cm-watchdog.sh` as root.
- Private infrastructure details: this repo is public, so addresses, hostnames and the ntfy topic must stay out of it.
- The ntfy topic: whoever knows the URL can read alerts and post fake ones.

## Entry points / trust boundaries
- E1 Cron on the NAS starts the watchdog. The script trusts the `.env` and state files that it sources.
- E2 The ntfy topic. Anyone who knows its URL can publish. The triage timer trusts an `incident-detected` message.
- E3 Logs on the NAS, which the triage skill reads. Other software writes them, so the text is untrusted.
- E4 Pull requests to this repo, including the ones the skill opens.

## Threats
- T1 (E1, elevation) Someone who can write the script, its `.env` or its state file runs code as root.
- T2 (E2, spoofing) A fake incident message starts the triage skill.
- T3 (E3, information disclosure) A report publishes a private address or hostname.
- T4 (E4, tampering) A pull request changes the watchdog that root runs.

## Mitigations
- T1 accepted risk: with mode 755 only the owner's automation account can write the script, and it already administers that host. The deploy step in `README.md` sets that mode.
- T2 open: ntfy has no login, so the topic name is the only protection. The skill only reads, which limits the harm.
- T3 mitigated: `skills/incident-triage/scripts/redact.sh` removes private addresses, and `tests/test_no_host_identifiers.sh` fails CI on one. Hostnames still depend on the skill's instructions.
- T4 mitigated: a merge deploys nothing. A person copies the script to the NAS by hand, as `README.md` says.

## LLM / agent threats
- T5 prompt injection (LLM01): text in a NAS log could steer the triage agent.
- T6 excessive agency: the agent has SSH access and can open pull requests.
- T5 open: `skills/incident-triage/SKILL.md` limits the agent to read-only commands, but only as an instruction.
- T6 mitigated: a person reviews each pull request, and `.github/CODEOWNERS` names the owner.

Lethal trifecta: the triage agent reads private data and untrusted logs, and it can publish to a public repo. It holds all three legs. The redaction script and the human review reduce the harm, but no leg is cut.
