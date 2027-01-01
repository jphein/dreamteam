# 2026-12-29: the lead rotation starts its new session through lead-launch.sh --fresh

**The fault (review of #525):** step 3 of `docs/LEAD-ROTATION.md` started the new lead with `lane-launch.sh lead-next
--model <the lead's model>`. Since #827 that script starts lanes on Opus only, so step 3 was always refused, after step 2
had turned the watchdog off. No suite ran step 3.

**The change:** `rotation_lead_start` in `scripts/lib/rotation.sh` runs `lead-launch.sh --fresh` in the tmux session
`lead-next`. `--fresh` refuses while the recorded lead is alive, so the launcher is given a state directory of its own.
Neither launcher changed, and `lane-launch.sh` has no exception.

**Red first:** `tests/test-rotation-runbooks.sh` runs the runbook's own setup and steps 2 to 4 as written: 6 rows failed.

**Green:** the same suite also runs steps 6, 7 and 9, and the rollback after steps 3, 4 and 7. `claude` and the scope runner
are stand-ins there.

**By hand:** one start with the real `systemd-run`, a stand-in `claude`, a private tmux server and a private state
directory. The pane's process was `claude`, in `lead-next-<8 hex>.scope`, with `ManagedOOMPreference=avoid`. The scope
was gone after the session ended.

**Not covered:**
- No real Claude session was rotated.
- That a new session obeys the note at the top of `HANDOFF.md` over the launcher's own brief is not proven.
