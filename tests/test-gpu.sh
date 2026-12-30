#!/usr/bin/env bash
# dreamteam — regression tests for the GPU FLEET (spec docs/superpowers/specs/2026-09-29-gpu-fleet-design.md).
#
#   • scripts/lib/gpu_fleet.py — admission math, the claims ledger, windows, the guard's decision, launch
#     building. Tested through its CLI against the REAL gpu/fleet.json, with a temp ledger.
#   • scripts/gpu-guard.sh — the PreToolUse(Bash) wrapper: exit 2 in enforce mode, allow in warn mode.
#   • scripts/gpu/safe_run.sh and remote_run.sh — admission refusals and the exact launch they build,
#     with PATH-stubbed systemd-run, choom, nvidia-smi, loginctl, sudo, setsid, nohup and systemd-inhibit.
#     (scripts/gpu/test_guest_run.sh is the ON-HOST control for guest_run.sh: real scopes, run by hand.)
#
# THE INCIDENTS IT ENCODES (FAMILIAR-RULES.md, 2026-09-28): a 26-band pair on gpu1 kernel-OOM-killed at
# 5.23 GiB each (the pad-once loader's 2.81 GiB pairs fit); reverie's 6G + 8G + 4G stack on katana, each
# job admitted alone; the arena and GDAL-cache jobs that outgrew "subset peak + 20%" (hence x1.5).
#
# ISOLATION: env seams only (DREAMTEAM_GPU_STATE, DREAMTEAM_CONFIG, DREAMTEAM_GPU_NOW, DREAMTEAM_AGENT_ID,
# DREAMTEAM_GPU_LOCAL_HOST, DREAMTEAM_GPU_SSH = a stub serving canned probes, GPU_MEMINFO, GPU_NVIDIA_SMI).
# No network, no real ssh, no real scope.
#
# IDENTITY FIXTURE NOTE (the no-poll suite's trap): with DREAMTEAM_AGENT_ID empty, the wrapper's
# agent-id walk finds the RUNNER's own id when an agent runs this suite. The wrapper's orchestrator case
# therefore uses an id with no '@' (deterministically "not a teammate": fail open).
#
# Run standalone:  bash tests/test-gpu.sh
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LIB="$ROOT/scripts/lib/gpu_fleet.py"
PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL+1)); }
check() { if [ "$1" = "$2" ]; then pass "$3"; else fail "$3 (got '$1', want '$2')"; fi; }

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
export TZ=UTC DREAMTEAM_GPU_LOCAL_HOST=katana
export DREAMTEAM_GPU_NOW=1790683200                         # 2026-09-29 12:00:00 UTC
printf '%s\n' '{"gpu":{"guard":"warn"}}'    > "$TMP/warn.json"
printf '%s\n' '{"gpu":{"guard":"enforce"}}' > "$TMP/enforce.json"
printf '%s\n' '{"gpu":{"guard":"off"}}'     > "$TMP/off.json"
printf '%s\n' '{}'                          > "$TMP/empty.json"
export DREAMTEAM_CONFIG="$TMP/enforce.json"
# a stub ssh: serves canned probe output per host from $PROBES/<host>.probe (missing file = asleep, 255)
PROBES="$TMP/probes"; mkdir -p "$PROBES" "$TMP/sshstub"
cat > "$TMP/sshstub/ssh" <<'STUB'
#!/usr/bin/env bash
host=""; while [ $# -gt 1 ]; do case "$1" in -o) shift 2 ;; -*) shift ;; *) host=$1; shift; break ;; esac; done
case "${1:-}" in *"kill -0"*) [ -e "$PROBES/$host.alive" ] && exit 0 || exit 1 ;; esac
case "${1:-}" in *"host.lock"*)   # the host lock (#256 r1 item 3): LOCKED, then hold until stdin closes; a .locked marker = held elsewhere
  [ -f "$PROBES/$host.probe" ] || exit 255
  [ -e "$PROBES/$host.locked" ] && exit 1
  echo "LOCK" >> "$PROBES/$host.seq"; echo LOCKED; cat >/dev/null
  echo "UNLOCK recorded=$(grep -c '"peak_ram_mb"' "$DREAMTEAM_GPU_STATE/claims.json" 2>/dev/null) admits=$(grep -c '"event": "admit"' "$DREAMTEAM_GPU_STATE/claims.json" 2>/dev/null)" >> "$PROBES/$host.seq"; exit 0 ;;
esac
[ -f "$PROBES/$host.probe" ] || exit 255
echo "PROBE" >> "$PROBES/$host.seq"
if [ -n "${RESV_DIR:-}" ]; then   # the reservations the host would count: the real helper over the test's directory (#256 r2)
  sed "s|^RESV,.*|RESV,OK,$(DREAMTEAM_RESERVATIONS="$RESV_DIR" DREAMTEAM_HOST_LOCK="$PROBES/stub-host.lock" bash "$ROOT/scripts/reservation.sh" live)|" "$PROBES/$host.probe"
else cat "$PROBES/$host.probe"; fi
STUB
chmod +x "$TMP/sshstub/ssh"; export PROBES DREAMTEAM_GPU_SSH="$TMP/sshstub/ssh"
pci_of() {  # pci_of <host> <idx>: the pci fleet.json gives that card (the pair fixture when it is set), else 0<idx>:00.0
  python3 -c 'import json,sys
f = json.load(open(sys.argv[1]))
print(next((c["pci"] for c in f["cards"].values() if c["host"] == sys.argv[2] and c["index"] == int(sys.argv[3])
            and c.get("caps", {}).get("cuda") and c.get("pci")), "0%s:00.0" % sys.argv[3]))' "${DREAMTEAM_GPU_FLEET:-$ROOT/gpu/fleet.json}" "$1" "$2"
}
others_of() {  # others_of <host> <idx>: an idle GPU line for every OTHER CUDA card of the host, as a real nvidia-smi lists them
  python3 -c 'import json,sys
f = json.load(open(sys.argv[1]))
for c in f["cards"].values():
    if c["host"] == sys.argv[2] and c["index"] != int(sys.argv[3]) and c.get("caps", {}).get("cuda") and c.get("pci"):
        print("GPU,%d,00000000:%s,0,%d,0" % (c["index"], c["pci"], c["vram_mib"]))' "${DREAMTEAM_GPU_FLEET:-$ROOT/gpu/fleet.json}" "$1" "$2"
}
probe_fixture() {  # probe_fixture <host> <idx> <used_mib> <total_mib> [app-name app-mib]; the bus is the card's real pci (row 8b5f1d55)
  local bus; bus="00000000:$(pci_of "$1" "$2")"
  { echo "GPU,$2,$bus,$3,$4,10"; others_of "$1" "$2"; [ -n "${5:-}" ] && echo "APP,$bus,4242,$6,$5"
    echo "MEM,9000000,0,0"; echo "LANE,OK,0"; echo "RESV,OK,0"; echo "DISK,/,50"; echo "PAUSE,0"; } > "$PROBES/$1.probe"
}
# THE PAIR FIXTURE (Flow eb9d9f0e): the pair-rule cases below need gpu1's two P102s, but the real gpu1:0 (03:00.0) has
# been off the PCI bus since 12-25 01:57 and is blocked in gpu/fleet.json. Sections 1-8 run on the real fleet with
# gpu1:0 restored as it was (healthy, index 0) and gpu1:1 back at index 1; section 9 runs on the REAL fleet.
python3 - "$ROOT/gpu/fleet.json" "$TMP/fleet-pair.json" <<'PY'
import json, sys
f = json.load(open(sys.argv[1]))
c0, c1 = f["cards"]["gpu1:0"], f["cards"]["gpu1:1"]
c0.update(compute_ok=True, caps=dict(c1["caps"]), index=0)
c0.pop("blocked_by", None)
c1["index"] = 1
json.dump(f, open(sys.argv[2], "w"), indent=1)
PY
export DREAMTEAM_GPU_FLEET="$TMP/fleet-pair.json"
probe_fixture katana 0 500 11264; probe_fixture familiar 0 3409 10240; probe_fixture gpu1 1 0 10240
fresh() { rm -rf "$TMP/state"; export DREAMTEAM_GPU_STATE="$TMP/state"; }
G()  { local id="$1"; shift; DREAMTEAM_AGENT_ID="$id" python3 "$LIB" "$@"; }   # G <agent-id> <verb> ...
rc() { "$@" >/dev/null 2>&1; echo $?; }
ORCH=""                                                      # an orchestrator session: no --agent-id
claim() { G "$ORCH" claim "$@" >/dev/null 2>&1; echo $?; }

# ── 1. the cap ───────────────────────────────────────────────────────────────────────────────────
fresh
out=$(G "$ORCH" claim gpu1:0 --lane drift-gems --until 2h --peak-ram 2881 --peak-vram 3000 --dry-run 2>&1)
case "$out" in *"cap 3458 MB"*) pass "cap = measured peak x 1.2 (2881 -> 3458 MB)" ;; *) fail "cap x1.2: $out" ;; esac
out=$(G "$ORCH" claim gpu1:0 --lane drift-gems --until 2h --peak-ram 4750 --peak-vram 3000 --grows --dry-run 2>&1)
case "$out" in *"cap 7125 MB"*) pass "a job that grows with run length caps at x1.5 (Canary's 4750 -> 7125 MB)" ;; *) fail "cap x1.5: $out" ;; esac

