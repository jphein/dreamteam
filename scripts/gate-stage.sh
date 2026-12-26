#!/usr/bin/env bash
# scripts/gate-stage.sh: stage a gate job dir on a lane host from a git bundle, so a host with no read path to the repo
# can still gate an exact head (friction row 2026-12-15 11:33: a suite cloned from GitHub on a gpu host timed out; the
# lanes worked around it by hand, a bundle and a job.sh per gate). It stages and reads back; it never submits a job.
#
#   gate-stage.sh --host HOST --name NAME --repo DIR --head SHA --ref REF [--ref REF ...] --job FILE [--bundle-as FILE]
#
#   1. refuses (exit 5) unless SHA is a full 40-hex commit that one --ref's tip IS (the bundle carries the head by
#      name), FILE passes bash -n, and FILE names SHA literally (a job pinned to its head; a job written for an older
#      head cannot be staged by mistake for a new one).
#   2. bundles the refs in a fresh 0700 temp dir here and verifies it (git bundle verify; list-heads holds SHA).
#   3. on HOST: ~/.cache/NAME must NOT exist (exit 3: a job dir is never reused, so the far copy can never be an older
#      run's files), then mkdir -m 700 it, copy the bundle in as --bundle-as (repo.bundle) and FILE as job.sh, and
#      write SHA to a file named sha.
#   4. reads back on HOST: the dir mode is 700, job.sh and the bundle match the local sha256s, the far bundle's
#      list-heads holds SHA, and sha holds SHA. Any miss (exit 4) removes the dir this run made, and says so.
#   Prints "STAGED HOST:~/.cache/NAME head SHA bundle <sha256> job <sha256> (not submitted)".
# Exits: 0 staged, 3 the far dir exists, 4 read-back failed (dir removed), 5 refused input, 6 ssh/scp failed, 22 usage.
# Seams: GATE_STAGE_SSH (ssh), GATE_STAGE_SCP (scp), GATE_STAGE_TMP (temp root; default $XDG_RUNTIME_DIR or ~/.cache),
# GATE_STAGE_SSH_TIMEOUT (60 s per call; a copy gets 10x).
set -u
usage() { echo "usage: gate-stage.sh --host HOST --name NAME --repo DIR --head SHA --ref REF [--ref REF ...] --job FILE [--bundle-as FILE]" >&2; exit 22; }
HOST="" NAME="" REPO="" HEAD="" JOB="" BAS=repo.bundle; REFS=()
while [ "$#" -gt 0 ]; do
  case $1 in
    --host) [ "$#" -ge 2 ] || usage; HOST=$2; shift 2 ;;
    --name) [ "$#" -ge 2 ] || usage; NAME=$2; shift 2 ;;
    --repo) [ "$#" -ge 2 ] || usage; REPO=$2; shift 2 ;;
    --head) [ "$#" -ge 2 ] || usage; HEAD=$2; shift 2 ;;
    --ref) [ "$#" -ge 2 ] || usage; REFS+=("$2"); shift 2 ;;
    --job) [ "$#" -ge 2 ] || usage; JOB=$2; shift 2 ;;
    --bundle-as) [ "$#" -ge 2 ] || usage; BAS=$2; shift 2 ;;
    -h|--help) usage ;;
    *) echo "gate-stage: unknown argument $1" >&2; usage ;;
  esac
