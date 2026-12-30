#!/usr/bin/env bash
# dreamteam — PERTURBATIONS for the GPU lane footprint, the host lock and the reservations (dreamteam #280 and
# #289): one mutation per rule, applied to a COPY of the tree, its suite run from the copy; every mutation must
# apply (an expression that changes nothing is a failure of this script, never a pass) and turn at least one case
# red. The table in the PR body is this script's output at the PR head.
#
#   bash tests/perturb-gpu-reservations.sh [tree]     # exit 0 iff every mutation applied and is red
#   PERTURB_ONLY='<ERE>' bash tests/perturb-gpu-reservations.sh   # only the mutations whose names match
#
# Not a test-*.sh: run.sh would run two suites once per mutation. Run it by hand before asking for a review.
set -u
SRC="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; TMP=$(mktemp -d -p "${TMPDIR:-$HOME/.cache/tmp}"); trap 'rm -rf -- "$TMP"' EXIT
# name@file@sed expression@suite  (the @ separator: expressions carry | and /)
MUT=(
  'subtraction-dropped@scripts/lib/gpu_fleet.py@s/^        eff_lim = lim - lane_mb$/        eff_lim = lim/@tests/test-gpu.sh'
  'asleep-admits@scripts/lib/gpu_fleet.py@s/^    if not p.get("reachable"):$/    if False:/@tests/test-gpu.sh'
  'lane-err-as-zero@scripts/lib/gpu_fleet.py@s/^    if p.get("lane_err"):$/    if False:/@tests/test-gpu.sh'
  'no-lane-line-admits@scripts/lib/gpu_fleet.py@s/^    if "lane_mb" not in p or "resv_mb" not in p:$/    if "resv_mb" not in p:/@tests/test-gpu.sh'
  'lock-failure-admits@scripts/lib/gpu_fleet.py@s/^        if line != "LOCKED":$/        if False:/@tests/test-gpu.sh'
  'ledger-before-hostlock-in-claim@scripts/lib/gpu_fleet.py@s/^    with HostLock(fleet, host), Ledger(write=not a.dry_run) as L:/    with Ledger(write=not a.dry_run) as L, HostLock(fleet, host):/@tests/test-gpu.sh'
  'ledger-before-hostlock-in-admit@scripts/lib/gpu_fleet.py@s/^    with HostLock(fleet, host), Ledger(write=True) as L:   # the lock spans the peak recheck/    with Ledger(write=True) as L, HostLock(fleet, host):   # the lock spans the peak recheck/@tests/test-gpu.sh'
  'sampler-failure-as-zero@scripts/lib/gpu_fleet.py@s/; else echo LANE,ERR; fi$/; else echo LANE,OK,0; fi/@tests/test-gpu.sh'
  'lanes-flag-ignored@scripts/lib/gpu_fleet.py@s/^    if not h.get("lanes"):$/    if True:/@tests/test-gpu.sh'
  'reservation-ignored@scripts/lib/gpu_fleet.py@s/^    total = p\["lane_mb"\] + p\["resv_mb"\]$/    total = p["lane_mb"]/@tests/test-gpu.sh'
  'no-resv-line-admits@scripts/lib/gpu_fleet.py@s/^    if "lane_mb" not in p or "resv_mb" not in p:$/    if "lane_mb" not in p:/@tests/test-gpu.sh'
  'resv-err-as-zero@scripts/lib/gpu_fleet.py@s/else echo "RESV,ERR"; fi$/else echo "RESV,OK,0"; fi/@tests/test-gpu.sh'
  'probe-started-expires@scripts/lib/gpu_fleet.py@s/if \[ "\$st" != 0 \] || \[ "\$((10#\$exp))" -gt "\$now" \]; then r=\$((r + 10#\$mb)); fi; done/if [ "$((10#$exp))" -gt "$now" ]; then r=$((r + 10#$mb)); fi; done/@tests/test-gpu.sh'
  'probe-mutates@scripts/lib/gpu_fleet.py@s/if \[ "\$st" != 0 \] || \[ "\$((10#\$exp))" -gt "\$now" \]; then r=\$((r + 10#\$mb)); fi; done/if [ "$st" != 0 ] || [ "$((10#$exp))" -gt "$now" ]; then r=$((r + 10#$mb)); else mv -f -- "$f" "$f.expired"; fi; done/@tests/test-gpu.sh'
  'probe-rule-call-dropped@scripts/lib/gpu_fleet.py@s/record_ok "\${mb:-}" "\${exp:-}" "\${ses:-}" "\${typ:-}" "\${st:-}" "\${rid:--}" "\${rag:--}" "\${rpid:--}" "\${rpst:--}" "\${extra:-}" || { ok=0; break; };/true;/@tests/test-gpu.sh'
  'probe-rule-block-dropped@scripts/lib/gpu_fleet.py@s/^    return PROBE.replace("__RULE__", record_rule().rstrip("\\n"))/    return PROBE.replace("__RULE__", "record_ok() { return 0; }")/@tests/test-gpu.sh'
  'probe-tombstones-unvalidated@scripts/lib/gpu_fleet.py@s/case "\$f" in \*.tmp) ok=0; break ;; esac; \[ -f "\$f" \]/case "$f" in *.tmp) ok=0; break ;; *.expired) continue ;; esac; [ -f "$f" ]/@tests/test-gpu.sh'
  'probe-symlink-entry-accepted@scripts/lib/gpu_fleet.py@s/\[ -L "\$f" \] \&\& { ok=0; break; }; stat -c %n -- "\$f"/stat -c %n -- "$f"/@tests/test-gpu.sh'
  'probe-dir-not-checked@scripts/lib/gpu_fleet.py@s/if dst=\$(stat -c %F -- "\$d" 2>\&1); then if \[ "\$dst" != directory \] || ! \[ -r "\$d" \] || ! \[ -x "\$d" \]; then ok=0; else/if dst=$(stat -c %F -- "$d" 2>\&1); then if false; then ok=0; else/@tests/test-gpu.sh'
  'probe-eacces-as-zero@scripts/lib/gpu_fleet.py@s/else case "\$dst" in \*"No such file or directory"\*) : ;; \*) ok=0 ;; esac; fi$/else :; fi/@tests/test-gpu.sh'
  'resv-line-dropped@scripts/lib/gpu_fleet.py@s/^if \[ "\$ok" = 1 \]; then echo "RESV,OK,\$r"; else echo "RESV,ERR"; fi$/true/@tests/test-gpu.sh'
  'gate-lock-not-taken@scripts/mem-gate.sh@s/^flock -w "\$HLOCK_WAIT" 9 || invalid/true || invalid/@tests/test-gates.sh'
  'gate-no-reservation@scripts/mem-gate.sh@s/^bash "\$RSV" add "\$PER_AGENT" 90 "\$SESSION" "\$ATYPE" --id "\$RID" --locked >\/dev\/null || invalid/true || invalid/@tests/test-gates.sh'
  'gate-reservations-not-subtracted@scripts/mem-gate.sh@s/^AVAIL=\$(( AVAIL - RESV_MB ))/AVAIL=$(( AVAIL - 0 ))/@tests/test-gates.sh'
  'gate-reserved-slots-uncounted@scripts/mem-gate.sh@s/^NAGENTS=\$(( 10#\$NAGENTS + RESV_N ))/NAGENTS=$(( 10#$NAGENTS + 0 ))/@tests/test-gates.sh'
  'id-not-random@scripts/mem-gate.sh@s/^RID=\$(od -An -tx1 -N16 \/dev\/urandom | tr -d .*$/RID="r-$$-$RANDOM"/@tests/test-gates.sh'
  'id-length-unchecked@scripts/mem-gate.sh@s/^{ \[ "\${#RID}" -eq 32 \] \&\& case "\$RID" in \*\[!0-9a-f\]\*) false ;; \*) true ;; esac; } || invalid/true || invalid/@tests/test-gates.sh'
  'entropy-status-ignored@scripts/mem-gate.sh@s/^set -uo pipefail$/set -u/@tests/test-gates.sh'
  'session-dir-unrecorded@scripts/mem-gate.sh@s/^if \[ -n "\$TPATH" \]; then bash "\$RSV" record-session/if false; then bash "$RSV" record-session/@tests/test-gates.sh'
  'id-not-stamped@scripts/mem-gate.sh@s/\.prompt = ("\[dreamteam reservation " + \$id + "\]\\n" + (\.prompt \/\/ ""))/.prompt = (.prompt \/\/ "")/@tests/test-gates.sh'
  'permission-decision-added@scripts/mem-gate.sh@s/{hookSpecificOutput: {hookEventName: "PreToolUse",$/{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "allow",/@tests/test-gates.sh'
  'start-not-locked@scripts/reservation.sh@s/^take_lock() {   # the host lock/take_lock() { return 0;   # the host lock/@tests/test-gates.sh'
  'read-unlocked@scripts/reservation.sh@s/^  \[ "\$LOCKED" = 1 \] \&\& return 0$/  return 0/@tests/test-gates.sh'
  'start-ignores-token@scripts/reservation.sh@s/if \[ "\$6" = counting \] \&\& \[ "\$3" = "\$ses" \] \&\& \[ "\$4" = "\$typ" \] \&\& \[ "\$5" = 0 \]; then/if [ "$6" = counting ] \&\& [ "$5" = 0 ]; then/@tests/test-gates.sh'
  'scan-deletes-malformed@scripts/reservation.sh@s/|| { echo "reservation: malformed \$1" >\&2; return 1; }/|| { rm -f -- "$1"; return 1; }/@tests/test-gates.sh'
  'validation-skipped-in-live@scripts/reservation.sh@s/^    if \[ "\$st" = 0 \]; then validate_all; prune; scan acc   # reap/    if [ "$st" = 0 ]; then enumerate; prune; scan acc   # reap/@tests/test-gates.sh'
  'validation-skips-tombstones@scripts/reservation.sh@s/enumerate; for f in "\${ENT\[.\]}"; do parse "\$f" || exit 1; done; }$/enumerate; for f in "${ENT[*]}"; do case "$f" in *.expired) continue ;; esac; parse "$f" || exit 1; done; }/@tests/test-gates.sh'
  'prune-before-validation@scripts/reservation.sh@s/^    if \[ "\$st" = 0 \]; then validate_all; prune; scan acc   # reap/    if [ "$st" = 0 ]; then enumerate; prune; validate_all; scan acc   # reap/@tests/test-gates.sh'
  'tombstones-read-after-scan@scripts/reservation.sh@0,/^    late_start "\$ses" "\$typ" "\$ag"      # tombstones BEFORE/s//    true   # tombstones BEFORE/@tests/test-gates.sh'
  'unreadable-dir-as-zero@scripts/reservation.sh@s/|| { echo "reservation: \$DIR is not a readable directory" >\&2; return 1; }/|| return 2/@tests/test-gates.sh'
  'eacces-as-never-existed@scripts/reservation.sh@s/^  echo "reservation: cannot reach \$DIR: \$st" >\&2; return 1$/  return 2/@tests/test-gates.sh'
  'started-expires@scripts/reservation.sh@s/^expired() { \[ "\$fst" = 0 \] \&\& /expired() { true \&\& /@tests/test-gates.sh'
  'tombstone-dropped@scripts/reservation.sh@s/^    if expired; then mv -f -- "\$f" "\$f.expired" || exit 1; continue; fi$/    if expired; then rm -f -- "$f" || exit 1; continue; fi/@tests/test-gates.sh'
  'tombstone-deleted-before-append@scripts/reservation.sh@s/^      printf '"'"'%s late start:/      rm -f -- "$f" || exit 1; printf '"'"'%s late start:/@tests/test-gates.sh'
  'leading-zero-accepted@scripts/reservation.sh@s/^valid() { case "\${1:-}" in '"'"''"'"'|\*\[!0-9\]\*|0\[0-9\]\*) return 1 ;; esac;/valid() { case "${1:-}" in '"'"''"'"'|*[!0-9]*) return 1 ;; esac;/@tests/test-gates.sh'
  'token-not-sanitised@scripts/reservation.sh@s/^san() { local s; s=\$(printf .*$/san() { printf "%s" "${1:--}"; }/@tests/test-gates.sh'
  'id-shape-unchecked-on-add@scripts/reservation.sh@0,/^    valid_id "\$id" || { echo "reservation: an id is 32 hex (or absent)" >\&2; exit 2; }/s//    true/@tests/test-gates.sh'
  'id-repeat-accepted@scripts/reservation.sh@s/\[ "\$fid" = "\$id" \] \&\& { echo "reservation: id \$id is already on the ledger" >\&2; exit 2; }/true/@tests/test-gates.sh'
  'replay-add-accepted@scripts/reservation.sh@s/^      seen_has "\$id" \&\& { echo "reservation: id \$id was released before (seen-set)" >\&2; exit 2; }$/      true/@tests/test-gates.sh'
  'replay-stop-accepted@scripts/reservation.sh@s/^    \[ "\$GOT_ID" = 1 \] \&\& seen_has "\$id" \&\& { echo "reservation: id \$id was released before: a replayed stop is refused" >\&2; exit 2; }$/    true/@tests/test-gates.sh'
  'stop-id-falls-back-to-class@scripts/reservation.sh@s/^      if \[ "\$GOT_ID" = 1 \]; then \[ "\$7" = "\$id" \] \&\& target="\$1"$/      if [ "$GOT_ID" = 1 ]; then [ "$7" = "$id" ] \&\& target="$1"; [ "$3" = "$ses" ] \&\& [ "$4" = "$typ" ] \&\& [ "$5" != 0 ] \&\& byclass="$1"/@tests/test-gates.sh'
  'seen-after-rm@scripts/reservation.sh@s/^      \[ "\$fid" != - \] \&\& seen_add "\$fid"   # the id is remembered BEFORE the rm/      true/@tests/test-gates.sh'
  'rm-unchecked-in-stop@scripts/reservation.sh@s/^      rm -f -- "\$target" || { echo "reservation: cannot release \$target" >\&2; exit 1; }$/      rm -f -- "$target"/@tests/test-gates.sh'
  'stop-dir-error-ignored@scripts/reservation.sh@s/^    dir_ok; case \$? in 1) exit 1 ;; 2) echo "reservation: no reservations directory" >\&2; exit 3 ;; esac$/    dir_ok; case $? in 1) echo "reservation: no reservations directory" >\&2; exit 3 ;; 2) echo "reservation: no reservations directory" >\&2; exit 3 ;; esac/@tests/test-gates.sh'
  'mkdir-unchecked@scripts/reservation.sh@s/2) mkdir -p "\$DIR" || { echo "reservation: cannot create \$DIR" >\&2; exit 1; } ;; esac; }/2) mkdir -p "$DIR" 2>\/dev\/null ;; esac; }/@tests/test-gates.sh'
  'enumeration-symlink-accepted@scripts/reservation.sh@s/^    \[ -L "\$f" \] \&\& { echo "reservation: cannot stat \$f as a record/    false \&\& { echo "reservation: cannot stat $f as a record/@tests/test-gates.sh'
  'transcript-root-from-hook-input@scripts/reservation.sh@s/^      \[ -f "\$SESSIONS\/\$sses" \] \&\& \[ ! -L "\$SESSIONS\/\$sses" \] \&\& read -r root < "\$SESSIONS\/\$sses"$/      root=$(dirname -- "$(dirname -- "$(dirname -- "$tp")")")/@tests/test-gates.sh'
  'transcript-realpath-skipped@scripts/reservation.sh@s/^if os.path.realpath(tp) != expect or os.path.realpath(os.path.dirname(tp)) != os.path.dirname(expect):$/if False:/@tests/test-gates.sh'
  'transcript-line-bound-dropped@scripts/reservation.sh@s/^        if len(line) > 65536:          # a line past the bound/        if False:          # a line past the bound/@tests/test-gates.sh'
  'transcript-byte-search@scripts/reservation.sh@s/^        if not isinstance(content, str) or not content.startswith(MARK):$/        if not isinstance(content, str): content = line.decode("utf-8", "replace")\n        if MARK in content: content = content[content.index(MARK):]\n        if not content.startswith(MARK):/@tests/test-gates.sh'
  'transcript-any-field@scripts/reservation.sh@s/^        if not isinstance(obj, dict) or obj.get("type") != "user":$/        if not isinstance(obj, dict) or obj.get("type") != "user":\n            continue\n        if isinstance(obj.get("note"), str) and obj["note"].startswith(MARK): content = obj["note"]; sys.stdout.write(content[len(MARK):len(MARK) + 32]); sys.exit(0)\n        if False:/@tests/test-gates.sh'
  'reap-never@scripts/reservation.sh@s/^    reap_check \&\& continue$/    true \&\& continue/@tests/test-gates.sh'
  'gone-process-kept@scripts/reservation.sh@s/^    2) reason="pid \$fpid is gone: the process ended without a SubagentStop"; return 1 ;;$/    2) return 0 ;;/@tests/test-gates.sh'
  'reused-pid-kept@scripts/reservation.sh@s/^    0) \[ "\$ps" = "\$fpst" \] \&\& return 0$/    0) return 0/@tests/test-gates.sh'
  'unreadable-stat-reaped@scripts/reservation.sh@s/^    \*) kept_note "\$f" "the stat of pid \$fpid cannot be read"; return 0 ;;$/    *) reason="unreadable"; return 1 ;;/@tests/test-gates.sh'
  'no-pid-reaped@scripts/reservation.sh@s/^  if \[ "\$fpid" = - \]; then kept_note "\$f" "no pid recorded/  if [ "$fpid" = - ]; then reason="no pid"; return 1; kept_note "$f" "no pid recorded/@tests/test-gates.sh'
  'kept-not-reported@scripts/reservation.sh@s/^  printf '"'"'%s %s kept: /  true || printf '"'"'%s %s kept: /@tests/test-gates.sh'
  'kept-reported-every-read@scripts/reservation.sh@s/^  \[ -f "\$NOTED" \] \&\& grep -qxF -- "\$b" "\$NOTED" 2>\/dev\/null \&\& return 0$/  false \&\& return 0/@tests/test-gates.sh'
  'reap-after-sum@scripts/reservation.sh@s/^    if \[ "\$st" = 0 \]; then validate_all; prune; scan acc   # reap/    if [ "$st" = 0 ]; then validate_all; scan acc; prune   # reap/@tests/test-gates.sh'
  'reap-unlogged@scripts/reservation.sh@s/^    if printf '"'"'%s reaped %s: /    if true || printf '"'"'%s reaped %s: /@tests/test-gates.sh'
  'reap-id-not-seen@scripts/reservation.sh@/^    if printf .%s reaped/,/^      rm -f -- "\$f" || { echo "reservation: cannot reap/s/^      \[ "\$fid" != - \] \&\& seen_add "\$fid"$/      true/@tests/test-gates.sh'
  'start-records-no-pid@scripts/reservation.sh@s/then PIDF="\$((10#\$OPT_PID)) \$ps0"$/then PIDF=""/@tests/test-gates.sh'
  'start-time-wrong-field@scripts/reservation.sh@s/\${20/${19/g@tests/test-gates.sh'
  'comm-first-paren@scripts/reservation.sh@s/^  rest=\${s##\*) }/  rest=${s#*) }/@tests/test-gates.sh'
  'rule-pid-alone-accepted@scripts/reservation.sh@s/|| { valid "\${8:-}" \&\& valid "\${9:-}"; }; } \\$/|| valid "${8:-}"; } \\/@tests/test-gates.sh'
  'hook-passes-no-pid@scripts/reservation.sh@s/^      \[ -n "\$apid" \] \&\& sel+=(--pid "\$apid")$/      true/@tests/test-gates.sh'
  'probe-reads-seven-fields@scripts/lib/gpu_fleet.py@s/read -r mb exp ses typ st rid rag rpid rpst extra/read -r mb exp ses typ st rid rag extra/@tests/test-gpu.sh'
  'walk-never-matches@scripts/reservation.sh@s/case "\$comm" in claude|/case "$comm" in claude-never|/@tests/test-gates.sh'
  'reap-rm-before-seen@scripts/reservation.sh@s/^      \[ "\$fid" != - \] \&\& seen_add "\$fid"$/      rm -f -- "$f" || { echo "reservation: cannot reap $f" >\&2; exit 1; }; [ "$fid" != - ] \&\& seen_add "$fid"/@tests/test-gates.sh'
  'legacy-releases-pid-records@scripts/reservation.sh@s/\[ "\$fst" != 0 \] \&\& \[ "\$fpid" = - \] \&\& \[ "\$((10#\$fst))" -lt/[ "$fst" != 0 ] \&\& [ "$((10#$fst))" -lt/@tests/test-gates.sh'
  'legacy-releases-unstarted@scripts/reservation.sh@s/\[ "\$fst" != 0 \] \&\& \[ "\$fpid" = - \] \&\& \[ "\$((10#\$fst))" -lt/[ "$fpid" = - ] \&\& [ "$((10#$fst))" -lt/@tests/test-gates.sh'
  'legacy-ignores-time@scripts/reservation.sh@s/\[ "\$fpid" = - \] \&\& \[ "\$((10#\$fst))" -lt "\$((10#\$cut))" \] || continue/[ "$fpid" = - ] || continue/@tests/test-gates.sh'
  'legacy-future-time-accepted@scripts/reservation.sh@s/^    \[ "\$((10#\$cut))" -le "\$now" \] ||/    true ||/@tests/test-gates.sh'
  'legacy-dry-run-releases@scripts/reservation.sh@s/^      if \[ "\$OPT_DRY" = 1 \]; then$/      if false; then/@tests/test-gates.sh'
  'legacy-release-unlogged@scripts/reservation.sh@s/"\$fst" "\$cut" >> "\$REAPED"/"$fst" "$cut" >> \/dev\/null/@tests/test-gates.sh'
  'legacy-id-not-seen@scripts/reservation.sh@s/^      \[ "\$fid" != - \] \&\& seen_add "\$fid"   # the id first, then the rm, as in a reap$/      true/@tests/test-gates.sh'
)
n=0; bad=0
for m in "${MUT[@]}"; do
  IFS='@' read -r name file expr suite <<<"$m"
  [ -z "${PERTURB_ONLY:-}" ] || [[ "$name" =~ $PERTURB_ONLY ]] || continue   # PERTURB_ONLY=<ERE>: only the names it matches
  n=$((n + 1))
  d="$TMP/$name"; rm -rf "$d"; mkdir -p "$d"; cp -r "$SRC/scripts" "$SRC/tests" "$SRC/gpu" "$SRC/config.json" "$d/" 2>/dev/null
  sed -i -e "$expr" "$d/$file"
  if cmp -s "$SRC/$file" "$d/$file"; then echo "NOT APPLIED $name: the expression changed nothing (the rule moved under it)"; bad=$((bad + 1)); continue; fi
  out=$(cd "$d" && timeout 600 bash "$suite" 2>&1); reds=$(printf '%s\n' "$out" | grep -c '^FAIL')
  if [ "$reds" -gt 0 ]; then printf 'RED  %-34s %s red: %s\n' "$name" "$reds" "$(printf '%s\n' "$out" | grep -m1 '^FAIL' | cut -c1-110)"
  else printf 'GREEN %-34s stayed green: the suite does not pin this rule\n' "$name"; bad=$((bad + 1)); fi
done
echo "perturb-gpu-reservations: $n mutations, $bad not red"
[ "$bad" -eq 0 ]
