# lead-launch.sh --fresh (2026-12-24)

**Order:** Flow row d3158a29. The launcher only had a resume form; a lead whose session is too heavy or gone had no launcher path to a new one.

**Change:** `scripts/lead-launch.sh [--fresh] [STATE]`. `--fresh` starts `claude --session-id <new uuid>` (no `--resume`) with the same scope, oomd
preference, permission mode, `LEAD_MODEL` logic, lock and "a lead is already there" checks (on the recorded id), and a brief that says to read the HANDOFF first.
`lead.session` is written by the hook path: the launcher does not write it; the new session's SessionStart hook (`lead-session-write.sh`) records the new id,
after which the watchdog resumes it. Until the hook has run the record names the old id.

**Suite:** `tests/test-lead-watchdog.sh`, group 13 (11 checks). It pins:
- a fresh start carries `--session-id <uuid>`, no `--resume`, never the old id; each start draws its own id.
- same unit, `ManagedOOMPreference`, `--permission-mode`, model; one brief argument starting "started fresh by lead-launch" naming the HANDOFF; recorded cwd; `AGENT_MAIL_FROM=sen`.
- the launcher leaves `lead.session` alone; after the hook runs with the new id the record names it and not the old one; the watchdog, lead dead again, resumes the NEW id.
- old lead alive: `--fresh` exits 4, nothing started. Unknown option: exit 3.
- control: without `--fresh` the resume form and relaunch brief are unchanged.

**Mutant:** `tests/perturb-lead-launch-model.sh` M12 (`--fresh` resumes the recorded id): applied by hand to the group, 5 failures. Not run through the full perturb runner (the full suite takes over 30 min at load 50).

**Red first:** against main's launcher, 8 of the 11 group-13 checks fail (the rest are controls); all 11 pass with the change.

**NOT covered:** the real Claude Code accepting `--session-id` together with `--permission-mode` and a positional prompt (stub claude only); the real SessionStart hook firing for a `--session-id` session; the full suite was not run as a whole after the change.
