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

## Follow-up: two HIGH Oracle findings on df8b9125 (order 15:31)

realmwatch's Oracle (go 1.26.12, private GOMODCACHE; probe `dt813_goprobe3.sh`, rerun here as a positive control with the same
output): (1) a vendored module with an empty cache builds and tests rc 0, but the preflight's `go mod download` (which never reads
vendor/) was rc 1, so heavy-run refused a job that would run; (2) GOFLAGS=-mod=mod let the preflight write go.sum: none became 2 lines,
a zip-hash-only go.sum became 3 and the job's own build, rc 1 before, passed after.

Measured on serialhub, go 1.26.12: `-mod=readonly` alone is NOT enough: go mod download still writes go.sum (no go.sum: one made;
zip-hash only: 3 lines). `-modfile=<copy of go.mod>` holds: go reads and writes the copy's .sum, the tree (file list, go.mod, go.sum
hashes) is byte-identical in every case, a missing module still fails ("module lookup disabled by GOPROXY=off"), a relative
`replace => ./lib` resolves against the job's directory (its error names job/lib/go.mod when lib is gone), and the job's own build
then reports the zip-hash-only go.sum ("missing go.sum entry for go.mod file").

Fix: skip the check when vendor/modules.txt exists or GOFLAGS has -mod=vendor; run `go mod download -modfile=<copy>` with
GOPROXY=off GOFLAGS=-mod=readonly GOWORK=off (`-modfile` refuses workspace mode, from the go docs, not measured) on a copy in a
mktemp dir under XDG_RUNTIME_DIR (else TMPDIR, else /tmp), removed after; no copy possible: one line, not checked.

Suite: the fake go now acts as measured (writes the sum beside -modfile, else ./go.sum, readonly or not; build uses vendor/ when
vendor/modules.txt or -mod=vendor, else needs each go.mod-hash line in ./go.sum). New rows: vendored with the module not cached;
GOFLAGS=-mod=vendor; tree byte-identical with no go.sum, zip-hash only (the job's build is rc 1 with the missing-entry line, not 69)
and full; the same three findings with the REAL go (the binary under `go env GOROOT`, not the mise shim) and a private GOMODCACHE
seeded from this host's cache (yaml.v3 v3.0.1, check.v1), GOPROXY=off, GOSUMDB=off, GOTOOLCHAIN=local; skipped with a SKIP line when
no real go or no seed modules. Red at 3208cfa2 (suite vs c2237b3e's heavy-run, serialhub): 8 failed. Green after: 25 passed.
Not covered: a go.work in a parent dir (GOWORK=off ignores it); on a host without go or the seed modules the real-go rows skip.