# ── 2. the pair rule on RAW measured peaks (STAGE3 00:27: "2 x peak + 1.5 <= 10.2, no margin needed") ──
fresh
check "$(claim gpu1:0 --lane drift-gems --until 2h --peak-ram 2878 --peak-vram 3000)" 0 "pair rule: the first 2.81 GiB run is admitted"
check "$(claim gpu1:1 --lane morpheus-gems --until 2h --peak-ram 2878 --peak-vram 3000)" 0 "pair rule: a second 2.81 GiB run fits (2 x 2878 + 1536 <= 10444)"
fresh
check "$(claim gpu1:0 --lane drift-gems --until 2h --peak-ram 4322 --peak-vram 3000)" 0 "pair rule: a 46-band 4.22 GiB run is admitted"
check "$(claim gpu1:1 --lane reverie-gems --until 2h --peak-ram 4322 --peak-vram 3000)" 0 "pair rule: the 46-band PAIR fits on raw peaks (2 x 4322 + 1536 = 10180 <= 10444, as STAGE3 decided)"
fresh
check "$(claim gpu1:0 --lane drift-gems --until 2h --peak-ram 5356 --peak-vram 3000)" 0 "pair rule: one 5.23 GiB run alone is admitted"
check "$(claim gpu1:1 --lane morpheus-gems --until 2h --peak-ram 5356 --peak-vram 3000)" 75 "pair rule: a 5.23 GiB pair is REFUSED (the 19:29:47 OOM kill)"
out=$(G "$ORCH" claim gpu1:1 --lane morpheus-gems --until 2h --peak-ram 5356 --peak-vram 3000 2>&1)
case "$out" in *"rule 7"*) pass "the pair refusal cites FAMILIAR-RULES rule 7" ;; *) fail "pair refusal text: $out" ;; esac
# ── 2b. #241: a host that also runs lanes (gpu0, gpu1) subtracts the LIVE lane footprint from the pair limit ──
#        (Sen 2026-11-17 20:56, option b): the lane floor keeps a lane from starting beside a pair, but nothing kept a
#        pair from being admitted beside a running lane, because the pair rule budgets a fixed number. The probe's LANE
#        line is the RSS of every claude process and its descendants on the host; the ssh stub serves it canned.
#        xreview #256 r1 (Sen): an UNREADABLE footprint (asleep, an older probe, ps failed) REFUSES, never admits on a
#        zero; a measured zero is LANE,OK,0 and a sampler failure is LANE,ERR; the claim's probe-to-record window and
#        the lane start (mem-gate) share one host lock, taken over ssh, fail closed. The stub logs LOCK/PROBE/UNLOCK.
fresh; probe_fixture gpu1 1 0 10240; sed -i 's/^LANE,.*/LANE,OK,1024000/' "$PROBES/gpu1.probe"   # a lane holding 1000 MB
check "$(claim gpu1:0 --lane drift-gems --until 2h --peak-ram 4322 --peak-vram 3000)" 0 "lane footprint: one 46-band run still fits beside a 1000 MB lane (4322 + 1536 <= 10444 - 1000)"
check "$(claim gpu1:1 --lane reverie-gems --until 2h --peak-ram 4322 --peak-vram 3000)" 75 "lane footprint (#241): a running lane of 1000 MB turns the fitting 46-band pair into a refusal (10180 > 9444)"
out=$(G "$ORCH" claim gpu1:1 --lane reverie-gems --until 2h --peak-ram 4322 --peak-vram 3000 2>&1)
case "$out" in *"lane footprint"*"1000 MB"*) pass "the refusal names the live lane footprint" ;; *) fail "lane refusal text: $out" ;; esac
check "$(claim gpu1:1 --lane reverie-gems --until 2h --peak-ram 2878 --peak-vram 3000)" 0 "lane footprint: a 2.81 GiB second run fits beside the lane (4322 + 2878 + 1536 = 8736 <= 9444)"
fresh; probe_fixture gpu1 1 0 10240                                                  # LANE,OK,0: lanes idle, nothing subtracted
check "$(claim gpu1:0 --lane drift-gems --until 2h --peak-ram 4322 --peak-vram 3000)" 0 "lane footprint 0 (measured): the first run"
check "$(claim gpu1:1 --lane reverie-gems --until 2h --peak-ram 4322 --peak-vram 3000)" 0 "lane footprint 0 (measured): the 46-band pair fits as before (no lane running)"
fresh; rm -f "$PROBES/gpu1.probe"                                                     # the host asleep: REFUSED (r1 item 1)
check "$(claim gpu1:0 --lane drift-gems --until 2h --peak-ram 4322 --peak-vram 3000)" 75 "lane footprint unreadable (asleep): REFUSED, never admitted on a zero (#256 r1)"
out=$(G "$ORCH" claim gpu1:0 --lane drift-gems --until 2h --peak-ram 4322 --peak-vram 3000 --dry-run 2>&1)
case "$out" in *"realm wol wake gpu1"*) pass "the asleep refusal says how to wake the host, then claim" ;; *) fail "asleep refusal text: $out" ;; esac
fresh; probe_fixture gpu1 1 0 10240; sed -i '/^LANE,/d' "$PROBES/gpu1.probe"          # an older probe with no LANE line: REFUSED
check "$(claim gpu1:0 --lane drift-gems --until 2h --peak-ram 4322 --peak-vram 3000)" 75 "no LANE line (an older probe): REFUSED, not a silent zero"
fresh; probe_fixture gpu1 1 0 10240; sed -i 's/^LANE,.*/LANE,ERR/' "$PROBES/gpu1.probe"  # ps failed on the host: REFUSED (r1 item 2)
check "$(claim gpu1:0 --lane drift-gems --until 2h --peak-ram 4322 --peak-vram 3000)" 75 "LANE,ERR (ps failed on the host): REFUSED; a failure is not a measured zero"
out=$(G "$ORCH" claim gpu1:0 --lane drift-gems --until 2h --peak-ram 4322 --peak-vram 3000 --dry-run 2>&1)
case "$out" in *"ps failed"*) pass "the LANE,ERR refusal says the sampler failed" ;; *) fail "LANE,ERR refusal text: $out" ;; esac
# the host lock (r1 item 3): held by a lane start on the host → the claim is REFUSED (fail closed), and says so
fresh; probe_fixture gpu1 1 0 10240; touch "$PROBES/gpu1.locked"
check "$(claim gpu1:0 --lane drift-gems --until 2h --peak-ram 2878 --peak-vram 3000)" 75 "host lock held (a lane is starting on gpu1): the claim is REFUSED, fail closed"
out=$(G "$ORCH" claim gpu1:0 --lane drift-gems --until 2h --peak-ram 2878 --peak-vram 3000 2>&1)
case "$out" in *"host lock"*) pass "the refusal names the host lock" ;; *) fail "host lock refusal text: $out" ;; esac
rm -f "$PROBES/gpu1.locked"
# the race (r1 items 3 and 4): the lock is taken BEFORE the probe and released AFTER the record is written
fresh; probe_fixture gpu1 1 0 10240; rm -f "$PROBES/gpu1.seq"
check "$(claim gpu1:0 --lane drift-gems --until 2h --peak-ram 2878 --peak-vram 3000)" 0 "a claim under the host lock is admitted"
seq=$(tr '\n' ' ' < "$PROBES/gpu1.seq" 2>/dev/null)
case "$seq" in "LOCK PROBE UNLOCK recorded=1 admits=0 ") pass "lock → probe → record → unlock: the probe-to-record window sits inside the lock" ;; *) fail "lock sequence: [$seq]" ;; esac
rm -f "$PROBES/gpu1.seq"; G "$ORCH" claim gpu1:1 --lane reverie-gems --until 2h --peak-ram 2878 --peak-vram 3000 --dry-run >/dev/null 2>&1
seq=$(tr '\n' ' ' < "$PROBES/gpu1.seq" 2>/dev/null)
case "$seq" in "LOCK PROBE UNLOCK recorded=1 admits=0 ") pass "a dry run takes the lock and probes, records nothing new (still the one claim)" ;; *) fail "dry-run lock sequence: [$seq]" ;; esac
# reservations (xreview #256 r2): mem-gate's lock is released when the gate exits, BEFORE the caller starts the lane,
# so the gate reserves the lane's budget while it holds the lock; the sampler counts unexpired reservations beside
# the live RSS until the lane's SubagentStart marks it started (then it is tracked, 0 MB: the lane's RSS is in LANE) or it
# expires (90 s). The stub serves RESV from the real helper over $RESV_DIR.
export ROOT RESV_DIR="$TMP/resv"; R="$ROOT/scripts/reservation.sh"
fresh; probe_fixture gpu1 1 0 10240; rm -rf "$RESV_DIR"; DREAMTEAM_RESERVATIONS="$RESV_DIR" bash "$R" add 1000 90 s-a morpheus >/dev/null
check "$(claim gpu1:0 --lane drift-gems --until 2h --peak-ram 4322 --peak-vram 3000)" 0 "reservation 1000 MB: one 46-band run still fits"
check "$(claim gpu1:1 --lane reverie-gems --until 2h --peak-ram 4322 --peak-vram 3000)" 75 "reservation 1000 MB (a lane admitted, not yet a process): the 46-band pair is REFUSED like a live lane"
out=$(G "$ORCH" claim gpu1:0 --lane drift-gems --until 2h --peak-ram 4322 --peak-vram 3000 --dry-run 2>&1)
case "$out" in *"0 MB live"*"reserved 1000 MB"*) pass "the footprint line names the reservation beside the live RSS" ;; *) fail "reservation text: $out" ;; esac
rm -rf "$RESV_DIR"; mkdir -p "$RESV_DIR"; printf '1000 %s s-a morpheus 0\n' "$(( $(date +%s) - 1 ))" > "$RESV_DIR/1-1"
check "$(claim gpu1:1 --lane reverie-gems --until 2h --peak-ram 4322 --peak-vram 3000)" 0 "an expired reservation is ignored: the pair fits"
[ ! -e "$RESV_DIR/1-1" ] && pass "the expired reservation file is pruned by the sampler" || fail "expired reservation not pruned"
# the real gap, end to end: the gate has exited with its reservation written; a claim runs; then the lane appears
fresh; probe_fixture gpu1 1 0 10240; rm -rf "$RESV_DIR"; DREAMTEAM_RESERVATIONS="$RESV_DIR" bash "$R" add 1000 90 s-a morpheus >/dev/null
claim gpu1:0 --lane drift-gems --until 2h --peak-ram 4322 --peak-vram 3000 >/dev/null
check "$(claim gpu1:1 --lane reverie-gems --until 2h --peak-ram 4322 --peak-vram 3000)" 75 "the gap: gate exited, lane not yet a process: the claim is refused on the reservation"
r=$(DREAMTEAM_RESERVATIONS="$RESV_DIR" DREAMTEAM_HOST_LOCK="$TMP/host.lock" DREAMTEAM_HOST_LOCK_WAIT=1 bash "$R" start s-a morpheus >/dev/null 2>&1; echo $?)
[ "$r" -eq 0 ] && pass "the lane's SubagentStart marks its token started (r3 item 3)" || fail "start returned $r"
sed -i 's/^LANE,.*/LANE,OK,1024000/' "$PROBES/gpu1.probe"
check "$(claim gpu1:1 --lane reverie-gems --until 2h --peak-ram 4322 --peak-vram 3000)" 75 "the lane is live now: the 46-band pair is refused on its live RSS (2 x 4322 + 1536 = 10180 > 10444 - 1000)"
# PLANNED -> TRACKED (scripts/reservation.sh LIFECYCLE, the 2026-12-25 20:06 ruling): a started reservation is TRACKED,
# 0 MB, because the lane's memory is already in the LANE line; counting its planned MB as well counted the lane twice.
# The record still stays until SubagentStop (never removed by time); only its MB no longer adds to the footprint.
check "$(claim gpu1:1 --lane reverie-gems --until 2h --peak-ram 2878 --peak-vram 3000)" 0 "a started reservation is tracked, 0 MB: the 2.81 GiB run fits on the live RSS alone (4322 + 2878 + 1536 = 8736 <= 10444 - 1000)"
r=$(DREAMTEAM_RESERVATIONS="$RESV_DIR" DREAMTEAM_HOST_LOCK="$TMP/host.lock" DREAMTEAM_HOST_LOCK_WAIT=1 bash "$R" stop s-a morpheus >/dev/null 2>&1; echo $?)
[ "$r" -eq 0 ] && pass "the lane's SubagentStop releases its started reservation (r4 item 2: by stop, never by time)" || fail "stop returned $r"
check "$(claim gpu1:1 --lane reverie-gems --until 2h --peak-ram 2878 --peak-vram 3000)" 0 "once released only the live RSS counts: the 2.81 GiB run fits (8736 <= 9444)"
fresh; probe_fixture gpu1 1 0 10240; sed -i '/^RESV,/d' "$PROBES/gpu1.probe"; unset RESV_DIR   # an older probe with no RESV line
check "$(claim gpu1:0 --lane drift-gems --until 2h --peak-ram 4322 --peak-vram 3000)" 75 "no RESV line (an older probe): REFUSED, not a silent zero"
export RESV_DIR="$TMP/resv"
# the sampler's own RESV line: unexpired summed, expired and malformed ignored, under a fake HOME; the helper agrees
h="$TMP/h"; rd="$h/.local/state/dreamteam/reservations"; mkdir -p "$rd"; nowe=$(date +%s)
# the two unstarted, unexpired records expire an hour and half an hour ahead: the checks that read them run minutes later
# on a loaded host (a sharded gate, 2026-12-24: at +60 and +30 they had expired by line ~250, RESV,OK,300)
printf '700 %s s-a morpheus 0\n' "$((nowe + 3600))" > "$rd/10-1"; printf '500 %s s-a morpheus 0\n' "$((nowe - 1))" > "$rd/11-2"; printf '300 %s s-b luna 0\n' "$((nowe + 1800))" > "$rd/13-4"
resv=$(python3 "$LIB" probe-script gpu1 | HOME="$h" DREAMTEAM_RESERVATIONS= PATH="$TMP/psstub:$PATH" bash 2>/dev/null | grep '^RESV,')
check "$resv" "RESV,OK,1000" "sampler: unexpired reservations summed (700 + 300), the expired one ignored"
[ -f "$rd/11-2" ] && [ ! -e "$rd/11-2.expired" ] && pass "sampler: the PROBE never mutates: the expired record is still a plain file (prune is the helper's one writer, #280 r2)" || fail "PROBE mutated: $(ls "$rd" | tr '\n' ' ')"
check "$(DREAMTEAM_RESERVATIONS="$rd" bash "$R" live)" "1000" "the helper's live sum agrees with the probe's"
# r3 item 5: a printed RESV line is evidence of a successful read, or it is RESV,ERR: a malformed file, a value past
# the bound (1000000 MB), or a directory that cannot be listed; each refuses a claim
echo garbage > "$rd/12-3"
resv=$(python3 "$LIB" probe-script gpu1 | HOME="$h" DREAMTEAM_RESERVATIONS= PATH="$TMP/psstub:$PATH" bash 2>/dev/null | grep '^RESV,')
check "$resv" "RESV,ERR" "sampler: a malformed reservation file is RESV,ERR, not skipped"
rm -f "$rd/12-3"; printf '99999999999 %s s-a morpheus 0\n' "$((nowe + 60))" > "$rd/14-5"
resv=$(python3 "$LIB" probe-script gpu1 | HOME="$h" DREAMTEAM_RESERVATIONS= PATH="$TMP/psstub:$PATH" bash 2>/dev/null | grep '^RESV,')
check "$resv" "RESV,ERR" "sampler: a value past the bound is RESV,ERR (no shell integer wrap into a plausible sum)"
rm -f "$rd/14-5"; printf '0700 %s s-a morpheus 0\n' "$((nowe + 60))" > "$rd/14-6"   # #280 r1 item 3: a leading zero is octal to the shell
resv=$(python3 "$LIB" probe-script gpu1 | HOME="$h" DREAMTEAM_RESERVATIONS= PATH="$TMP/psstub:$PATH" bash 2>/dev/null | grep '^RESV,')
check "$resv" "RESV,ERR" "sampler: a leading-zero MB is RESV,ERR, never read as octal (0700 = 448)"
rm -f "$rd/14-6"; chmod 000 "$rd"
resv=$(python3 "$LIB" probe-script gpu1 | HOME="$h" DREAMTEAM_RESERVATIONS= PATH="$TMP/psstub:$PATH" bash 2>/dev/null | grep '^RESV,')
chmod 700 "$rd"
check "$resv" "RESV,ERR" "sampler: a reservations directory that cannot be listed is RESV,ERR, not zero"
# r4 item 5: each field validated on its own (a file holding only "400" is ERR, not a deleted zero); a regular FILE at
# the reservations path is ERR, not an empty glob; r4 item 2: RESV is sampled BEFORE LANE, so a lane that becomes
# visible between the two samples is counted by one of them, never by neither
printf '400\n' > "$rd/15-6"
resv=$(python3 "$LIB" probe-script gpu1 | HOME="$h" DREAMTEAM_RESERVATIONS= PATH="$TMP/psstub:$PATH" bash 2>/dev/null | grep '^RESV,')
check "$resv" "RESV,ERR" "sampler: a reservation file with only an MB field is RESV,ERR (each field validated, r4 item 5)"
rm -f "$rd/15-6"; printf '700 notanumber s-a morpheus 0\n' > "$rd/15-7"
resv=$(python3 "$LIB" probe-script gpu1 | HOME="$h" DREAMTEAM_RESERVATIONS= PATH="$TMP/psstub:$PATH" bash 2>/dev/null | grep '^RESV,')
check "$resv" "RESV,ERR" "sampler: a non-numeric expiry is RESV,ERR on its own (the expiry digit check, not the started-field check: mutant probe-exp-digits-unchecked)"
rm -f "$rd/15-7"
resv=$(python3 "$LIB" probe-script gpu1 | DREAMTEAM_RESERVATIONS="$rd/10-1" PATH="$TMP/psstub:$PATH" bash 2>/dev/null | grep '^RESV,')
check "$resv" "RESV,ERR" "sampler: a regular file where the reservations directory should be is RESV,ERR (r4 item 5)"
order=$(python3 "$LIB" probe-script gpu1 | HOME="$h" DREAMTEAM_RESERVATIONS= PATH="$TMP/psstub:$PATH" bash 2>/dev/null | grep -o '^RESV\|^LANE' | tr '\n' ' ')
check "$order" "RESV LANE " "sampler: reservations are sampled before the live RSS (r4 item 2)"
# #280 r3 ruling (1): the probe and the reservation reader share ONE validity rule, pinned by ONE loop feeding both the
# same records: every malformed record is an error for `outstanding` (exit 1) and RESV,ERR for the probe; every valid
# one counts the same MB in both
rl="$TMP/rl"; R="$ROOT/scripts/reservation.sh"; nowr=$(date +%s)
both() { # both <record> <expect: ERR|<mb>> <label>
  rm -rf "$rl"; mkdir -p "$rl"; printf '%s\n' "$1" > "$rl/1-1-1"
  o=$(DREAMTEAM_RESERVATIONS="$rl" DREAMTEAM_HOST_LOCK="$TMP/rl.lock" DREAMTEAM_HOST_LOCK_WAIT=1 bash "$R" outstanding 2>/dev/null); orc=$?
  p=$(python3 "$LIB" probe-script gpu1 | DREAMTEAM_RESERVATIONS="$rl" PATH="$TMP/psstub:$PATH" bash 2>/dev/null | grep '^RESV,')
  if [ "$2" = ERR ]; then [ "$orc" -ne 0 ] && [ "$p" = "RESV,ERR" ] && pass "one validity rule: $3 is an error for both (helper exit $orc, probe $p)" || fail "one validity rule: $3: helper rc=$orc out=[$o] probe=[$p]"
  else [ "$orc" -eq 0 ] && [ "${o%% *}" = "$2" ] && [ "$p" = "RESV,OK,$2" ] && pass "one validity rule: $3 counts $2 in both" || fail "one validity rule: $3: helper rc=$orc out=[$o] probe=[$p] want $2"; fi
}
both "400" ERR "a record with one field"
both "0400 $((nowr + 60)) s-a morpheus 0" ERR "a leading-zero MB"
both "300 0$((nowr + 60)) s-a morpheus 0" ERR "a leading-zero expiry"
both "300 abc s-a morpheus 0" ERR "a non-numeric expiry"
both "300 $((nowr + 60)) s-a morpheus x" ERR "a non-numeric started field"
both "99999999 $((nowr + 60)) s-a morpheus 0" ERR "an MB past the bound"
both "garbage" ERR "garbage"
both "700 $((nowr + 60)) s-a morpheus 0" 700 "a valid unstarted record"
both "300 $((nowr - 5)) s-a morpheus $((nowr - 10))" 0 "a started record past its expiry (tracked: 0 MB in both, kept until SubagentStop)"
both "300 $((nowr + 60)) s-a morpheus $((nowr - 10))" 0 "a started record before its expiry (tracked: 0 MB in both, its RSS is in LANE)"
both "300 $((nowr - 5)) s-a morpheus 0" 0 "an expired unstarted record (counts nothing in both)"
# PR B item B3: a reservations directory behind an unreadable parent is EACCES, not ENOENT: RESV,ERR, never a zero
mkdir -p "$h/noaccess/resv"; chmod 000 "$h/noaccess"
resv=$(python3 "$LIB" probe-script gpu1 | DREAMTEAM_RESERVATIONS="$h/noaccess/resv" PATH="$TMP/psstub:$PATH" bash 2>/dev/null | grep '^RESV,')
chmod 700 "$h/noaccess"
check "$resv" "RESV,ERR" "sampler: a reservations directory behind an unreadable parent (EACCES) is RESV,ERR, not RESV,OK,0 (PR B)"
both "300 $((nowr + 60)) s-a morpheus 0 0123456789abcdef0123456789abcdef ag-1" 300 "a seven-field record (id and agent, PR B) counts in both"
both "300 $((nowr + 60)) s-a morpheus 0 - -" 300 "a seven-field record with no id and no agent counts in both"
both "300 $((nowr + 60)) s-a morpheus 0 not-hex ag-1" ERR "an id that is not 32 hex (nor -) is an error for both (#289 r1 (5))"
both "300 $((nowr + 60)) s-a morpheus 0 0123456789abcdef0123456789abcdef bad/agent" ERR "an agent outside the token alphabet is an error for both"
both "300 $((nowr + 60)) s-a morpheus 0 0123456789abcdef0123456789abcdef ag-1 extra" ERR "an eight-field record is an error for both"
both "300 $((nowr + 60)) $(printf 'x%.0s' $(seq 1 129)) morpheus 0 - -" ERR "a 129-char session is an error for both (#289 r2-5: the 128-char token bound)"
both "300 1234567890123 s-a morpheus 0 - -" ERR "a 13-digit expiry is an error for both (#289 r2-5: the 12-digit epoch bound)"
rm -rf "$rl"; mkdir -p "$rl"; printf '300 %s s-a morpheus 0 - -\n' "$((nowr + 60))" > "$rl/1-1-1"; echo garbage > "$rl/2-2-2.expired"
p=$(python3 "$LIB" probe-script gpu1 | DREAMTEAM_RESERVATIONS="$rl" PATH="$TMP/psstub:$PATH" bash 2>/dev/null | grep '^RESV,')
o=$(DREAMTEAM_RESERVATIONS="$rl" DREAMTEAM_HOST_LOCK="$TMP/rl.lock" DREAMTEAM_HOST_LOCK_WAIT=1 bash "$R" outstanding 2>/dev/null); orc=$?
[ "$p" = "RESV,ERR" ] && [ "$orc" -ne 0 ] && pass "one validity rule: a malformed tombstone is an error for both (#289 r2-5: the probe validates tombstones too)" || fail "malformed tombstone: probe=[$p] helper rc=$orc"
# #289 r3 ruling (3): the enumeration status is checked in both parsers: a symlink among the entries is RESV,ERR for
# the probe as it is an error for the helper
rm -rf "$rl"; mkdir -p "$rl"; printf '300 %s s-a morpheus 0 - -\n' "$((nowr + 60))" > "$rl/1-1-1"; ln -s /nonexistent/never "$rl/9-9-9"
p=$(python3 "$LIB" probe-script gpu1 | DREAMTEAM_RESERVATIONS="$rl" PATH="$TMP/psstub:$PATH" bash 2>/dev/null | grep '^RESV,')
o=$(DREAMTEAM_RESERVATIONS="$rl" DREAMTEAM_HOST_LOCK="$TMP/rl.lock" DREAMTEAM_HOST_LOCK_WAIT=1 bash "$R" outstanding 2>/dev/null); orc=$?
[ "$p" = "RESV,ERR" ] && [ "$orc" -ne 0 ] && pass "r3-3: a symlink among the entries is an error for both parsers (probe RESV,ERR, helper exit $orc)" || fail "r3-3 symlink entry: probe=[$p] helper rc=$orc"
rm -rf "$rl" "$TMP/rl-out"; mkdir -p "$rl" "$TMP/rl-out"; printf '300 %s s-a morpheus 0 - -\n' "$((nowr + 60))" > "$TMP/rl-out/real"; ln -s "$TMP/rl-out/real" "$rl/1-1-1"
p=$(python3 "$LIB" probe-script gpu1 | DREAMTEAM_RESERVATIONS="$rl" PATH="$TMP/psstub:$PATH" bash 2>/dev/null | grep '^RESV,')
o=$(DREAMTEAM_RESERVATIONS="$rl" DREAMTEAM_HOST_LOCK="$TMP/rl.lock" DREAMTEAM_HOST_LOCK_WAIT=1 bash "$R" outstanding 2>/dev/null); orc=$?
[ "$p" = "RESV,ERR" ] && [ "$orc" -ne 0 ] && pass "r3-3: a symlink to a VALID record elsewhere is still an error for both (the entry itself is the rule, not its target)" || fail "r3-3 symlink to a valid record: probe=[$p] helper rc=$orc"
# #289 r3 ruling (5): ONE validity rule, one function both parsers read: the probe script carries the helper's record
# rule block verbatim (the probe-script output contains the same text the helper defines)
blk=$(sed -n '/^# --- record rule begin/,/^# --- record rule end/p' "$R" | sha256sum | cut -c1-16)
pblk=$(python3 "$LIB" probe-script gpu1 | sed -n '/^# --- record rule begin/,/^# --- record rule end/p' | sha256sum | cut -c1-16)
[ -n "$blk" ] && [ "$blk" = "$pblk" ] && [ "$blk" != "$(printf '' | sha256sum | cut -c1-16)" ] && pass "r3-5: the probe carries the helper's record rule block verbatim ($blk)" || fail "r3-5 shared rule block: helper=[$blk] probe=[$pblk]"
rm -rf "$rl"; mkdir -p "$rl"; printf '300 %s s-a morpheus 0 - -\n' "$((nowr + 60))" > "$rl/1-1-1"; chmod 000 "$rl/1-1-1"
p=$(python3 "$LIB" probe-script gpu1 | DREAMTEAM_RESERVATIONS="$rl" PATH="$TMP/psstub:$PATH" bash 2>/dev/null | grep '^RESV,'); chmod 600 "$rl/1-1-1"
check "$p" "RESV,ERR" "sampler: an unreadable record is RESV,ERR, never skipped (#289 r1 (4))"
# #721 r1 finding 5: the probe reads a record as the helper does: exactly one newline-terminated line. A valid first
# line with a second line after it (the helper: "not exactly one record line") is RESV,ERR, never counted.
rm -rf "$rl"; mkdir -p "$rl"; printf '300 %s s-a morpheus 0 - -\n300 %s s-a morpheus 0 - -\n' "$((nowr + 600))" "$((nowr + 600))" > "$rl/1-1-2"
p=$(python3 "$LIB" probe-script gpu1 | DREAMTEAM_RESERVATIONS="$rl" PATH="$TMP/psstub:$PATH" bash 2>/dev/null | grep '^RESV,')
check "$p" "RESV,ERR" "sampler (#721 r1 5): a record with a second line is RESV,ERR, as the helper refuses it"
check "$(DREAMTEAM_RESERVATIONS="$rl" bash "$R" live 2>/dev/null; echo "rc=$?")" "rc=1" "…and the helper refuses the same record (exit 1)"
rm -rf "$rl"; mkdir -p "$rl"; printf '300 %s s-a morpheus 0 - -' "$((nowr + 600))" > "$rl/1-1-3"
p=$(python3 "$LIB" probe-script gpu1 | DREAMTEAM_RESERVATIONS="$rl" PATH="$TMP/psstub:$PATH" bash 2>/dev/null | grep '^RESV,')
check "$p" "RESV,ERR" "sampler (#721 r1 5): a record with no final newline is RESV,ERR, as the helper refuses it"
rm -rf "$rl"; mkdir -p "$rl"; printf '300 %s s-a morpheus 0 - -\n' "$((nowr + 600))" > "$rl/1-1-4"
p=$(python3 "$LIB" probe-script gpu1 | DREAMTEAM_RESERVATIONS="$rl" PATH="$TMP/psstub:$PATH" bash 2>/dev/null | grep '^RESV,')
check "$p" "RESV,OK,300" "sampler (#721 r1 5): the same record as one line counts (control)"
printf '300 %s s-a morpheus %s\n' "$((nowe - 5))" "$((nowe - 10))" > "$rd/16-7"       # started, past its expiry: tracked, 0 MB
resv=$(python3 "$LIB" probe-script gpu1 | HOME="$h" DREAMTEAM_RESERVATIONS= PATH="$TMP/psstub:$PATH" bash 2>/dev/null | grep '^RESV,')
check "$resv" "RESV,OK,1000" "sampler: a STARTED reservation is tracked, 0 MB (its lane's RSS is in LANE): only the unstarted ones count (700 + 300); the file stays until SubagentStop"
[ -f "$rd/16-7" ] && pass "sampler: the started record past its expiry is still there (released by SubagentStop, never by time)" || fail "the started record was removed by the probe"
# the same read 120 s later, as a loaded host reaches this line (a sharded gate, 2026-12-24: RESV,OK,300): a date stub
# on PATH answers +%s with nowe + 120 (its own control first); the unstarted reservations above must still count
mkdir -p "$TMP/clock120"; printf '#!/bin/sh\n[ "$1" = +%%s ] && { echo %s; exit 0; }\nexec %s "$@"\n' "$((nowe + 120))" "$(command -v date)" > "$TMP/clock120/date"; chmod +x "$TMP/clock120/date"
check "$(PATH="$TMP/clock120:$PATH" date +%s)" "$((nowe + 120))" "control: the clock stub answers nowe + 120"
resv=$(python3 "$LIB" probe-script gpu1 | HOME="$h" DREAMTEAM_RESERVATIONS= PATH="$TMP/clock120:$TMP/psstub:$PATH" bash 2>/dev/null | grep '^RESV,')
check "$resv" "RESV,OK,1000" "sampler, read 120 s later (a loaded host): the unstarted reservations still count (700 + 300), the started one 0 MB"
rm -f "$rd/16-7"
fresh; probe_fixture gpu1 1 0 10240; sed -i 's/^RESV,.*/RESV,ERR/' "$PROBES/gpu1.probe"; unset RESV_DIR
check "$(claim gpu1:0 --lane drift-gems --until 2h --peak-ram 4322 --peak-vram 3000)" 75 "RESV,ERR (the reservations could not be read on the host): REFUSED"
out=$(G "$ORCH" claim gpu1:0 --lane drift-gems --until 2h --peak-ram 4322 --peak-vram 3000 --dry-run 2>&1)
case "$out" in *"reservations"*"could not be read"*) pass "the RESV,ERR refusal says the reservations could not be read" ;; *) fail "RESV,ERR text: $out" ;; esac
# admit (the run's own recheck of a peak above its claim) applies the same subtraction
fresh; probe_fixture gpu1 1 0 10240; sed -i 's/^LANE,.*/LANE,OK,1024000/' "$PROBES/gpu1.probe"
claim gpu1:0 --lane drift-gems --until 2h --peak-ram 2878 --peak-vram 3000 >/dev/null
claim gpu1:1 --lane reverie-gems --until 2h --peak-ram 2878 --peak-vram 3000 >/dev/null
check "$(rc G drift-gems@team admit --card gpu1:0 --peak-ram 5500)" 75 "admit (#241): a run peak above its claim is refused beside the lane (5500 + 2878 + 1536 = 9914 > 9444; it fit the static 10444)"
# r3 item 6: admit holds the host lock across its peak recheck and ledger update, like claim (lock → probe → unlock)
rm -f "$PROBES/gpu1.seq"
check "$(rc G drift-gems@team admit --card gpu1:0 --peak-ram 3000)" 0 "admit under the host lock: a peak that fits is admitted"
seq=$(tr '\n' ' ' < "$PROBES/gpu1.seq" 2>/dev/null)
case "$seq" in "LOCK PROBE "*"UNLOCK recorded=2 admits=1 ") case "${seq#LOCK }" in *" LOCK "*) fail "admit lock sequence (a second lock): [$seq]" ;; *) pass "admit: lock → probes (live VRAM, footprint) → recheck → unlock, the two claims still recorded at unlock (item 6)" ;; esac ;; *) fail "admit lock sequence: [$seq]" ;; esac
touch "$PROBES/gpu1.locked"
check "$(rc G drift-gems@team admit --card gpu1:0 --peak-ram 3000)" 75 "admit with the host lock held elsewhere: REFUSED, fail closed (item 6)"
rm -f "$PROBES/gpu1.locked"
rm -f "$PROBES/gpu1.probe"                                                            # the host fell asleep between claim and admit
check "$(rc G drift-gems@team admit --card gpu1:0 --peak-ram 3000)" 75 "admit with the host asleep: the footprint is unreadable, REFUSED (no lock on admit, so the footprint check itself carries it)"
out=$(G drift-gems@team admit --card gpu1:0 --peak-ram 3000 2>&1)
case "$out" in *"realm wol wake gpu1"*) pass "the admit-while-asleep refusal says how to wake the host" ;; *) fail "admit asleep text: $out" ;; esac
# claim and admit both meet an asleep host at the LOCK step (r3 item 6), so the footprint's own reachable check is
# pinned directly: a caller that forgot the lock still fails closed with the wake text
out=$(cd "$ROOT" && python3 -c 'import json, sys; sys.path.insert(0, "scripts/lib"); import gpu_fleet as g
f = json.load(open("gpu/fleet.json"))
try:
    g.lane_footprint(f, "gpu1"); print("ADMITTED")
except g.Refused as e:
    print("REFUSED", e)' 2>&1)
case "$out" in *"REFUSED"*"realm wol wake gpu1"*) pass "lane_footprint on its own refuses an asleep host with the wake text (no lock needed to fail closed)" ;; *) fail "direct footprint asleep: $out" ;; esac
# the sampler (r1 item 5): the probe's LANE line itself, against a stubbed ps (two claude sessions, a child, a
# grandchild, an unrelated python3), and against a ps that fails
mkdir -p "$TMP/psstub"
cat > "$TMP/psstub/ps" <<'EOF'
#!/usr/bin/env bash
[ -e "${PS_FAILS:-/none}" ] && exit 1
printf '%s\n' "1 0 1000 systemd" "100 1 500000 claude" "101 100 200000 bash" "102 101 300000 go" "200 1 400000 python3" "300 1 100000 claude"
EOF
chmod +x "$TMP/psstub/ps"
mkdir -p "$TMP/noproc"   # an empty /proc: no exe can be read, so comm alone decides (never the test host's own /proc)
lane=$(python3 "$LIB" probe-script gpu1 | DREAMTEAM_LANE_PROC_ROOT="$TMP/noproc" PATH="$TMP/psstub:$PATH" bash 2>/dev/null | grep '^LANE,')
check "$lane" "LANE,OK,1100000" "sampler: two claude sessions + a child + a grandchild = 1100000 kB; the unrelated python3 is not counted"
# #721 r1 finding 1: a teammate is started by its versioned path, so its comm is the version (2.1.358), and no ancestor
# is named claude. A process is Claude when /proc/<pid>/exe points at a binary named claude or <...>/claude/versions/
# <N.N.N> (" (deleted)" after an upgrade included), or at node running @anthropic-ai/claude-code/cli.js, as
# lane-registry.sh's cc_pid reads it; or when its comm is claude (an npm install's node titles itself claude: kept, as
# before); or, only where exe cannot be read (another user's process), when its comm is a version (N.N.N).
mkdir -p "$TMP/psver"
cat > "$TMP/psver/ps" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "1 0 1000 systemd" "100 1 500000 claude" "400 1 250000 2.1.358" "401 400 50000 node" "500 1 70000 worker" \
  "501 1 90000 2.1.300" "600 1 30000 9.9.9" "601 1 20000 claude" "602 1 15000 node" "603 1 5000 node" "700 1 400000 python3"
