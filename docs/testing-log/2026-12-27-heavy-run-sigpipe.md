# test-heavy-run: a job starts with SIGPIPE at its default

**Suite:** `tests/test-heavy-run.sh`, 16f (3 cases) and 17f2 (1 case), both new.

**Why:** a systemd user unit starts with SIGPIPE ignored (`IgnoreSIGPIPE=` defaults to yes), so every `--detach` job did
too, and a suite that tests SIGPIPE was red only in the queue (status.realm.watch `test_ups_status.sh`, 5 cases). A Claude
Code session's shell also hands SIGPIPE on ignored (measured on serialhub 2026-12-27: `SigIgn` 0x1000), so an attached run
had the same fault.

**Change:** PIPE joins HUP and INT in the one `env --default-signal=` call every local job goes through. The friction row
proposed `-p IgnoreSIGPIPE=no` on the `systemd-run` call; that would have fixed `--detach` only.

**Red first:** all four cases red on the script without PIPE. 16f runs uncapped, capped and `--small`, each after a control
that sees the ignore set. 17f2 starts the stand-in unit with SIGPIPE ignored, as systemd does.

**Mutants:** new "PIPE not reset" in `tests/perturb-heavy-run.sh`; the three that quote the `env` line now quote it with PIPE.

**Not covered:** an `env` without `--default-signal` (16c covers its message, not the reset); a job that relied on SIGPIPE
being ignored: a writer into a closed pipe now dies of the signal, as it does in a login shell.

**Order:** friction row 2026-12-27 06:03, Flow row 9aa5430a.