done
[[ $HOST =~ ^[A-Za-z0-9][A-Za-z0-9.-]{0,62}$ ]] || { echo "gate-stage: --host is a host name" >&2; usage; }
[[ $NAME =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] || { echo "gate-stage: --name is 1-64 of [A-Za-z0-9._-], not starting with . or -" >&2; usage; }
[[ $BAS =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ && $BAS != job.sh && $BAS != sha ]] || { echo "gate-stage: --bundle-as is a plain file name (not job.sh or sha)" >&2; usage; }
[ "${#REFS[@]}" -ge 1 ] && [ -n "$REPO" ] && [ -n "$JOB" ] || usage
SSH=${GATE_STAGE_SSH:-ssh} SCP=${GATE_STAGE_SCP:-scp} TO=${GATE_STAGE_SSH_TIMEOUT:-60}
rsh() { timeout -k 5 "$TO" "$SSH" -o BatchMode=yes "$HOST" "$1"; }
refuse() { echo "gate-stage: refused: $*" >&2; exit 5; }

# 1. the input
[[ $HEAD =~ ^[0-9a-f]{40}$ ]] || refuse "--head is a full 40-hex sha"
git -C "$REPO" rev-parse -q --verify "$HEAD^{commit}" >/dev/null 2>&1 || refuse "$HEAD is not a commit in $REPO"
tip=""
for r in "${REFS[@]}"; do
  t=$(git -C "$REPO" rev-parse -q --verify "$r^{commit}" 2>/dev/null) || refuse "--ref $r does not resolve in $REPO"
  [ "$t" = "$HEAD" ] && tip=$r
done
[ -n "$tip" ] || refuse "no --ref has $HEAD as its tip (the bundle must carry the head by name)"
[ -f "$JOB" ] || refuse "--job $JOB is not a file"
bash -n "$JOB" 2>/dev/null || refuse "--job $JOB does not pass bash -n"
grep -qF "$HEAD" "$JOB" || refuse "--job $JOB does not name $HEAD (a job is pinned to its head)"

# 2. the bundle, here
root=${GATE_STAGE_TMP:-${XDG_RUNTIME_DIR:-$HOME/.cache}}
L=$(mktemp -d "$root/gate-stage.XXXXXX") || { echo "gate-stage: no temp dir under $root" >&2; exit 6; }
chmod 700 "$L"; trap 'rm -rf -- "$L"' EXIT
if ! { git -C "$REPO" bundle create -q "$L/b" "${REFS[@]}" 2>/dev/null && git -C "$REPO" bundle verify -q "$L/b" >/dev/null 2>&1; }; then
  echo "gate-stage: the bundle did not build or verify" >&2; exit 6
fi
git bundle list-heads "$L/b" | grep -q "^$HEAD " || { echo "gate-stage: the bundle does not hold $HEAD" >&2; exit 6; }
bsum=$(sha256sum < "$L/b" | cut -c1-64); jsum=$(sha256sum < "$JOB" | cut -c1-64)

# 3. the far dir: fresh only
far=".cache/$NAME"
made=$(rsh "cd || exit 9; test ! -e '$far' || { echo exists; exit 0; }; mkdir -p .cache && mkdir -m 700 '$far' && echo made") \
  || { echo "gate-stage: ssh $HOST failed making ~/$far" >&2; exit 6; }
case $made in
  exists) echo "gate-stage: $HOST:~/$far exists: a job dir is never reused (pick a new --name, or remove it yourself)" >&2; exit 3 ;;
  made) ;;
  *) echo "gate-stage: no answer from $HOST making ~/$far" >&2; exit 6 ;;
esac
undo() { rsh "cd && rm -rf -- '$far'" >/dev/null 2>&1 && echo "gate-stage: removed $HOST:~/$far (made by this run)" >&2; }
if ! { timeout -k 5 $((TO * 10)) "$SCP" -q -o BatchMode=yes "$L/b" "$HOST:$far/$BAS" \
  && timeout -k 5 "$TO" "$SCP" -q -o BatchMode=yes "$JOB" "$HOST:$far/job.sh" \
  && rsh "cd && printf '%s\n' '$HEAD' > '$far/sha'"; }; then
  echo "gate-stage: copy to $HOST:~/$far failed" >&2; undo; exit 6
fi

# 4. read back
back=$(rsh "cd && cd '$far' || exit 9; stat -c %a .; sha256sum < job.sh | cut -c1-64; sha256sum < '$BAS' | cut -c1-64; if git bundle list-heads '$BAS' | grep -q '^$HEAD '; then echo 1; else echo 0; fi; cat sha") \
  || { echo "gate-stage: read-back on $HOST failed" >&2; undo; exit 4; }
want=$(printf '%s\n' 700 "$jsum" "$bsum" 1 "$HEAD")
[ "$back" = "$want" ] || { echo "gate-stage: read-back differs (mode, job.sh, bundle, head, sha):" >&2; diff <(echo "$want") <(echo "$back") >&2; undo; exit 4; }
echo "STAGED $HOST:~/$far head $HEAD bundle $bsum job $jsum (not submitted)"