EOF
chmod +x "$TMP/psver/ps"
pv="$TMP/procver"; mkdir -p "$pv/400" "$pv/500" "$pv/501" "$pv/600" "$pv/601" "$pv/602" "$pv/603"
ln -s /opt/fx/claude/versions/2.1.358 "$pv/400/exe"                       # a teammate: exe in a versions dir
ln -s "/opt/fx/claude/versions/2.1.300 (deleted)" "$pv/500/exe"           # comm is not a version: exe decides (an upgrade deleted its binary)
ln -s /opt/fx/bin/claude "$pv/501/exe"                                    # a binary named claude
ln -s /usr/bin/python3.12 "$pv/600/exe"                                   # a version-shaped comm whose exe is readable and NOT claude: not counted
ln -s /usr/bin/node22 "$pv/601/exe"                                       # comm claude on node (an npm install's title): counted, as before
ln -s /usr/bin/node22 "$pv/602/exe"; printf 'node\0/opt/fx/lib/node_modules/@anthropic-ai/claude-code/cli.js\0--resume\0' > "$pv/602/cmdline"   # node running cli.js
ln -s /usr/bin/node "$pv/603/exe"; printf 'node\0/srv/app/server.js\0' > "$pv/603/cmdline"                                                 # node running something else
lane=$(python3 "$LIB" probe-script gpu1 | DREAMTEAM_LANE_PROC_ROOT="$pv" PATH="$TMP/psver:$PATH" bash 2>/dev/null | grep '^LANE,')
check "$lane" "LANE,OK,995000" "sampler (#721 r1 1): comm claude 500000 + the teammate 2.1.358 (exe in versions) 250000 + its child 50000 + a deleted versions binary 70000 + a binary named claude 90000 + comm claude on node 20000 + node running cli.js 15000; not a 9.9.9 that is python, not other node"
lane=$(python3 "$LIB" probe-script gpu1 | DREAMTEAM_LANE_PROC_ROOT="$TMP/noproc" PATH="$TMP/psver:$PATH" bash 2>/dev/null | grep '^LANE,')
check "$lane" "LANE,OK,940000" "sampler (#721 r1 1): with no exe readable, a version-shaped comm is Claude too: 500000 + 250000 + 50000 + 90000 + 30000 + 20000 (comm worker and node are not)"
rd721="$TMP/resv721"; mkdir -p "$rd721"; printf '300 %s s-t morpheus %s\n' "$(( $(date +%s) + 3600 ))" "$(( $(date +%s) - 10 ))" > "$rd721/c400.1-1-1"
out=$(python3 "$LIB" probe-script gpu1 | DREAMTEAM_RESERVATIONS="$rd721" DREAMTEAM_LANE_PROC_ROOT="$pv" PATH="$TMP/psver:$PATH" bash 2>/dev/null | grep -E '^(RESV|LANE),' | tr '\n' ' ')
check "$out" "RESV,OK,0 LANE,OK,995000 " "sampler (#721 r1 1): a teammate's started subagent is 0 MB in RESV and its teammate's RSS is in LANE (the version-named process, 250000 + 50000)"
lane=$(python3 "$LIB" probe-script gpu1 | PS_FAILS="$TMP/psstub/ps" PATH="$TMP/psstub:$PATH" bash 2>/dev/null | grep '^LANE,')
check "$lane" "LANE,ERR" "sampler: a failing ps is LANE,ERR, never LANE,OK,0"
probe_fixture gpu1 1 0 10240; probe_fixture gpu0 0 0 4096                            # plain fixtures for the sections below (gpu0 runs lanes too: awake, idle)
fresh
check "$(claim gpu0:0 --lane nebula-gems --until 2h --peak-ram 3277 --peak-vram 1400)" 0 "gpu0: a DEM3 run (3.2 GB, 1.4 GiB VRAM)"
check "$(claim gpu0:0 --lane drift-gems --until 2h --peak-ram 3277 --peak-vram 1400)" 0 "gpu0: a DEM3 pair SHARES its one card (RAM 8090 <= idle MemAvailable 9500; VRAM 2800 <= 3072)"
check "$(claim gpu0:0 --lane reverie-gems --until 2h --peak-ram 3277 --peak-vram 200)" 75 "gpu0: a third run is refused on RAM, keyed to idle MemAvailable (drift, 09-29)"
check "$(claim gpu0:0 --lane reverie-gems --until 2h --peak-ram 500 --peak-vram 400)" 75 "gpu0: VRAM is summed across the card's claims (2800 + 400 > 3072)"

# ── 3. the other host rules ──────────────────────────────────────────────────────────────────────
fresh
check "$(claim katana:0 --lane reverie-gems --until 2h --peak-ram 11000 --peak-vram 4000)" 75 "katana guest budget: a cap above 12 GB is refused (the sum rule)"
check "$(claim katana:0 --lane reverie-gems --until 2h --peak-ram 5000 --peak-vram 5000)" 0 "katana guest budget: a 6 GB cap and 5 GiB VRAM fit beside the desktop's typical 2700 MiB (5000 <= 7540)"
fresh
check "$(claim katana:0 --lane luna-refurb --until 1h --peak-ram 5000 --peak-vram 8000)" 75 "katana: an 8 GB docker audit breaks the margin beside the typical desktop (8000 > 7540)"
check "$(claim katana:0 --lane luna-refurb --until 1h --peak-ram 5000 --peak-vram 8000 --override 'lead: the call watcher kills it under 1 GiB free')" 0 "katana: the margin may be overridden for 8 GB (8000 <= 8564 physically; the watcher guards the desktop's growth)"
fresh
check "$(claim katana:0 --lane luna-refurb --until 1h --peak-ram 5120 --peak-vram 6656)" 0 "katana: a ~6.5 GB batch-1 official-image verify is claimable WITHOUT an override (6656 <= 7540; morpheus 09-30)"
fresh
check "$(claim familiar:0 --lane morpheus-gems --until 2h --peak-ram 3000 --peak-vram 3000 --protected)" 0 "familiar: one heavy job"
check "$(claim familiar:xpu0 --lane tapstone --until 2h --peak-ram 2000 --peak-vram 8000 --vulkan)" 75 "familiar: a second heavy job is refused (rule 2)"
fresh
check "$(claim familiar:0 --lane morpheus-gems --until 2h --peak-ram 3000 --peak-vram 9500)" 75 "VRAM: a claim must leave 1 GiB (9500 > 10240 - 1024)"
check "$(claim familiar:xpu0 --lane drift-gems --until 2h --peak-ram 500 --peak-vram 4000)" 75 "the B60 is refused for compute (Resizable BAR is off)"
check "$(claim familiar:xpu0 --lane drift-gems --until 2h --peak-ram 500 --peak-vram 4000 --vulkan)" 0 "the B60 is allowed for a Vulkan job"
fresh
check "$(claim gpu0:0 --lane nebula-gems --until 2h --peak-ram 2000 --peak-vram 2000 --estimate)" 2 "an estimated peak needs --solo (exit 2)"
check "$(claim gpu1:0 --lane nebula-gems --until 2h --peak-ram 3900 --peak-vram 3000 --estimate --solo)" 0 "an estimate with --solo is admitted"
check "$(claim gpu1:1 --lane drift-gems --until 2h --peak-ram 1000 --peak-vram 1000)" 75 "a solo claim keeps its host alone until measured"

