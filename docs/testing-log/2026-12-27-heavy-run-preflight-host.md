# 2026-12-27 · heavy-run.sh: host-setup preflight (~/srv/tmp 0700, Go modules offline)

Order: teamclaude lead 14:12 (Flow cc10fbd2), friction row ebefc03 (2026-12-26 22:19): a gate ticket on exchange (forge-gateway 123
at dba96758) held a heavy slot for 30 min and then failed rc 1 on host setup. The host had no ~/srv/tmp (five forge-gateway test files
mktemp there), and gopkg.in/yaml.v3 was missing from the Go module cache with GOPROXY off. Its blocker, dreamteam 772, merged at
b9a868cc.

## What changed

`scripts/heavy-run.sh` extends the existing compiler preflight (exit 69, before any ticket or slot) with a HOST SETUP block:
(1) ~/srv/tmp (`HEAVY_RUN_SRV_TMP`; empty turns it off) exists, is a directory of this user's, and its mode ends in 700;
(2) when the job's working directory holds a go.mod and a go is on the job's PATH plus the toolchain dirs, `go mod download` with
GOPROXY=off GOFLAGS=-mod=mod succeeds there (120 s). Either missing: 69, one line naming the host and the missing piece (the path and
its mode, or the first module path go could not find), CMD not run, no ticket written. --probe and --queue ask neither. Detached and
capped runs check in their inner run, as the compiler preflight does, so a detached log ends `heavy-run: exit 69`.

The nine older `tests/test-heavy-run*.sh` suites run with a temp HOME and export `HEAVY_RUN_SRV_TMP=""` (one line each).

## Suite: `tests/test-heavy-run-preflight-host.sh` (15 checks)

A fake `go` in ~/.local/bin (a toolchain dir, off the caller's PATH) answers `go mod download` from a fake offline cache
(`$HOME/go/pkg/mod/cache/download/<module>/@v/<version>.zip`) only under GOPROXY=off, and logs its env, args and cwd.
Rows: no ~/srv/tmp; ~/srv/tmp at 0755 and at 0775; ~/srv/tmp a file; --small with no ~/srv/tmp; detached with no ~/srv/tmp (log ends
exit 69); a go.mod whose gopkg.in/yaml.v3 is not cached (the cached testify is not named); go asked with GOPROXY=off GOFLAGS=-mod=mod in
the job's cwd; the same with --small; the happy path, heavy and --small; no go.mod (go not asked); HEAVY_RUN_SRV_TMP names the dir;
HEAVY_RUN_SRV_TMP empty; --probe unaffected.

Red first at 7c8cf0ab (the suite against the unmodified script): 10 failed, each rc 0 with CMD run (the happy-path row fails because go
was never asked). Green at the fix: 15 passed.

Follow-up (Sen 15:24): a ~/srv/tmp miss names its fix as a command with the resolved, cleaned path (`fix: mkdir -p -m 700 PATH`
when missing, `fix: chmod 700 PATH` for the mode, `mv` then `mkdir` for a file, `sudo chown` for another owner). Two rows assert the
mkdir and chmod commands carry the real path: red against df8b9125 (17 rows, 2 failed), green after (17 passed). `-p` because ~/srv
itself may be missing.

Live probe by hand on serialhub (go 1.26.12, a `git archive` copy of a raven go.mod and go.sum): the same `go mod download` with the real
cache is rc 0 and leaves go.mod and go.sum byte-identical; with an empty GOMODCACHE it is rc 1, "go: github.com/antithesishq/
antithesis-sdk-go@v0.9.0-default-no-op: module lookup disabled by GOPROXY=off", and the module pattern picks that path.

## Not covered

A go.mod in a parent of the job's cwd, and go.work, are not looked at. A ~/srv/tmp owned by another user is not tested (no chown in a
hermetic suite). A `go mod download` that hangs is cut at 120 s and reported by its first line, untested. When no go is found the module
check is skipped (the run goes ahead as before). serialhub's own ~/srv/tmp was 0775 on 2026-12-27 14:0x: this check refuses every run
there until it is 0700.
