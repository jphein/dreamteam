# pr-gate: the NO CHECKS line names the way through (2026-12-27)

**Order:** friction row 2026-12-15 16:49. On a repo without CI `pr-gate.sh` exits 4 and said only "gate on the local
suite + review". `pr-merge.sh` has named `--gated-sha` for that case since 2026-12-24; the gate's own line, which is all
a caller sees who runs the gate alone, did not.

**What changed.** The NO CHECKS line now ends with the command for this very PR: the sibling `pr-merge.sh --gated-sha
<full head sha> <repo> <pr>`, said to come after a local gate, and the flags a PR on sensitive paths also needs. Exit
code 4, the one-line form and the start of the line are as before.

**Suite:** `tests/test-pr-gate-nochecks.sh`, 11 checks, a fake `gh`, no network:
- the exit code, the one line on stdout and the same line on stderr;
- the command, with the full 40-hex sha (`pr-merge.sh` refuses a short one), and the sensitive-path flags;
- the named command itself is run as a dry run and passes `pr-merge.sh`'s gate, with no merge call;
- a head with only ignored external checks gets the same line;
- controls: a green, a red and a running verdict never name `--gated-sha`.

**Red first:** against main's script 5 of the 11 fail (the command, the local gate, the flags, the dry run, the
ignored-only case).

**Mutants:** `tests/perturb-pr-gate-nochecks.sh`, 10, run by hand. The PR says how they came out.

Unchanged and green: `test-pr-tools.sh` (111), `test-pr-merge-stamp.sh`, `test-pr-merge-local-gate.sh`.

**Not covered:** a repo that has CI whose checks have not been registered yet also reads as "no check runs". The line
says "may have no CI; if so", and the caller decides.