# ── 4. windows ───────────────────────────────────────────────────────────────────────────────────
fresh
check "$(rc G "$ORCH" window katana:0 22:00-06:00 --note 'JP away')" 0 "a granter sets a window that crosses midnight"
check "$(claim katana:0 --lane reverie-gems --until 1h --peak-ram 3000 --peak-vram 3000)" 75 "a claim at 12:00 outside 22:00-06:00 is refused"
check "$(DREAMTEAM_GPU_NOW=1790650800 claim katana:0 --lane reverie-gems --until 1h --peak-ram 3000 --peak-vram 3000)" 0 "the same claim at 03:00 is admitted (inside a midnight-crossing window)"
check "$(rc G "$ORCH" window katana:0 25:00-26:00)" 2 "a malformed window is a usage error"

# ── 5. the ledger, who may write it, sharing, exclusivity, schedules and overrides ───────────────
fresh
check "$(rc G luna-refurb@jp claim gpu0:0 --lane luna-refurb --until 1h --peak-ram 1000 --peak-vram 1000)" 77 "a lane cannot claim for itself (77: ask the lead)"
check "$(rc G nyx-res@jp claim gpu0:0 --lane luna-refurb --until 1h --peak-ram 1000 --peak-vram 1000)" 0 "a Nyx-class agent may grant"
check "$(rc G morpheus-gems@jp claim gpu1:0 --lane drift-gems --until 1h --peak-ram 1000 --peak-vram 1000)" 0 "morpheus-gems may grant (the GEMS window-granter)"
check "$(claim gpu0:0 --lane drift-gems --until 1h --peak-ram 1000 --peak-vram 1000)" 0 "a second lane SHARES a card while VRAM and the host budget fit"
check "$(DREAMTEAM_GPU_NOW=1790690400 claim gpu0:0 --lane reverie-gems --until 1h --peak-ram 1000 --peak-vram 2500)" 0 "expired claims read as free (2 h later the card's VRAM is free again)"
fresh
check "$(claim gpu1:1 --lane morpheus-gems --until 2h --peak-ram 2000 --peak-vram 2000 --exclusive --purpose bench)" 0 "an exclusive claim (a bench)"
check "$(claim gpu1:1 --lane reverie-gems --until 1h --peak-ram 1000 --peak-vram 1000)" 75 "an exclusive holder keeps co-tenants off the card"
out=$(G "$ORCH" claim gpu1:1 --lane reverie-gems --until 1h --peak-ram 1000 --peak-vram 1000 2>&1)
case "$out" in *"exclusively by morpheus-gems"*) pass "the refusal names the exclusive holder" ;; *) fail "holder not named: $out" ;; esac
check "$(claim gpu1:1 --lane reverie-gems --until 1h --peak-ram 1000 --peak-vram 1000 --override 'lead: overlap for the handoff')" 0 "a granter's --override passes exclusivity, and records why"
grep -q '"override": "lead: overlap for the handoff"' "$TMP/state/claims.json" && pass "the override reason is kept in the ledger" || fail "override not recorded"
check "$(claim gpu1:1 --lane nebula-gems --until 1h --peak-ram 500 --peak-vram 7500 --override 'no')" 75 "nothing overrides the physics (2000 + 1000 + 7500 > 10240 on the card)"
fresh
check "$(claim familiar:0 --lane vesper-mozilla --until 2h --peak-ram 3000 --peak-vram 6560 --protected)" 75 "the 1 GiB margin: vesper's measured 6560 MiB beside 3406 MiB of residents is refused by policy"
check "$(claim familiar:0 --lane vesper-mozilla --until 2h --peak-ram 3000 --peak-vram 6560 --protected --override 'lead: running at 97% since 09:40, measured')" 0 "the margin is policy: a granter's override seeds what already runs"
check "$(claim familiar:0 --lane drift-gems --until 1h --peak-ram 500 --peak-vram 400 --override 'no')" 75 "but the physics holds: 6560 + 400 > 10240 - 3406, whatever the override"
fresh
check "$(claim familiar:0 --lane vesper-mozilla --until 2h --peak-ram 3000 --peak-vram 4506 --grows)" 0 "rule 3: a GROWING 4.4 GiB VRAM job fits beside the residents (x1.5 = 6759 <= 6834; the x1.5 is its headroom)"
fresh
check "$(claim familiar:0 --lane vesper-mozilla --until 2h --peak-ram 3000 --peak-vram 4608 --grows --override 'no')" 75 "rule 3: a growing 4.5 GiB job does not (x1.5 = 6912 > 6834), override or not"
fresh
check "$(claim gpu1:0 --lane morpheus-gems --until 13:15 --peak-ram 2000 --peak-vram 2000 --exclusive --purpose bench)" 0 "schedule: morpheus's bench until 13:15"
check "$(claim gpu1:0 --lane nebula-gems --from 13:15 --until 14:35 --peak-ram 3277 --peak-vram 1400)" 0 "schedule: nebula's lindep from 13:15 (a handoff, no overlap)"
check "$(claim gpu1:0 --lane drift-gems --from 13:00 --until 14:00 --peak-ram 1000 --peak-vram 1000)" 75 "schedule: a claim overlapping the exclusive bench is refused"
check "$(claim gpu1:0 --lane drift-gems --from 2026-09-29T14:00 --until 2026-09-29T13:00 --peak-ram 1000 --peak-vram 1000)" 2 "schedule: an explicit --until before --from is a usage error"
check "$(claim gpu0:0 --lane drift-gems --from 22:00 --until 06:00 --peak-ram 1000 --peak-vram 1000)" 0 "schedule: --from 22:00 --until 06:00 is an overnight claim (HH:MM = the next occurrence, like windows)"
jq -nc --arg c 'ssh gpu1 "CUDA_VISIBLE_DEVICES=0 python lindep.py"' '{tool_name:"Bash", tool_input:{command:$c}}' > "$TMP/p.json"
a1=$(DREAMTEAM_AGENT_ID=nebula-gems@jp python3 "$LIB" guard < "$TMP/p.json" | jq -r .action)
a2=$(DREAMTEAM_GPU_NOW=1790692200 DREAMTEAM_AGENT_ID=nebula-gems@jp python3 "$LIB" guard < "$TMP/p.json" | jq -r .action)
check "$a1/$a2" "block/allow" "schedule: nebula is blocked at 12:00 and allowed at 13:30, when its claim is live"
fresh
check "$(claim familiar:0 --lane morpheus-gems --until 2h --peak-ram 3000 --peak-vram 3000 --protected)" 0 "familiar: vesper-style protected run"
check "$(claim familiar:xpu0 --lane drift-gems --until 2h --peak-ram 2000 --peak-vram 8000 --vulkan)" 75 "familiar: a second heavy job is refused (rule 2)"
check "$(claim familiar:xpu0 --lane drift-gems --until 2h --peak-ram 2000 --peak-vram 8000 --vulkan --override 'lead: B60 bench beside vesper')" 0 "familiar: the lead's override admits the B60 bench, recorded"
fresh
check "$(claim gpu0:0 --lane luna-refurb --until 1h --peak-ram 1000 --peak-vram 1000)" 0 "release setup"
check "$(rc G reverie-gems@jp release gpu0:0)" 77 "a lane with no claim on the card has nothing to release (77)"
check "$(rc G reverie-gems@jp release gpu0:0 --lane luna-refurb)" 77 "only a granter releases another lane's claim"
check "$(rc G luna-refurb@jp release gpu0:0)" 0 "the holder releases its own claim"

# ── 6. the guard's decision ──────────────────────────────────────────────────────────────────────
fresh
claim gpu1:1 --lane drift-gems --until 2h --peak-ram 2878 --peak-vram 3000 >/dev/null
claim katana:0 --lane reverie-gems --until 2h --peak-ram 3000 --peak-vram 3000 >/dev/null
decide() {  # decide <agent-id> <config> <command> -> action
  jq -nc --arg c "$3" '{tool_name:"Bash", tool_input:{command:$c}}' \
    | DREAMTEAM_AGENT_ID="$1" DREAMTEAM_CONFIG="$2" python3 "$LIB" guard | jq -r .action
}
cards() {  # the cards detect names; every command checked here is replayed through the real wrapper in section 7
  local r; r=$(DREAMTEAM_AGENT_ID=x python3 "$LIB" detect "$1" | jq -r '(.cards + (.host_any | map(. + ":*"))) | join(",")')
  if [ -n "$r" ]; then printf '%s\0' "$1" >> "$TMP/positives"; else printf '%s\0' "$1" >> "$TMP/negatives"; fi
  echo "$r"
}
E="$TMP/enforce.json"
# positive controls: each is a launch, attributed to the right card
check "$(cards 'ssh -o ConnectTimeout=10 gpu1 "cd /var/tmp/fwork/gems && CUDA_VISIBLE_DEVICES=1 python stage2_train.py"')" "gpu1:1" "detect: CUDA_VISIBLE_DEVICES=1 over ssh -> gpu1:1"
check "$(cards 'HOST=gpu0 lanes/drift/gpu1_launch.sh 0 A g0-S3-x --loss dwt')" "gpu0:0" "detect: HOST=gpu0 gpu1_launch.sh 0 -> gpu0:0"
check "$(cards 'lanes/drift/gpu1_launch.sh 1 B g1-S3-x --seeds 6')" "gpu1:1" "detect: gpu1_launch.sh 1 (default HOST) -> gpu1:1"
check "$(cards 'ssh familiar ~/Projects/x/tools/safe_run.sh --protected 6G .venv/bin/python train.py')" "familiar:0" "detect: safe_run --protected on familiar -> familiar:0 (the B60 is compute-blocked)"
check "$(cards 'tools/guest_run.sh --mem 4G -- python ssl.py')" "katana:0" "detect: guest_run with a GPU cap on katana -> katana:0"
check "$(cards 'CUDA_VISIBLE_DEVICES=0 python -m train')" "katana:0" "detect: a local CUDA_VISIBLE_DEVICES=0 -> katana:0"
check "$(cards 'ssh gpu1 python3 train.py')" "gpu1:*" "detect: a GPU program (train.py) on gpu1 with no index -> any gpu1 card"
check "$(cards 'ssh familiar "ZE_AFFINITY_MASK=0 python bench.py"')" "familiar:xpu0" "detect: ZE_AFFINITY_MASK=0 on familiar -> familiar:xpu0"
check "$(cards 'docker run --rm --gpus all -m 8g lostintranscription/audit:latest')" "katana:0" "detect: docker run --gpus all on katana -> katana:0 (luna's audits, vesper's verify windows)"
check "$(cards 'ssh gpu1 docker run --rm --gpus device=1 img:latest')" "gpu1:1" "detect: docker run --gpus device=1 on gpu1 -> gpu1:1"
check "$(cards 'ssh gpu1 docker run --rm --gpus all img:latest')" "gpu1:0,gpu1:1" "detect: --gpus all on gpu1 takes both cards"
check "$(cards 'docker run --rm --runtime=nvidia img')" "katana:0" "detect: docker --runtime=nvidia -> katana:0"
# negative controls: reads and non-GPU work are not launches (the guard must not be vacuous either way)
for c in 'nvidia-smi' 'ssh gpu1 nvidia-smi --query-gpu=memory.used --format=csv' 'ssh gpu1 tail -f /var/tmp/fwork/gems/runs/x.log' \
         'dreamteam gpu board' 'python3 analyze.py' 'ssh familiar python3 palace_stats.py' 'tools/guest_run.sh --gpu-mem 0 --mem 2G -- make' \
         'ssh familiar tools/safe_run.sh 3G python sweep.py' 'CUDA_VISIBLE_DEVICES= python cpu_only.py' \
         'docker run --rm -v /x:/x alpine ls' 'docker ps --filter status=running' 'docker logs lit-audit-1'; do
  check "$(cards "$c")" "" "not a launch: $c"
done
check "$(cards 'ssh "$HOST" "CUDA_VISIBLE_DEVICES=0 python x.py"')" "" "an ssh to an unresolved host fails OPEN (never blames the wrong card)"
# decisions
check "$(decide drift-gems@jp "$E" 'ssh gpu1 "CUDA_VISIBLE_DEVICES=1 python train.py"')" allow "enforce: the holder launches on its card"
check "$(decide drift-gems@jp "$E" 'ssh gpu1 "CUDA_VISIBLE_DEVICES=0 python train.py"')" block "enforce: the same lane on a card it does not hold is BLOCKED"
check "$(decide luna-refurb@jp "$E" 'ssh gpu1 python3 train.py')" block "enforce: a GPU program on gpu1 with no claim there is blocked"
check "$(decide drift-gems@jp "$E" 'ssh gpu1 python3 train.py')" allow "enforce: a lane holding any gpu1 card may run an unindexed GPU program there"
check "$(decide luna-refurb@jp "$E" 'dreamteam gpu run --card gpu1:0 -- python x.py')" allow "gpu run passes the guard (it checks the claim itself)"
check "$(decide luna-refurb@jp "$E" 'nvidia-smi')" allow "a read is always allowed"
check "$(decide "" "$E" 'ssh gpu1 "CUDA_VISIBLE_DEVICES=0 python x.py"')" allow "an orchestrator (no --agent-id) is never blocked (fail open)"
check "$(decide luna-refurb@jp "$TMP/warn.json" 'ssh gpu1 "CUDA_VISIBLE_DEVICES=0 python x.py"')" warn "warn mode: the would-block is a warn"
grep -q '"luna-refurb@jp"' "$TMP/state/guard.log" 2>/dev/null && pass "warn mode logs the would-block line" || fail "no guard.log line"
check "$(decide luna-refurb@jp "$TMP/empty.json" 'ssh gpu1 "CUDA_VISIBLE_DEVICES=0 python x.py"')" warn "a missing gpu.guard is warn, never off"
check "$(decide luna-refurb@jp "$TMP/off.json" 'ssh gpu1 "CUDA_VISIBLE_DEVICES=0 python x.py"')" allow "off disables the check"

# ── 6b. v1.3: a launch is where a shell RUNS it, never where it is mentioned ───────────────────────
# The replay of 2026-09-29 (3560 lane commands) found ~100 of v1.2's 125 would-blocks were reads and edits that
# named a launcher. Each class below is one of them, with fictional paths; the positives are the real launch forms.
NL=$'\n'
for c in 'cat tools/gpu1_launch.sh; sed -n 1,60p tools/guest_run.sh; grep -n obs tools/guest_run.sh' \
         'cp -p run_exp.sh run_exp.sh.new && scp -q run_exp.sh gpu0:/work/tools/ && sha256sum run_exp.sh' \
         "cat > run.sh <<'EOF'${NL}CUDA_VISIBLE_DEVICES=0 python stage2_train.py${NL}EOF" \
         "git commit -q -F - <<'EOF'${NL}feat: docker run --gpus all and guest_run.sh --gpu-mem 3 are detected${NL}EOF" \
         "python3 - <<'PY'${NL}s = 'CUDA_VISIBLE_DEVICES=1 python train.py'${NL}PY" \
         "jq -nc --arg c 'ssh gpu1 \"CUDA_VISIBLE_DEVICES=0 python probe.py\"' '{c:\$c}'" \
         "ssh gpu1 'ps -eo pid,args | grep -E \"run_exp|stage2_train\" | grep -v grep'" \
         "until ssh gpu1 'test -s /work/runs/done.log'; do sleep 60; done" \
         "ssh gpu0 'cd /work && /work/tools/safe_run.sh 4G env OMP_NUM_THREADS=1 .venv/bin/python build_stack.py --out x.tif'" \
         "ssh gpu0 '.venv/bin/python -c \"import rasterio; print(rasterio.open(\\\"x.tif\\\").count)\"'" \
         "cat >> NOTES.md <<'EOF'${NL}- katana: tools/guest_run.sh --mem 6G --gpu-mem 3 -- queue.sh${NL}EOF" \
         'bash -n tools/run_exp.sh && echo ok' \
         'diff <(sed -n 1,40p a/guest_run.sh) <(sed -n 1,40p b/guest_run.sh)' \
         "ssh gpu1 'CUDA_VISIBLE_DEVICES= python train.py'" "ssh gpu1 'python train.py --device cpu'" \
         'ssh gpu1 python3 run.py' 'ssh gpu1 .venv/bin/python train.py --help' \
         'docker run --rm img:latest python x.py --gpus all' 'CUDA_VISIBLE_DEVICES=0 nvidia-smi' \
         'tools/../../../tools/guest_run.sh --help 2>&1 | head -0' \
         'arr=(guest_run.sh run_exp.sh); echo "${arr[@]}"' 'declare -a Q=(run_exp.sh gpu1_launch.sh); printf "%s\n" "${Q[@]}"' 'L+=(tools/gpu1_launch.sh)' "ssh familiar '/work/tools/safe_run.sh --protected 64M true; echo exit \$?'"; do
  check "$(cards "$c")" "" "v1.3 not a launch: ${c%%$NL*}"
done
check "$(cards "(FEATURES=f.tif setsid nohup tools/guest_run.sh --mem 6G --gpu-mem 3 -- queue.sh a b > q.log 2>&1 &)")" "katana:0" "v1.3 launch: a detached guest_run queue in a subshell"
check "$(cards "ssh gpu1 'cd /work; CUDA_VISIBLE_DEVICES=1 FEATURES=x setsid nohup bash /work/queue.sh rad6 > log 2>&1 &'")" "gpu1:1" "v1.3 launch: CUDA_VISIBLE_DEVICES=1 in front of a remote queue script"
check "$(cards "ssh gpu0 'cd /work && cat > runs/bench.sh <<\"EOF\"${NL}#!/bin/bash${NL}CUDA_VISIBLE_DEVICES=0 python stage2_train.py --seed 0${NL}EOF${NL}setsid nohup bash runs/bench.sh > runs/bench.log 2>&1 &'")" "gpu0:0" "v1.3 launch: a bench script written by a heredoc and run by the same command"
check "$(cards "ssh familiar \"CUDA_VISIBLE_DEVICES=0 PYTHONUNBUFFERED=1 setsid nohup systemd-inhibit --what=sleep --mode=block .venv/bin/python cache.py > log 2>&1 &\"")" "familiar:0" "v1.3 launch: CUDA_VISIBLE_DEVICES=0 through setsid, nohup and systemd-inhibit"
check "$(cards "ssh gpu0 'OMP_NUM_THREADS=4 /work/tools/safe_run.sh 3G .venv/bin/python dino_features.py --out smoke.tif'")" "gpu0:0" "v1.3 launch: a GPU program (dino_features.py) under an unprotected cap"
check "$(cards "ssh gpu1 bash -s <<'EOF'${NL}export CUDA_VISIBLE_DEVICES=0${NL}python stage2_train.py${NL}EOF")" "gpu1:0" "v1.3 launch: a heredoc fed to a remote shell, with an exported index"
check "$(cards 'P=.venv/bin/python; ssh gpu1 "CUDA_VISIBLE_DEVICES=1 $P train.py"')" "gpu1:1" "v1.3 launch: the index in front of a variable program"
# device kinds and the GEMS classes in fleet.json guard (morpheus-gems 12:1x): a CUDA job gets a CUDA card, an XPU
# job the B60; named GPU wrappers count when unreadable; CPU programs never count; --device on a launcher names the card
check "$(cards 'ssh familiar "python bench.py --device xpu"')" "familiar:xpu0" "kinds: --device xpu with no index is the B60, not familiar's CUDA card"
check "$(cards 'ssh familiar "CUDA_VISIBLE_DEVICES=1 python bench.py --device xpu"')" "familiar:xpu0" "kinds: a CUDA index does not move an XPU job"
check "$(cards 'ssh familiar bash /work/lanes/xpu/b60_bench.sh')" "familiar:xpu0" "gpu_scripts: b60_bench.sh (unreadable, run on familiar) is an XPU launch"
check "$(cards 'ssh gpu0 bash /work/lanes/whacky/chain45.sh')" "gpu0:0" "gpu_scripts: chain45.sh run on gpu0 is a GPU launch by name"
check "$(cards 'ssh gpu1 "CUDA_VISIBLE_DEVICES=1 bash tools/queue_stack_seeds.sh a b"')" "gpu1:1" "gpu_scripts: a named wrapper takes its CUDA index"
check "$(cards "ssh familiar 'S=/work/tools/safe_run.sh; \"\$S\" --protected 10G /usr/bin/time -v -o t.time bash /work/run_exp_xpu.sh A m --device xpu --epochs 1'")" "familiar:xpu0" "safe_run --protected defers to its command: --device xpu through an unread script is the B60 (drift's b60_bench.sh)"
check "$(cards 'ssh gpu1 bash /work/unknown.sh --device cuda:1')" "gpu1:1" "an unread script told --device cuda:1 is a launch on that card"
check "$(cards "ssh familiar '/work/tools/safe_run.sh --protected 6G env ZE_AFFINITY_MASK=0 python bench.py'")" "familiar:xpu0" "safe_run --protected: the wrapped command's own card wins (no extra CUDA default)"
check "$(cards "ssh familiar '/work/tools/safe_run.sh --protected 6G env OMP_NUM_THREADS=1 bash /work/unread.sh'")" "familiar:0" "safe_run --protected with env and an unread script is still a training run (env is a wrapper, not a read)"
check "$(cards "ssh familiar '/work/tools/safe_run.sh --protected 64M env X=1 true'")" "" "safe_run --protected wrapping env … true is a smoke test"
check "$(cards 'ssh gpu0 python3 /work/lanes/reverie/tools/stage2_train_rv.py')" "gpu0:0" "gpu_programs: stage2_train_rv.py matches the stage2_train prefix"
for c in 'CUDA_VISIBLE_DEVICES=0 python ens_eval.py' "ssh gpu0 'CUDA_VISIBLE_DEVICES=0 python build_stacks.py --out x.tif'" \
         'ssh gpu1 bash /work/unknown.sh --epochs 3' 'grep -n -- "--device cuda" tools/run_exp.sh'; do
  check "$(cards "$c")" "" "kinds/classes not a launch: $c"
done
# the Oracle's review of 09-29 (a1d17af, SHIP-AS-IS): a positive control for each rule no test could turn red, and
# its findings: extensionless scripts, tmux/screen/su/xargs/eval, printf-written scripts, symlinked launchers, a
# 4-deep chain, and indices the host does not have
GJ='CUDA_VISIBLE_DEVICES=0 python train.py'
check "$(cards "bash -c '$GJ'")" "katana:0" "oracle: bash -c STRING is scanned"
check "$(cards "echo \$($GJ)")" "katana:0" "oracle: \$( ) is scanned"
check "$(cards "diff <($GJ) x")" "katana:0" "oracle: <( ) is scanned"
check "$(cards "bash -s <<'EOF'${NL}${GJ}${NL}EOF")" "katana:0" "oracle: a heredoc fed to a local shell is scanned"
check "$(cards "bash <<< '$GJ'")" "katana:0" "oracle: a here-string fed to a shell is scanned"
check "$(cards "cd $TMP && tee run2.sh >/dev/null <<'EOF'${NL}${GJ}${NL}EOF${NL}bash run2.sh")" "katana:0" "oracle: a tee-written script run by the same command is followed"
check "$(cards "env -S '$GJ'")" "katana:0" "oracle: env -S splits its string"
check "$(cards "flock /work/x.lock -c '$GJ'")" "katana:0" "oracle: flock -c is scanned"
deep3k=$(python3 -c 'print("echo " + "$(echo " * 3000 + "x" + ")" * 3000)')
check "$(DREAMTEAM_AGENT_ID=x python3 "$LIB" detect "$deep3k" | jq -r '"\(.launch) \(.why)"')" "false parse error, fail open (RecursionError)" "oracle: 3000 nested \$( ) hit the fail-open net (not a crash)"
mkdir -p "$TMP/g"; printf '%s\n' "$GJ" > "$TMP/g/gpujob"; printf 'guest_run stand-in\n' > "$TMP/g/guest_run.sh"; ln -sf "$TMP/g/guest_run.sh" "$TMP/g/capped"
for c in "cd $TMP/g && ./gpujob" "cd $TMP/g && bash gpujob" "cd $TMP/g && . ./gpujob" "cd $TMP/g && source gpujob"; do
  check "$(cards "$c")" "katana:0" "oracle: an extensionless local script is followed: $c"
done
check "$(cards "tmux new-session -d -s job '$GJ'")" "katana:0" "oracle: tmux new-session runs its command"
check "$(cards "tmux send-keys -t job '$GJ' Enter")" "katana:0" "oracle: tmux send-keys types a command"
check "$(cards "screen -dmS job bash -c '$GJ'")" "katana:0" "oracle: screen -dmS runs its command"
check "$(cards "su jp -c '$GJ'")" "katana:0" "oracle: su -c runs its command"
check "$(cards "echo x | xargs env $GJ")" "katana:0" "oracle: xargs runs its command"
check "$(cards "c='$GJ'; eval \"\$c\"")" "katana:0" "oracle: eval of a variable this command set"
check "$(cards "c='$GJ'; bash -c \"\$c\"")" "katana:0" "oracle: bash -c of a variable this command set"
check "$(cards "cd $TMP && printf '$GJ\\n' > run3.sh && bash run3.sh")" "katana:0" "oracle: a printf-written script run by the same command is followed"
check "$(cards "cd $TMP/g && ./capped --mem 4G -- q.sh")" "katana:0" "oracle: a launcher symlinked under another name is still a launcher"
mkdir -p "$TMP/d4"; printf 'bash b.sh\n' > "$TMP/d4/a.sh"; printf 'bash c.sh\n' > "$TMP/d4/b.sh"; printf 'bash d.sh\n' > "$TMP/d4/c.sh"; printf '%s\n' "$GJ" > "$TMP/d4/d.sh"
check "$(cards "cd $TMP/d4 && bash a.sh")" "katana:0" "oracle: a 4-deep local chain is followed (MAX_DEPTH 4)"
for c in 'CUDA_VISIBLE_DEVICES=1 git status' 'CUDA_VISIBLE_DEVICES=1 tmux ls' 'CUDA_VISIBLE_DEVICES=1 python train.py' \
         "docker run -it --gpus '\"device=1\"' img" 'tmux ls' 'tmux capture-pane -p -t job'; do
  check "$(cards "$c")" "" "oracle: not a launch (a read, or a card katana does not have): $c"
done
check "$(cards 'ssh gpu1 "CUDA_VISIBLE_DEVICES=1 python train.py"')" "gpu1:1" "oracle: the clamp keeps a card the host has"
check "$(cards "ssh gpu1 'CUDA_VISIBLE_DEVICES=1 git status'")" "" "oracle: git is a read even where the card exists (READS, not the clamp)"
# the Oracle's delta review of #110 (6740ce7): FIX-BEFORE-ENFORCE, and its Low findings
check "$(cards "ssh familiar '/work/tools/safe_run.sh --protected 20G python build_stacks.py'")" "" "delta: --protected over a CPU program is no training run (the wrapped command was judged CPU)"
check "$(cards "ssh familiar '/work/tools/safe_run.sh --protected 6G env CUDA_VISIBLE_DEVICES= make -j8'")" "" "delta: --protected over a CPU-marked command is no training run"
check "$(cards 'ssh gpu1 bash /var/tmp/b60_bench.sh')" "" "delta: an XPU script on a host with no XPU fails open (no fallback to its CUDA cards)"
check "$(cards 'python score_sweep.py --device cuda:0')" "katana:0" "delta: an explicit --device beats a CPU program's name"
check "$(cards 'CUDA_VISIBLE_DEVICES=0 command python train.py')" "katana:0" "delta: command runs its argument"
check "$(cards 'command -v python')" "" "delta: command -v is a lookup"
check "$(cards "ssh familiar '/work/tools/safe_run.sh --protected 6G command bash /work/unread.sh'")" "familiar:0" "delta: command cannot hide a protected run"
check "$(cards "ssh familiar 'CUDA_VISIBLE_DEVICES= ZE_AFFINITY_MASK=0 python bench.py'")" "familiar:xpu0" "delta: an XPU index beats the CUDA CPU marker in env-only evidence"
# the Oracle's final review at 4d789ef, and the CPU-decoy false negative in #112 (every program must be judged CPU)
check "$(cards "ssh familiar '/work/tools/safe_run.sh --protected 20G bash -c \"python build_stacks.py; python unknown.py\"'")" "familiar:0" "decoy: a CPU program beside an unjudged one does not hide the protected run"
check "$(cards "ssh familiar '/work/tools/safe_run.sh --protected 20G bash -c \"python build_stacks.py; python score_sweep.py\"'")" "" "decoy: every program judged CPU is no training run"
check "$(cards "ssh familiar '/work/tools/safe_run.sh --protected 20G bash -c \"cd /w && [[ -f a.tif ]] && python build_stacks.py && mv a.tif b.tif && mkdir -p out && rm -f t.tif\"'")" "" "decoy: utilities and builtins in a CPU pipeline are no runs (no false block under --protected)"
check "$(cards "ssh familiar '/work/tools/safe_run.sh --protected 20G bash -c \"cd /w && python unknown.py\"'")" "familiar:0" "decoy: cd does not count, an unknown python under --protected does"
check "$(cards 'CUDA_VISIBLE_DEVICES=0 uv run python train.py')" "katana:0" "runners: uv run runs its command"
check "$(cards 'uv run --with numpy python train.py')" "katana:0" "runners: uv run options are skipped"
check "$(cards 'conda run -n gems python stage2_train.py')" "katana:0" "runners: conda run -n env runs its command"
check "$(cards "ssh familiar '/work/tools/safe_run.sh --protected 6G uv run python unknown.py'")" "familiar:0" "runners: a protected run through uv run is still a training run"
check "$(cards 'uv pip install numpy')" "" "runners: uv pip is no GPU job"
# the Oracle's #114 delta (M1): global options before the verb must not turn a runner into a no-op
check "$(cards "ssh familiar '/work/tools/safe_run.sh --protected 6G uv --directory /w run python train.py'")" "familiar:0" "runners: uv --directory DIR run under --protected is still a training run"
check "$(cards "ssh familiar '/work/tools/safe_run.sh --protected 6G uv -q run python train.py'")" "familiar:0" "runners: uv -q run under --protected is still a training run"
check "$(cards 'CUDA_VISIBLE_DEVICES=0 uv --directory /w run python train.py')" "katana:0" "runners: uv --directory DIR run runs its command"
check "$(cards 'tools/guest_run.sh --mem 4G -- uv --directory /w run python ssl.py')" "katana:0" "runners: guest_run over uv --directory DIR run is a launch"
check "$(cards 'uv --directory /w pip install numpy')" "" "runners: uv DIR-scoped pip is a read"
check "$(cards "ssh familiar '/work/tools/safe_run.sh --protected 6G uv frobnicate x'")" "familiar:0" "runners: an unknown uv verb fails closed (an opaque run)"
check "$(cards "ssh familiar '/work/tools/safe_run.sh --protected 6G uv pip install x'")" "" "runners: uv pip under --protected runs nothing"
check "$(cards 'uvx --from torch python train.py')" "katana:0" "runners: uvx runs its command"
check "$(cards 'uv --directory /w run python train.py')" "katana:0" "runners: the global option is skipped, so the GPU program is seen (not just failed closed)"
check "$(cards "ssh familiar '/work/tools/safe_run.sh --protected 20G uv --directory /w run python build_stacks.py'")" "" "runners: a CPU program behind uv's global option stays CPU under --protected (no false block)"
check "$(cards "cd $TMP/g && . gpujob")" "katana:0" "final: a dot-source of a bare name is followed (and reaches python through the pre-filter)"
check "$(cards "tmux if-shell '$GJ' ''")" "katana:0" "final: tmux if-shell runs its shell command"
check "$(cards "tmux pipe-pane -o '$GJ'")" "katana:0" "final: tmux pipe-pane runs its shell command"
check "$(cards "screen -S job -X stuff '$GJ\\n'")" "katana:0" "final: screen -X stuff types a command"
check "$(cards 'screen -ls')" "" "final: screen -ls is a read"
check "$(cards "export c='$GJ'; bash -c \"\$c\"")" "katana:0" "final: an exported variable is tracked"
check "$(cards "declare c='$GJ'; eval \"\$c\"")" "katana:0" "final: a declared variable is tracked"
# after the flip: the Oracle's #118 follow-ups (S1, L4) and the earlier queue (L1-L3), 09-29 evening
P='/work/tools/safe_run.sh --protected'
check "$(cards "ssh familiar '$P 20G uv run --color never python build_stacks.py'")" "" "post-flip L4: uv's global option after run is skipped (no false block)"
check "$(cards 'uv run --cache-dir /c python train.py')" "katana:0" "post-flip L4: the command after a post-run global option is seen"
check "$(cards 'CUDA_VISIBLE_DEVICES=0 hatch env run -e gpu -- python train.py')" "katana:0" "post-flip S1: hatch env run runs its command"
check "$(cards "ssh familiar '$P 6G hatch test'")" "familiar:0" "post-flip S1: hatch test is not a read (opaque under --protected)"
check "$(cards 'hatch env show')" "" "post-flip S1: hatch env show is a read"
check "$(cards "ssh familiar '$P 8G bash -c \"python build_stacks.py; source /var/tmp/unread.sh\"'")" "familiar:0" "post-flip L2: a sourced unread script is a leaf (no CPU decoy hides it)"
check "$(cards 'CUDA_VISIBLE_DEVICES=0 find /w -name train.py -exec python {} \;')" "katana:0" "post-flip L1: find -exec runs its command"
check "$(cards 'find . -name "*.tif" -delete')" "" "post-flip L1: find without -exec is a read"
check "$(cards "ssh familiar '$P 8G bash -c \"trap \\\"python train.py\\\" EXIT; python build_stacks.py\"'")" "familiar:0" "post-flip L1: trap's command runs (no CPU decoy hides it)"
check "$(cards 'trap "rm -f x" EXIT')" "" "post-flip L1: a harmless trap is no launch"
check "$(cards 'trap "CUDA_VISIBLE_DEVICES=0 python train.py" EXIT')" "katana:0" "post-flip L1: trap's command is scanned, not just counted (a GPU index in it is seen)"
check "$(cards "ssh familiar '$P 8G /w/bin/cp train.py'")" "familiar:0" "post-flip L1: a path-named cp is not the real cp (an opaque run)"
check "$(cards "ssh familiar '$P 20G bash -c \"python build_stacks.py && /usr/bin/cp a b\"'")" "" "post-flip L1: /usr/bin/cp is still a read"
check "$(cards 'CUDA_VISIBLE_DEVICES=0 tar -xf a.tar --to-command="python train.py"')" "katana:0" "post-flip L1: tar --to-command runs its command"
check "$(cards "ssh familiar '$P 6G find /w -name \"*.py\" -exec python {} \;'")" "familiar:0" "read-head: a protected find -exec of an unjudged program is a training run (the Oracle 17:2x)"
check "$(cards "ssh familiar '$P 6G tar -xf a.tar --to-command=\"python unknown.py\"'")" "familiar:0" "read-head: a protected tar --to-command of an unjudged program is a training run"
check "$(cards "ssh familiar '$P 6G find /w -name \"*.tif\" -exec gdalinfo {} \;'")" "" "read-head: a protected find -exec of a read stays CPU (nothing unjudged ran)"
check "$(cards "ssh familiar '$P 8G bash -c \"trap -- \\\"python train.py\\\" EXIT; python build_stacks.py\"'")" "familiar:0" "trap -- CMD is scanned (POSIX end of options)"
check "$(cards 'CUDA_VISIBLE_DEVICES=0 tar -xI "python train.py" -f a.tar')" "katana:0" "tar's bundled -xI CMD is scanned"
check "$(cards 'uv run -m torch.distributed.run train.py')" "katana:0" "post-flip L3: uv run -m is python -m"
check "$(cards 'uv run train.py')" "katana:0" "post-flip L3: uv run SCRIPT.py is python SCRIPT.py"
mkdir -p "$TMP/pd"; printf '%s\n' 'CUDA_VISIBLE_DEVICES=0 python train.py' > "$TMP/pd/job.sh"
check "$(cards "pushd $TMP/pd && bash job.sh")" "katana:0" "post-flip L3: pushd moves the directory a script is found in"
inv=$(DREAMTEAM_AGENT_ID=x python3 "$LIB" inventory 2>&1)
case "$(echo "$inv" | grep '^katana:0')" in *cuda13*) pass "fleet: katana's 2080 Ti runs CUDA 13 (the Mozilla official image)" ;; *) fail "katana cuda13: $(echo "$inv" | grep '^katana:0')" ;; esac
case "$(echo "$inv" | grep '^gpu1:0')" in *cuda13*) fail "a P102 claims CUDA 13" ;; *) pass "fleet: a Pascal P102 does not run CUDA 13" ;; esac
# a local chain script followed two levels: chain.sh -> gpu_run.sh -> ssh gpu1 (vesper's chain-nh.sh, 09-29)
mkdir -p "$TMP/chain"
printf '#!/usr/bin/env bash\nset -u\n./gpu_run.sh 1 nh-C\n' > "$TMP/chain/chain.sh"
printf '#!/usr/bin/env bash\nssh gpu1 "cd /work && CUDA_VISIBLE_DEVICES=1 nohup .venv/bin/python train.py --tag $2 > log 2>&1 &"\n' > "$TMP/chain/gpu_run.sh"
check "$(cards "cd $TMP/chain && nohup bash chain.sh > chain.log 2>&1 &")" "gpu1:1" "v1.3 launch: a local chain script followed to the ssh it runs (two levels)"
check "$(cards "cat $TMP/chain/chain.sh $TMP/chain/gpu_run.sh")" "" "v1.3 not a launch: reading the same two scripts"
# a script copied to the host by the same command, then chained there behind GEMS's queue_after.sh (drift, 09-29)
printf '#!/usr/bin/env bash\nG=/work; PY=$G/.venv/bin/python; SAFE=$G/tools/safe_run.sh\nexport CUDA_VISIBLE_DEVICES=0 OMP_NUM_THREADS=4\n"$SAFE" 3G /usr/bin/time -v -o t.time "$PY" dino_features.py --device cuda --batch 32\n' > "$TMP/chain/run_infer.sh"
check "$(cards "cd $TMP/chain && scp -q run_infer.sh gpu0:/work/lanes/ && ssh gpu0 'cd /work && nohup setsid bash tools/queue_after.sh runs/bench.log \"BENCH_DONE\" env CAP=4G bash lanes/run_infer.sh > q.log 2>&1 &'")" "gpu0:0" "v1.3 launch: a script scp'd to gpu0 and run there behind queue_after.sh is followed"
check "$(cards "ssh gpu0 'cd /work && nohup setsid bash tools/queue_after.sh runs/bench.log \"BENCH_DONE\" bash lanes/run_infer.sh > q.log 2>&1 &'")" "" "v1.3 known limit: an unreadable remote script with no GPU evidence is not a launch (the board catches it)"
check "$(cards "cd $TMP/chain && cat > fresh_idea.sh <<'EOF'${NL}#!/usr/bin/env bash${NL}CUDA_VISIBLE_DEVICES=1 python stage2_train.py${NL}EOF${NL}scp -q fresh_idea.sh gpu1:/work/tools/ && ssh gpu1 'setsid nohup bash /work/tools/fresh_idea.sh > /dev/null 2>&1 &'")" "gpu1:1" "v1.3 launch: written by heredoc, scp'd and run in ONE call (the file is not on disk yet at hook time)"
s0=$(date +%s%N); r=$(DREAMTEAM_AGENT_ID=x python3 "$LIB" detect "cat > loop.sh <<'EOF'${NL}bash loop.sh${NL}EOF${NL}bash loop.sh" | jq -r '"\(.launch) \(.why)"'); ms=$(( ($(date +%s%N) - s0) / 1000000 ))
check "$r" "false " "v1.3: a script that runs itself is bounded by MAX_DEPTH (not a launch, and no parse-error fail-open)"
deep=$(python3 -c 'print("echo " + "$(echo " * 150 + "x" + ")" * 150)')
check "$(DREAMTEAM_AGENT_ID=x python3 "$LIB" detect "$deep" | jq -r '"\(.launch) \(.why)"')" "false " "v1.3: 150 nested \$(…) parse (no parse-error fail-open)"
check "$(DREAMTEAM_AGENT_ID=x python3 -c 'import sys, json; sys.path.insert(0, sys.argv[1]); import gpu_detect as g; print(g.detect(None, json.load(open(sys.argv[2])), "katana", "/")["launch"])' "$ROOT/scripts/lib" "$ROOT/gpu/fleet.json")" "False" "v1.3: an empty command is not a launch"
[ "$ms" -lt 3000 ] && pass "v1.3: the self-running script is decided in ${ms} ms (< 3 s; the hook's timeout is 4 s)" || fail "self-running script took ${ms} ms"
[ ! -e "$TMP/chain/fresh_idea.sh" ] && pass "v1.3: that control never wrote the file (the heredoc body alone was read)" || fail "fresh_idea.sh exists: the control is vacuous"

# ── 6c. `dreamteam gpu replay`: the warn-phase instrument has its own positive control ────────────────
# Hooks load at session start, so lanes alive before the guard never log; the replay reads their transcripts instead.
P="$TMP/proj/-work-lane"; mkdir -p "$P"
line() { jq -nc --arg who "$1" --arg c "$2" --arg id "$3" \
  '{type:"assistant", agentName:(if $who == "" then null else $who end), teamName:"t", cwd:"/work",
    timestamp:"2026-09-29T12:00:00Z", message:{content:[{type:"tool_use", id:$id, name:"Bash", input:{command:$c}}]}}'; }
{ line fixture-lane "ssh gpu1 'CUDA_VISIBLE_DEVICES=0 nohup python train.py > t.log 2>&1 &'" a1   # the real fleet: index 0 is gpu1:1
  line fixture-lane 'cat tools/gpu1_launch.sh' a2
  line fixture-lane 'cat tools/gpu1_launch.sh' a2                      # a resumed transcript repeats a line
  line "" "CUDA_VISIBLE_DEVICES=0 python train.py" a3; } > "$P/s.jsonl"   # an orchestrator: passes by design
out=$(python3 "$ROOT/scripts/lib/gpu_replay.py" --projects "$TMP/proj" --since '2026-09-29 00:00' --until '2026-09-30 00:00' --plugin "$ROOT" 2>&1)
case "$out" in *"calls in the window: **2**"*) pass "replay: counts the lane's 2 calls once each, skips the orchestrator" ;; *) fail "replay calls: $(echo "$out" | sed -n 3p)" ;; esac
case "$out" in *"would-block with no claims seeded): **1**"*) pass "replay: the one launch is a would-block, the read is not" ;; *) fail "replay launches: $(echo "$out" | sed -n 5p)" ;; esac
case "$out" in *"[gpu1:1] (CUDA_VISIBLE_DEVICES=0"*) pass "replay: names the lane's card (index 0 on the real fleet is gpu1:1)" ;; *) fail "replay card: $out" ;; esac
# the replay's copy of the pre-filter honours bash quoting (*"source "*): a launch only that line lets through is no miss
mkdir -p "$TMP/g2" "$TMP/proj3/-w"; printf '%s\n' 'CUDA_VISIBLE_DEVICES=0 python train.py' > "$TMP/g2/gpujob"
jq -nc --arg c "source gpujob" --arg cwd "$TMP/g2" '{type:"assistant", agentName:"fixture-lane", teamName:"t", cwd:$cwd,
  timestamp:"2026-09-29T12:00:00Z", message:{content:[{type:"tool_use", id:"q1", name:"Bash", input:{command:$c}}]}}' > "$TMP/proj3/-w/s.jsonl"
out=$(python3 "$ROOT/scripts/lib/gpu_replay.py" --projects "$TMP/proj3" --since '2026-09-29 00:00' --until '2026-09-30 00:00' --plugin "$ROOT" 2>&1)
case "$out" in *"would-block with no claims seeded): **1**"*"LET THROUGH unchecked (guard misses): **0**"*) pass "replay: its pre-filter copy honours bash quoting (source gpujob is no miss)" ;; *) fail "replay pre-filter copy: $(echo "$out" | sed -n 5,6p)" ;; esac
case "$(DREAMTEAM_AGENT_ID=x python3 "$LIB" replay --projects "$TMP/proj" --since '2026-09-29 00:00' --until '2026-09-30 00:00' 2>&1)" in
  *"would-block with no claims seeded): **1**"*) pass "replay: reachable as \`dreamteam gpu replay\`" ;; *) fail "replay subcommand" ;; esac

# ── 6d. the board's guard section: which lanes the hook cannot reach, and the incremental replay ───────
fresh
P2="$TMP/proj2/-work-lane"; mkdir -p "$P2"; T="$P2/s.jsonl"
{ line lane-a "ssh gpu1 'CUDA_VISIBLE_DEVICES=1 nohup python train.py > t.log 2>&1 &'" b1
  line lane-a 'cat tools/gpu1_launch.sh' b2; } > "$T"
gs() { (cd "$ROOT/scripts/lib" && DREAMTEAM_GPU_PROJECTS="$TMP/proj2" DREAMTEAM_AGENT_ID=x \
        python3 -c 'import json, gpu_fleet as g; print(json.dumps(g.guard_status(g.load_fleet(), g.load_config())))'); }
SESS='[{"pid":11,"agent":"old-lane@t","start":1000},{"pid":12,"agent":"new-lane@t","start":3000},{"pid":13,"agent":"","start":500}]'
out=$(DREAMTEAM_GPU_SESSIONS="$SESS" DREAMTEAM_GPU_HOOK_SINCE=2000 gs)
check "$(echo "$out" | jq -r '[.unguarded[].agent] | join(",")')" "old-lane@t" "guard: a lane started before the hook is unguarded, one after is guarded, an orchestrator is no lane"
check "$(echo "$out" | jq -r '.lane_sessions')" "2" "guard: two lane sessions (the orchestrator is not one)"
check "$(DREAMTEAM_GPU_SESSIONS="$SESS" DREAMTEAM_GPU_HOOK_SINCE=none gs | jq -r '.unguarded | length')" "2" "guard: an unknown hook arrival counts every lane unguarded (never a false 'all guarded')"
check "$(echo "$out" | jq -r '"\(.replay.calls) \(.replay.blocks | length)"')" "2 1" "guard: the board's replay finds the one launch in two lane calls"
# incremental: one new complete line, and one still being written
line lane-b "CUDA_VISIBLE_DEVICES=0 python train.py" b3 >> "$T"
line lane-b 'tools/guest_run.sh --mem 4G -- q.sh' b4 | tr -d '\n' >> "$T"          # no newline yet: mid-write
out=$(DREAMTEAM_GPU_SESSIONS='[]' DREAMTEAM_GPU_HOOK_SINCE=2000 gs)
check "$(echo "$out" | jq -r '"\(.replay.calls) \(.replay.blocks | length)"')" "3 2" "replay cache: the new complete line is read, the partial one waits"
part=$(line lane-b 'tools/guest_run.sh --mem 4G -- q.sh' b4 | tr -d '\n' | wc -c)
check "$(jq -r --arg f "$T" '.offsets[$f][1]' "$TMP/state/replay-cache.json")" "$(( $(stat -c %s "$T") - part ))" "replay cache: the offset stops at the end of the last complete line"
echo >> "$T"
out=$(DREAMTEAM_GPU_SESSIONS='[]' DREAMTEAM_GPU_HOOK_SINCE=2000 gs)
check "$(echo "$out" | jq -r '"\(.replay.calls) \(.replay.blocks | length)"')" "4 3" "replay cache: the finished line is read once"
check "$(jq -r --arg f "$T" '.offsets[$f][1]' "$TMP/state/replay-cache.json")" "$(stat -c %s "$T")" "replay cache: the offset reaches the end of the file"
line lane-a 'cat tools/gpu1_launch.sh' b2 > "$T.new" && mv "$T.new" "$T"            # rewritten, shorter
out=$(DREAMTEAM_GPU_SESSIONS='[]' DREAMTEAM_GPU_HOOK_SINCE=2000 gs)
check "$(echo "$out" | jq -r '"\(.replay.calls) \(.replay.blocks | length)"')" "1 0" "replay cache: a replaced transcript rebuilds the cache (no stale rows)"
# the board prints it
b=$(DREAMTEAM_GPU_PROJECTS="$TMP/proj2" DREAMTEAM_GPU_SESSIONS="$SESS" DREAMTEAM_GPU_HOOK_SINCE=2000 G x board 2>&1)
case "$b" in *"1 of 2 lane sessions unguarded"*"old-lane"*"would-blocks since"*) pass "board: the guard section lists the unguarded lane and the would-blocks" ;; *) fail "board guard section: $(echo "$b" | grep -A3 ' guard ')" ;; esac
# hook arrival from a real reflog
R="$TMP/hookrepo"; mkdir -p "$R/hooks"; gc() { git -C "$R" -c user.email=t@example.invalid -c user.name=t commit -q "$@"; }
git -C "$R" init -q && gc --allow-empty -m init && echo '{"hooks":{}}' > "$R/hooks/hooks.json" && git -C "$R" add hooks/hooks.json && gc -m "no guard"
ha() { (cd "$ROOT/scripts/lib" && env -u DREAMTEAM_GPU_HOOK_SINCE python3 -c 'import sys, gpu_fleet as g; print(g.hook_arrival(sys.argv[1]))' "$1"); }
check "$(ha "$R")" "None" "hook arrival: a checkout whose hooks.json never named the guard -> None"
tb=$(date +%s); echo '{"hooks":{"x":"bash gpu-guard.sh"}}' > "$R/hooks/hooks.json"; gc -am "add the guard"; ta=$(date +%s)
v=$(ha "$R"); v=${v%.*}
[ "$v" -ge "$tb" ] 2>/dev/null && [ "$v" -le "$ta" ] && pass "hook arrival: the reflog time HEAD first held the guard" || fail "hook arrival: got '$v', want $tb..$ta"

# ── 7. the bash wrapper (exit codes a hook runner sees) ──────────────────────────────────────────
W="$ROOT/scripts/gpu-guard.sh"
payload() { jq -nc --arg c "$1" '{tool_name:"Bash", tool_input:{command:$c}}'; }
payload 'ssh gpu1 "CUDA_VISIBLE_DEVICES=0 python x.py"' | DREAMTEAM_AGENT_ID=luna-refurb@jp DREAMTEAM_CONFIG="$E" bash "$W" 2>"$TMP/err"; r=$?
check "$r" 2 "wrapper: enforce blocks with exit 2"
grep -q "GPU GUARD" "$TMP/err" && pass "wrapper: the reason reaches stderr" || fail "wrapper: no stderr reason"
payload 'ssh gpu1 "CUDA_VISIBLE_DEVICES=0 python x.py"' | DREAMTEAM_AGENT_ID=luna-refurb@jp DREAMTEAM_CONFIG="$TMP/warn.json" bash "$W" 2>/dev/null
check "$?" 0 "wrapper: warn allows (exit 0)"
payload 'ssh gpu1 "CUDA_VISIBLE_DEVICES=0 python x.py"' | DREAMTEAM_AGENT_ID=orchestrator-fixture DREAMTEAM_CONFIG="$E" bash "$W" 2>/dev/null
check "$?" 0 "wrapper: a non-teammate identity fails open"
payload 'ls -la' | DREAMTEAM_AGENT_ID=luna-refurb@jp DREAMTEAM_CONFIG="$E" bash "$W" 2>/dev/null
check "$?" 0 "wrapper: an ordinary command never reaches python (pre-filter)"
payload 'docker run --rm --gpus all -m 8g audit:latest' | DREAMTEAM_AGENT_ID=luna-refurb@jp DREAMTEAM_CONFIG="$E" bash "$W" 2>/dev/null
check "$?" 2 "wrapper: a docker --gpus launch reaches the decision through the pre-filter (enforce blocks it)"
echo 'not json' | DREAMTEAM_AGENT_ID=luna-refurb@jp DREAMTEAM_CONFIG="$E" bash "$W" 2>/dev/null
check "$?" 0 "wrapper: a malformed payload fails open"
# every command the detect checks above called a launch must reach the decision THROUGH the pre-filter (so the
# pre-filter stays a superset of detect), and every non-launch must pass; luna-refurb holds no card here
np=0; bad=""
while IFS= read -r -d '' c; do
  np=$((np + 1)); payload "$c" | DREAMTEAM_AGENT_ID=luna-refurb@jp DREAMTEAM_CONFIG="$E" bash "$W" 2>/dev/null
  r=$?; [ "$r" = 2 ] || [ "$c" = 'dreamteam gpu run --card gpu1:0 -- python x.py' ] || bad="$bad | $r: ${c%%$'\n'*}"
done < "$TMP/positives"
check "${bad:-none}" none "wrapper: all $np detected launches are blocked through the pre-filter (enforce, no claim)"
nn=0; bad=""
while IFS= read -r -d '' c; do
  nn=$((nn + 1)); payload "$c" | DREAMTEAM_AGENT_ID=luna-refurb@jp DREAMTEAM_CONFIG="$E" bash "$W" 2>/dev/null
  r=$?; [ "$r" = 0 ] || bad="$bad | $r: ${c%%$'\n'*}"
done < "$TMP/negatives"
check "${bad:-none}" none "wrapper: all $nn non-launches pass (reads, edits, heredocs, CPU jobs)"

# ── 8. run: the launch each host form builds (dry run) ───────────────────────────────────────────
fresh
claim familiar:0 --lane morpheus-gems --until 2h --peak-ram 3000 --peak-vram 3000 --protected >/dev/null
claim katana:0 --lane reverie-gems --until 2h --peak-ram 5000 --peak-vram 4096 >/dev/null
claim gpu1:1 --lane drift-gems --until 2h --peak-ram 2878 --peak-vram 3000 >/dev/null
out=$(G morpheus-gems@jp run --card familiar:0 --dry-run -- python train.py 2>&1)
case "$out" in *safe_run.sh*"--protected 3600M python train.py"*) pass "run familiar: safe_run --protected with the claim's cap" ;; *) fail "familiar form: $out" ;; esac
case "$out" in *"GPU_PROT_MIN_AVAIL_MB=6144"*"CUDA_VISIBLE_DEVICES=0"*) pass "run familiar: thresholds and the card come from fleet.json" ;; *) fail "familiar env: $out" ;; esac
out=$(G reverie-gems@jp run --card katana:0 --dry-run -- python ssl.py 2>&1)
case "$out" in *"GUEST_MAX_MEM_MB=12288 GUEST_MAX_GPU_MIB=9216 GUEST_HEADROOM_MB=4096"*"--mem 6000M --gpu-mem 4.00"*) pass "run katana: guest_run with katana's budget and the claim's caps" ;; *) fail "guest form: $out" ;; esac
out=$(G drift-gems@jp run --card gpu1:1 --name g1-S3-test --dry-run -- bash tools/run_exp.sh 2>&1)
case "$out" in *remote_run.sh*"--gpu 1 --cap 3454M --name g1-S3-test"*) pass "run gpu1: remote_run with the card index and cap" ;; *) fail "remote form: $out" ;; esac
check "$(rc G luna-refurb@jp run --card gpu1:1 --dry-run -- python x.py)" 77 "run: a lane that does not hold the card is refused (77)"
check "$(rc G drift-gems@jp run --card gpu1:0 --dry-run -- python x.py)" 77 "run: an unclaimed card is refused (77)"
check "$(rc G drift-gems@jp run --card gpu1:1 --peak-ram 9000 --dry-run -- python x.py)" 75 "run: a peak above the claim re-runs the pair rule (9000 + 1536 > 10444)"

probe_fixture gpu1 1 9500 10240 python 9400
check "$(rc G drift-gems@jp run --card gpu1:1 --dry-run -- python x.py)" 75 "run: live VRAM refuses a card another process fills (9500 of 10240 used)"
out=$(G drift-gems@jp run --card gpu1:1 --dry-run -- python x.py 2>&1)
case "$out" in *"in use: 4242 9400MiB python"*) pass "run: the live-VRAM refusal names what holds the card" ;; *) fail "live VRAM refusal text: $out" ;; esac
probe_fixture gpu1 1 0 10240
fresh
check "$(claim familiar:0 --lane morpheus-gems --until 2h --peak-ram 3000 --peak-vram 6000)" 75 "residents: familiar:0's services leave 10240 - 1024 - 3406 = 5810 MiB claimable (6000 refused)"
check "$(claim familiar:0 --lane morpheus-gems --until 2h --peak-ram 3000 --peak-vram 5800)" 0 "residents: 5800 MiB fits beside them"
filters=$(cd "$ROOT/scripts/lib" && python3 -c '
import gpu_fleet as g
res = [{"match": "llama-server"}]
apps = [{"name": "renderD128 --crashpad-handler-pid=1 --enable-crash-reporter", "used_mib": "991"},
        {"name": "/opt/llama.cpp/build/bin/llama-server", "used_mib": "3026"},
        {"name": "python", "used_mib": "1302"}, {"name": "python", "used_mib": "40"}]
print(",".join(x["name"] for x in g.unclaimed_use(apps, res)))')
check "$filters" "python" "board: a Chromium GPU process and a resident service are not 'in use, no claim'; a 1.3 GB python job is, a 40 MiB one is not"
labels=$(cd "$ROOT/scripts/lib" && python3 -c '
import gpu_fleet as g
names = ["/opt/brave.com/brave/brave --type=gpu-process --render-node-override=/dev/dri/renderD128 --crashpad-handler-pid=7",
         "/usr/bin/gnome-control-center", "python", "[Not Found]", ""]
print(",".join(g.proc_label(n) for n in names))')
check "$labels" "brave,gnome-control-center,python,[Not Found],?" "board: a process is labelled by its program, not by the tail of a Chromium command line (renderD128 --crashpad…)"

# ── 9. safe_run.sh: the familiar form's live admission (stubbed meminfo, systemd-run and choom) ───
S="$TMP/stub"; mkdir -p "$S"
printf '#!/bin/sh\necho "systemd-run $*"\n' > "$S/systemd-run"; printf '#!/bin/sh\nexec "$@"\n' > "$S/choom"
chmod +x "$S"/*
mi() { printf 'MemTotal: 32000000 kB\nMemAvailable: %s kB\nSwapTotal: 16000000 kB\nSwapFree: %s kB\n' "$1" "$2" > "$TMP/meminfo"; }
SR="$ROOT/scripts/gpu/safe_run.sh"
mi 3072000 16000000; check "$(GPU_MEMINFO="$TMP/meminfo" GPU_ONE_HEAVY=0 PATH="$S:$PATH" bash "$SR" 2G true >/dev/null 2>&1; echo $?)" 75 "safe_run: MemAvailable 3000 MB < 2G + 2 GB is refused (75)"
mi 9216000 16000000; out=$(GPU_MEMINFO="$TMP/meminfo" GPU_ONE_HEAVY=0 PATH="$S:$PATH" bash "$SR" 2G true 2>/dev/null)
case "$out" in *"MemoryMax=2G -p MemorySwapMax=0"*"-n 500"*) pass "safe_run: admitted into a capped, no-swap, +500 scope" ;; *) fail "safe_run launch: $out" ;; esac
mi 9216000 6400000; check "$(GPU_MEMINFO="$TMP/meminfo" GPU_ONE_HEAVY=0 PATH="$S:$PATH" bash "$SR" --protected 2G true >/dev/null 2>&1; echo $?)" 75 "safe_run --protected: swap at 60% is refused"
mi 9216000 6400000; check "$(GPU_MEMINFO="$TMP/meminfo" GPU_ONE_HEAVY=0 GPU_PROT_MAX_SWAP_PCT=70 PATH="$S:$PATH" bash "$SR" --protected 2G true >/dev/null 2>&1; echo $?)" 0 "safe_run --protected: the swap threshold comes from env (fleet.json)"

# ── 10. remote_run.sh: preflight, run-exists, floor, and the exact detached launch ────────────────
R="$ROOT/scripts/gpu/remote_run.sh"; RS="$TMP/rstub"; mkdir -p "$RS"; REC="$TMP/rec"
printf '#!/bin/sh\nexit 0\n' > "$RS/nvidia-smi"; printf '#!/bin/sh\nexit 1\n' > "$RS/nvidia-smi-bad"
printf '#!/bin/sh\necho no\n' > "$RS/loginctl"
printf '#!/bin/sh\n[ "$1 $2" = "-n true" ] && exit 0\necho "sudo $*" >> %s\n' "$REC" > "$RS/sudo"
printf '#!/bin/sh\nexec "$@"\n' > "$RS/setsid"; printf '#!/bin/sh\nexec "$@"\n' > "$RS/nohup"
printf '#!/bin/sh\necho "systemd-inhibit $*" > %s\n' "$REC" > "$RS/systemd-inhibit"
chmod +x "$RS"/*
check "$(GPU_NVIDIA_SMI="$RS/nvidia-smi-bad" PATH="$RS:$PATH" bash "$R" --gpu 1 --cap 2G --name t --log "$TMP/r/t.log" -- true >/dev/null 2>&1; echo $?)" 5 "remote_run: a failed nvidia-smi preflight exits 5"
mkdir -p "$TMP/r"; : > "$TMP/r/exists.log"
check "$(GPU_NVIDIA_SMI="$RS/nvidia-smi" PATH="$RS:$PATH" bash "$R" --gpu 1 --cap 2G --name x --log "$TMP/r/exists.log" -- true >/dev/null 2>&1; echo $?)" 17 "remote_run: an existing run log exits 17"
check "$(GPU_NVIDIA_SMI="$RS/nvidia-smi" GPU_DISK_FLOOR_GB=999999 PATH="$RS:$PATH" bash "$R" --gpu 1 --cap 2G --name f --log "$TMP/r/f.log" -- true >/dev/null 2>&1; echo $?)" 75 "remote_run: below the disk floor exits 75"
GPU_NVIDIA_SMI="$RS/nvidia-smi" GPU_DISK_FLOOR_GB=0 PATH="$RS:$PATH" bash "$R" --gpu 1 --cap 3454M --name ok --log "$TMP/r/ok.log" -- python train.py >/dev/null 2>&1
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$REC" ] && break; sleep 0.1; done
rec=$(cat "$REC" 2>/dev/null)
case "$rec" in *"--what=sleep"*"sudo -n systemd-run --scope"*"MemoryMax=3454M -p MemorySwapMax=0"*"env CUDA_VISIBLE_DEVICES=1"*"python train.py"*) pass "remote_run: sleep lock + a system scope (no lingering) + the card, in that order" ;; *) fail "remote_run launch: $rec" ;; esac

# ── 11. the call watcher: a stand-in camera (never the real one), OBS vs a second reader ───────────
CW="$ROOT/scripts/gpu/callwatch.sh"; C="$TMP/cam"; mkdir -p "$C"; : > "$C/video9"
DS="$TMP/dockstub"; mkdir -p "$DS"; DREC="$TMP/docker.rec"; : > "$DREC"
cat > "$DS/docker" <<STUB
#!/usr/bin/env bash
case "\$1" in
  ps) printf 'gpu-box\nweb-box\n' ;;
  inspect) case "\$*" in *"{{.Name}}"*) echo "/runtime-box" ;; *) [ "\${@: -1}" = gpu-box ] && echo '[{"Driver":"nvidia","Count":-1}]' || echo null ;; esac ;;
  pause|unpause|kill) echo "\$1 \$2" >> "$DREC" ;;
esac
STUB
chmod +x "$DS/docker"
# a GPU compute pid (4711) whose cgroup is a docker scope: a container started with --runtime=nvidia (no DeviceRequests)
mkdir -p "$C/proc/4711"; echo "0::/system.slice/docker-$(printf 'ab%.0s' {1..32}).scope" > "$C/proc/4711/cgroup"
echo "4711, 6000" > "$DS/apps"; echo 4000 > "$DS/free"
cat > "$DS/nvidia-smi" <<SMI
#!/bin/sh
case "\$*" in
  *query-compute-apps=pid,used_memory*) cat "$DS/apps" ;;
  *query-compute-apps=pid*) cut -d, -f1 "$DS/apps" ;;
  *query-gpu=memory.free*) cat "$DS/free" ;;
esac
SMI
chmod +x "$DS/nvidia-smi"
cw() { CALLWATCH_DEVS="$C/video9" CALLWATCH_PAUSE="$C/pause" CALLWATCH_STATE="$C/state" CALLWATCH_LOG="$C/log" \
       CALLWATCH_CALM_S=0 CALLWATCH_DOCKER="$DS/docker" CALLWATCH_NVIDIA_SMI="$DS/nvidia-smi" CALLWATCH_CGROUP_ROOT="$C/proc" \
       bash "$CW" --once; }
# the stand-in OBS: ONE process whose comm is "obs" holding the device (prctl PR_SET_NAME). A copy of
# sleep named obs does not work here: sleep is a multi-call coreutils binary, and `obs` exits at once
# with "unknown program" -- which made this negative control vacuous until it was perturbed (2026-09-29).
python3 -c 'import ctypes, sys, time; ctypes.CDLL(None).prctl(15, b"obs", 0, 0, 0); f = open(sys.argv[1]); time.sleep(60)' "$C/video9" & OBSP=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do [ "$(cat /proc/$OBSP/comm 2>/dev/null)" = obs ] && break; sleep 0.1; done
[ "$(cat /proc/$OBSP/comm 2>/dev/null)" = obs ] && pass "callwatch fixture: the stand-in OBS runs, holding the device, comm obs" || fail "stand-in OBS did not start"
cw; [ ! -e "$C/pause" ] && pass "callwatch: OBS alone holding the camera is NOT a call (no pause)" || fail "callwatch paused on OBS alone"
sleep 60 3<"$C/video9" & CALLP=$!; sleep 0.3
cw; head -c 9 "$C/pause" 2>/dev/null | grep -qx callwatch && pass "callwatch: a second, non-OBS reader is a call: the pause file appears (ours)" || fail "no pause on a call"
grep -qx "pause gpu-box" "$DREC" && ! grep -q "web-box" "$DREC" && pass "callwatch: only the GPU container is docker-paused" || fail "docker pause: $(cat "$DREC")"
grep -qx "kill runtime-box" "$DREC" && ! grep -qx "pause runtime-box" "$DREC" && pass "callwatch: a container holding 6000 MiB (found via its pid, no DeviceRequests) is KILLED on a call: a paused one keeps its VRAM" || fail "heavy container not killed: $(cat "$DREC")"
kill $CALLP; wait $CALLP 2>/dev/null
cw; [ -e "$C/pause" ] && pass "callwatch: the call ended, but the pause holds for the calm period" || fail "cleared with no calm"
cw; [ ! -e "$C/pause" ] && pass "callwatch: after the calm period our pause file is removed" || fail "pause not cleared"
grep -qx "unpause gpu-box" "$DREC" && ! grep -qx "unpause runtime-box" "$DREC" && pass "callwatch: only the container it paused is unpaused (not the killed one)" || fail "docker unpause: $(cat "$DREC")"
echo "manual pause by the lead" > "$C/pause"; : > "$DREC"
sleep 60 3<"$C/video9" & CALLP=$!; sleep 0.3; cw; kill $CALLP; wait $CALLP 2>/dev/null; cw; cw
[ "$(cat "$C/pause")" = "manual pause by the lead" ] && pass "callwatch: a pause file it did not write is never touched or removed" || fail "foreign pause file changed"
kill $OBSP; wait $OBSP 2>/dev/null
: > "$DREC"; rm -f "$C/state" "$C/state.containers" "$C/pause"; echo 300 > "$DS/free"
cw; grep -qx "kill runtime-box" "$DREC" && pass "callwatch: with no call, free VRAM 300 < 1024 MiB kills the biggest GPU container (JP's desktop first)" || fail "low-VRAM kill: $(cat "$DREC")"
: > "$DREC"; echo 800 > "$DS/free"
cw; grep -qx "kill runtime-box" "$DREC" && pass "callwatch: 800 MiB free is below the 1 GiB line (morpheus 09-29: a 512 line fired only at 189 MiB)" || fail "800 MiB not killed: $(cat "$DREC")"
: > "$DREC"; echo 1100 > "$DS/free"
cw; [ ! -s "$DREC" ] && pass "callwatch: 1100 MiB free is above the line: nothing is killed" || fail "killed above the line: $(cat "$DREC")"
: > "$DREC"; echo 4000 > "$DS/free"
cw; [ ! -s "$DREC" ] && pass "callwatch: ample free VRAM and no call touch nothing (negative control)" || fail "acted with no call: $(cat "$DREC")"

# ── _install over ssh: content-addressed and idempotent ─────────────────────────────────────────────
# ha 2026-12-15: `[ -f f ] || cat > f.part && mv f.part f` parses as `([ -f f ] || cat) && mv`, so once
# remote_run.sh was on a host every later `run` there was REFUSED (mv: cannot stat …part). The dry run never
# calls _install, and the stub ssh above never runs the command, so nothing saw it. This stub runs it.
# The stub runs the command in $ISH (bash, or a POSIX sh), with HOME and PATH of the test's choosing, and with
# stdin cut to $ITRUNC bytes when that is set (a transfer that ends early but cleanly: cat still exits 0).
mkdir -p "$TMP/issh" "$TMP/nocp"
cat > "$TMP/issh/ssh" <<'STUB'
#!/usr/bin/env bash
for a; do last="$a"; done
if [ -n "${ITRUNC:-}" ]; then head -c "$ITRUNC" | HOME="$IHOME" PATH="${IPATH:-$PATH}" exec "$ISH" -c "$last"
else HOME="$IHOME" PATH="${IPATH:-$PATH}" exec "$ISH" -c "$last"; fi
STUB
chmod +x "$TMP/issh/ssh"
for t in cat mv; do printf '#!/bin/sh\necho "%s was called" >&2; exit 1\n' "$t" > "$TMP/nocp/$t"; chmod +x "$TMP/nocp/$t"; done
inst() { IHOME="$IH" ISH="${ISH:-bash}" DREAMTEAM_GPU_SSH="$TMP/issh/ssh" python3 - "$ROOT" <<'PY' 2>&1
import sys
sys.path.insert(0, sys.argv[1] + "/scripts/lib")
import gpu_fleet
try:
    print("OK", gpu_fleet._install("h", "remote_run.sh"))
except gpu_fleet.Refused as e:
    print("REFUSED", e)
PY
}
SRC="$ROOT/scripts/gpu/remote_run.sh"; SHA8="$(sha256sum < "$SRC" | cut -c1-8)"
for ISH in bash sh; do
  command -v "$ISH" >/dev/null || { fail "_install: no $ISH to test with"; continue; }
  # a HOME with a space in it (xreview #425 r2 #1): quoted throughout, and the whole path comes back
  export ISH; IH="$TMP/i home-$ISH"; mkdir -p "$IH"; D="$IH/.local/lib/dreamteam-gpu"; F="$D/remote_run.sh.$SHA8"
  o=$(inst); [ "$o" = "OK $F" ] && pass "_install ($ISH): the first run installs, and returns the whole path (HOME with a space)" || fail "_install ($ISH) first: $o"
  cmp -s "$F" "$SRC" && pass "_install ($ISH): the installed copy is byte-identical" || fail "_install ($ISH): installed copy differs"
  # reuse, proven: cat and mv fail if called (a helper that rewrote every time would pass a plain second call)
  o=$(IPATH="$TMP/nocp:$PATH" inst); case "$o" in OK*) pass "_install ($ISH): a second run reuses the copy (no cat, no mv)" ;; *) fail "_install ($ISH) reuse: $o" ;; esac
  # a poisoned copy (wrong bytes under the right name) is repaired, not trusted
  printf 'truncated' > "$F"; o=$(inst)
  case "$o" in OK*) cmp -s "$F" "$SRC" && pass "_install ($ISH): a corrupt existing copy is replaced" || fail "_install ($ISH): corrupt copy kept" ;; *) fail "_install ($ISH) repair: $o" ;; esac
  # a transfer that ends early is refused and never published: the good copy stays, no temp is left
  rm -f "$F"; o=$(ITRUNC=100 inst)
  case "$o" in REFUSED*) pass "_install ($ISH): a truncated transfer is refused" ;; *) fail "_install ($ISH) truncated: $o" ;; esac
  [ ! -e "$F" ] && pass "_install ($ISH): a truncated transfer publishes nothing" || fail "_install ($ISH): truncated body published"
  [ -z "$(ls -A "$D" 2>/dev/null)" ] && pass "_install ($ISH): no temp file is left behind" || fail "_install ($ISH): left $(ls -A "$D")"
  o=$(inst); case "$o" in OK*) pass "_install ($ISH): the next good transfer installs" ;; *) fail "_install ($ISH) after truncation: $o" ;; esac
  # not a regular file at the destination (xreview #425 r2 #2): `mv t dir` would move INTO it; refused, nothing left
  for kind in dir dirlink; do
    rm -rf "$F"; mkdir -p "$TMP/elsewhere-$ISH"
    [ "$kind" = dir ] && mkdir "$F" || ln -s "$TMP/elsewhere-$ISH" "$F"
    o=$(inst)
    case "$o" in *"not a regular file"*) pass "_install ($ISH): a $kind at the destination is refused" ;; *) fail "_install ($ISH) $kind: $o" ;; esac
    [ -z "$(ls -A "$TMP/elsewhere-$ISH")" ] && [ -z "$(ls -A "$D" | grep -v "^remote_run.sh.$SHA8\$")" ] \
      && pass "_install ($ISH): nothing written into or beside the $kind" || fail "_install ($ISH) $kind left files"
    [ "$kind" = dir ] && rmdir "$F" || rm -f "$F"
  done
  # a session dropped mid-transfer (xreview #425 r3): the shell gets TERM while cat is still reading, the way
  # sshd signals the session; the trap removes the temp. The stub cat records the shell's pid and its own.
  mkdir -p "$TMP/slowcat"; PIDF="$TMP/slowcat/pids-$ISH"; rm -f "$PIDF"
  printf '#!/bin/sh\necho "$PPID $$" > "$IPIDF"; exec sleep 30\n' > "$TMP/slowcat/cat"; chmod +x "$TMP/slowcat/cat"
  ( IPATH="$TMP/slowcat:$PATH" IPIDF="$PIDF" inst > "$TMP/slowcat/out-$ISH" ) &
  bg=$!; for _ in $(seq 50); do [ -s "$PIDF" ] && break; sleep 0.1; done
  if [ -s "$PIDF" ]; then
    read -r shpid catpid < "$PIDF"
    [ -n "$(ls -A "$D" 2>/dev/null)" ] && pass "_install ($ISH): mid-transfer, the temp file exists (control)" || fail "_install ($ISH): no temp mid-transfer"
    kill -TERM "$shpid"; kill "$catpid"; wait "$bg" 2>/dev/null
    grep -q REFUSED "$TMP/slowcat/out-$ISH" && pass "_install ($ISH): an interrupted transfer is refused" || fail "_install ($ISH) interrupted: $(cat "$TMP/slowcat/out-$ISH")"
    [ -z "$(ls -A "$D" 2>/dev/null)" ] && pass "_install ($ISH): an interrupted transfer leaves no temp file" || fail "_install ($ISH): interrupted left $(ls -A "$D")"
  else
    kill "$bg" 2>/dev/null; fail "_install ($ISH): the slow cat never started"
  fi
done
unset ISH

# ── 9. a dead card (Flow eb9d9f0e): the REAL fleet.json ─────────────────────────────────────────────
# gpu1's 03:00.0 P102 fell off the PCI bus on 12-25 01:57 and a warm reboot (12-27 07:28) did not bring it back.
# CUDA then numbers the surviving 04:00.0 card 0, so the fleet's static index 1 sent runs to a device that is not there.
unset DREAMTEAM_GPU_FLEET
fresh
out=$(G "$ORCH" claim gpu1:0 --lane drift-gems --until 2h --peak-ram 2000 --peak-vram 2000 --dry-run 2>&1); r=$?
case "$r:$out" in 75:*"off the PCI bus"*) pass "dead card: a compute claim on gpu1:0 is refused with the reason" ;; *) fail "dead card compute: rc=$r $out" ;; esac
out=$(G "$ORCH" claim gpu1:0 --lane drift-gems --until 2h --peak-ram 2000 --peak-vram 2000 --vulkan --dry-run 2>&1); r=$?
case "$r:$out" in 75:*"no Vulkan"*) pass "dead card: a --vulkan claim is refused too (caps.vulkan false)" ;; *) fail "dead card vulkan: rc=$r $out" ;; esac
out=$(G "$ORCH" claim familiar:xpu0 --lane drift-gems --until 2h --peak-ram 1000 --peak-vram 1000 --vulkan --dry-run 2>&1); r=$?
check "$r" 0 "control: a --vulkan claim on a compute-blocked card that HAS Vulkan (familiar:xpu0) is still admitted"
claim gpu1:1 --lane drift-gems --until 2h --peak-ram 2878 --peak-vram 3000 >/dev/null
probe_fixture gpu1 0 0 10240                    # the real gpu1 now: 04:00.0 at index 0 (the pair-fleet probe had it at 1)
out=$(G drift-gems@jp run --card gpu1:1 --name g1-live --dry-run -- bash tools/run_exp.sh 2>&1)
case "$out" in *remote_run.sh*"--gpu 0 "*) pass "the surviving gpu1 card (04:00.0) launches as CUDA index 0" ;; *) fail "gpu1:1 index: $out" ;; esac
# a claim made while the card was healthy (the pair fixture), run after fleet.json marks it dead (the real fleet)
DREAMTEAM_GPU_FLEET="$TMP/fleet-pair.json" G "$ORCH" claim gpu1:0 --lane reverie-gems --until 2h --peak-ram 2000 --peak-vram 2000 >/dev/null 2>&1
out=$(G reverie-gems@jp run --card gpu1:0 --vulkan --dry-run -- bash tools/run_exp.sh 2>&1); r=$?
case "$r:$out" in 75:*"no Vulkan"*) pass "an older claim on the dead card cannot run Vulkan either (run's own check)" ;; *) fail "run vulkan on dead: rc=$r $out" ;; esac
out=$(G reverie-gems@jp run --card gpu1:0 --dry-run -- bash tools/run_exp.sh 2>&1); r=$?
case "$r:$out" in 75:*"cannot run compute"*) pass "an older claim on the dead card cannot run compute (control: the existing check)" ;; *) fail "run compute on dead: rc=$r $out" ;; esac
# inventory --check matches each card to nvidia-smi by its PCI address, so a renumbered or vanished card is caught
gpu_probe() {  # gpu_probe <host> <line>...: the probe output with exactly these GPU lines
  local h=$1; shift; { printf '%s\n' "$@"; echo "MEM,9000000,0,0"; echo "LANE,OK,0"; echo "RESV,OK,0"; echo "DISK,/,50"; echo "PAUSE,0"; } > "$PROBES/$h.probe"
}
gpu_probe gpu1 "GPU,0,00000000:04:00.0,0,10240,0"
out=$(G "$ORCH" inventory --check gpu1 2>&1); r=$?
case "$r:$out" in 0:*"no drift"*) pass "inventory --check: the real gpu1 (04:00.0 at index 0) shows no drift" ;; *) fail "check ok: rc=$r $out" ;; esac
gpu_probe gpu1 "GPU,1,00000000:04:00.0,0,10240,0"
out=$(G "$ORCH" inventory --check gpu1 2>&1); r=$?
case "$r:$out" in 1:*"INDEX DRIFT gpu1:1"*"index 1"*) pass "inventory --check: a card at another CUDA index than fleet.json says is DRIFT" ;; *) fail "check index: rc=$r $out" ;; esac
gpu_probe gpu1 "GPU,0,00000000:05:00.0,0,10240,0"
out=$(G "$ORCH" inventory --check gpu1 2>&1); r=$?
case "$r:$out" in 1:*"ABSENT gpu1:1"*"04:00.0"*) pass "inventory --check: a card whose PCI address nvidia-smi does not list is ABSENT" ;; *) fail "check absent: rc=$r $out" ;; esac

# ── 9b. the live CUDA index comes from the card's PCI address (row 8b5f1d55, dt#791's follow-up) ─────────────────
# fleet.json's index is a snapshot: CUDA renumbers when a card leaves or returns. Admission, the board and the launch
# read the index nvidia-smi gives the card's pci NOW. The real fleet: gpu1:1 (04:00.0) at index 0.
# 03:00.0 comes back and takes index 0, full; the claimed 04:00.0 is now index 1, empty
gpu_probe gpu1 "GPU,0,00000000:03:00.0,9500,10240,0" "GPU,1,00000000:04:00.0,0,10240,0"
out=$(G drift-gems@jp run --card gpu1:1 --name g1-renum --dry-run -- bash tools/run_exp.sh 2>&1); r=$?
case "$r:$out" in 0:*remote_run.sh*"--gpu 1 "*) pass "renumbered: gpu1:1 (04:00.0, now index 1) launches as --gpu 1, its live VRAM read at index 1" ;; *) fail "renumbered launch: rc=$r $out" ;; esac
# the other way round: 04:00.0 (index 1) is full, 03:00.0 (index 0) is empty: the refusal reads the claimed card
gpu_probe gpu1 "GPU,0,00000000:03:00.0,0,10240,0" "GPU,1,00000000:04:00.0,9500,10240,0" "APP,00000000:04:00.0,4242,9400,python"
out=$(G drift-gems@jp run --card gpu1:1 --dry-run -- bash tools/run_exp.sh 2>&1); r=$?
case "$r:$out" in 75:*"in use: 4242 9400MiB python"*) pass "renumbered: live VRAM is read at the card's pci (04:00.0 full), not at fleet.json's index 0" ;; *) fail "renumbered vram: rc=$r $out" ;; esac
b=$(G "$ORCH" board --json 2>/dev/null | python3 -c 'import json,sys; c=[x for x in json.load(sys.stdin)["cards"] if x["card"]=="gpu1:1"][0]; print(c["used_mib"], [a["pid"] for a in c["apps"]])')
check "$b" "9500 ['4242']" "renumbered: the board shows gpu1:1's own VRAM and process (04:00.0 at index 1)"
# 04:00.0 is not listed while nvidia-smi answers: the card is off the bus, so nothing launches on whatever has its old index
gpu_probe gpu1 "GPU,0,00000000:03:00.0,0,10240,0"
out=$(G drift-gems@jp run --card gpu1:1 --dry-run -- bash tools/run_exp.sh 2>&1); r=$?
case "$r:$out" in 75:*"lists no GPU at 04:00.0"*) pass "absent: a run on a card whose pci nvidia-smi does not list is refused, never sent to another card's index" ;; *) fail "absent run: rc=$r $out" ;; esac
b=$(G "$ORCH" board --json 2>/dev/null | python3 -c 'import json,sys; c=[x for x in json.load(sys.stdin)["cards"] if x["card"]=="gpu1:1"][0]; print(c["used_mib"], c.get("cuda_index"))')
check "$b" "None None" "absent: the board shows no VRAM for a card nvidia-smi does not list (not 03:00.0's)"
# controls: the real layout launches at index 0; a host whose nvidia-smi gives no GPU line falls back to fleet.json
gpu_probe gpu1 "GPU,0,00000000:04:00.0,0,10240,0"
out=$(G drift-gems@jp run --card gpu1:1 --dry-run -- bash tools/run_exp.sh 2>&1); r=$?
case "$r:$out" in 0:*"--gpu 0 "*) pass "control: the real gpu1 (04:00.0 at index 0) launches as --gpu 0" ;; *) fail "control real: rc=$r $out" ;; esac
# dt#803 r1 row 1: a launch never falls back to fleet.json's snapshot index. When nvidia-smi on the host cannot be
# read (no GPU rows, or the probe's 12 s ran out on a loaded host while the launch's own ssh still gets through), the
# CUDA index of a card with a pci is unknown, so run refuses; the board keeps its fallback (it only shows)
gpu_probe gpu1
out=$(G drift-gems@jp run --card gpu1:1 --dry-run -- bash tools/run_exp.sh 2>&1); r=$?
case "$r:$out" in 75:*"cannot read nvidia-smi on gpu1"*) pass "no nvidia-smi rows: run refuses (the CUDA index is unknown), never launches at fleet.json's snapshot index" ;; *) fail "run unreadable: rc=$r $out" ;; esac
b=$(G "$ORCH" board --json 2>/dev/null | python3 -c 'import json,sys; c=[x for x in json.load(sys.stdin)["cards"] if x["card"]=="gpu1:1"][0]; print(c.get("cuda_index"))')
check "$b" "0" "no nvidia-smi rows: the board still shows fleet.json's index (it only shows)"
# r1 row 4a: one probe per run, so the VRAM read and the launch see the same numbering (C9)
gpu_probe gpu1 "GPU,0,00000000:04:00.0,0,10240,0"; rm -f "$PROBES/gpu1.seq"
G drift-gems@jp run --card gpu1:1 --dry-run -- bash tools/run_exp.sh >/dev/null 2>&1
check "$(grep -c '^PROBE' "$PROBES/gpu1.seq" 2>/dev/null)" "1" "one nvidia-smi probe per run: VRAM check and launch index come from the same read"
# r1 rows 3 and 4b: a fleet pci written with a domain or in upper case, and an upper-case nvidia-smi bus, still match
python3 - "$ROOT/gpu/fleet.json" "$TMP/fleet-dom.json" "$TMP/fleet-hex.json" <<'PY'
import json, sys
f = json.load(open(sys.argv[1])); f["cards"]["gpu1:1"]["pci"] = "0000:04:00.0"; json.dump(f, open(sys.argv[2], "w"))
f["cards"]["gpu1:1"]["pci"] = "0a:00.0"; json.dump(f, open(sys.argv[3], "w"))   # fleet lower case, nvidia-smi upper
PY
out=$(DREAMTEAM_GPU_FLEET="$TMP/fleet-dom.json" G drift-gems@jp run --card gpu1:1 --dry-run -- bash tools/run_exp.sh 2>&1); r=$?
case "$r:$out" in 0:*"--gpu 0 "*) pass "a fleet pci with a domain (lspci -D form) matches nvidia-smi's bus" ;; *) fail "domain run: rc=$r $out" ;; esac
out=$(DREAMTEAM_GPU_FLEET="$TMP/fleet-dom.json" G "$ORCH" inventory --check gpu1 2>&1); r=$?
case "$r:$out" in 0:*"no drift"*) pass "inventory --check: a fleet pci with a domain is not ABSENT" ;; *) fail "domain check: rc=$r $out" ;; esac
gpu_probe gpu1 "GPU,0,00000000:0A:00.0,0,10240,0"
out=$(DREAMTEAM_GPU_FLEET="$TMP/fleet-hex.json" G drift-gems@jp run --card gpu1:1 --dry-run -- bash tools/run_exp.sh 2>&1); r=$?
case "$r:$out" in 0:*"--gpu 0 "*) pass "an upper-case hex bus (0A:00.0) from nvidia-smi matches the fleet's pci" ;; *) fail "hex run: rc=$r $out" ;; esac
# r1 row 2: the guard maps CUDA_VISIBLE_DEVICES=N to the card whose fleet.json index is N, not the card NAMED host:N
# (on the real fleet index 0 is gpu1:1 at 04:00.0; gpu1:0 is the dead card off the bus)
check "$(DREAMTEAM_AGENT_ID=x python3 "$LIB" detect 'ssh gpu1 "CUDA_VISIBLE_DEVICES=0 python x.py"' | jq -r '.cards | join(",")')" "gpu1:1" "detect: on the real fleet CUDA_VISIBLE_DEVICES=0 on gpu1 is gpu1:1 (index 0), not the dead gpu1:0"
check "$(DREAMTEAM_AGENT_ID=x python3 "$LIB" detect 'ssh gpu1 "CUDA_VISIBLE_DEVICES=1 python x.py"' | jq -r '.cards | join(",")')" "" "detect: on the real fleet gpu1 has no CUDA index 1: the process sees no GPU, not a launch"
probe_fixture gpu1 1 0 10240

echo ""
echo "test-gpu: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
