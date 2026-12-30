#!/usr/bin/env bash
# scripts/gate-stage.sh: stage a gate job dir on a lane host from a bundle, read it back, never submit. Every rule is
# pinned with stubs: ssh runs the remote command here in a fake home, scp copies HOST:PATH into that home.
# Knobs for the stubs: $ST/ssh-fail (ssh exits 255), $ST/scp-corrupt (the job.sh copy lands altered).
# shellcheck disable=SC2016  # the checks are bash -c programs reading their own $1..$n
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/gate-stage.sh"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
t()   { local name=$1; shift; if "$@" >/dev/null 2>&1; then ok "$name"; else bad "$name"; fi; }
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-gate-stage.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
trap 'rm -rf -- "$T"' EXIT
mkdir -p "$T/bin" "$T/far" "$T/st" "$T/tmp" "$T/repo"
export ST="$T/st" FAR="$T/far" GATE_STAGE_SSH="$T/bin/ssh" GATE_STAGE_SCP="$T/bin/scp" GATE_STAGE_TMP="$T/tmp"
unset GATE_STAGE_SSH_TIMEOUT

cat > "$T/bin/ssh" <<'EOF'
#!/usr/bin/env bash
while [ "$#" -gt 0 ]; do case $1 in -o) shift 2 ;; -*) shift ;; *) break ;; esac; done
echo "$1" >> "$ST/ssh.hosts"; shift
[ -e "$ST/ssh-fail" ] && exit 255
cd "$FAR" && HOME="$FAR" exec bash -c "$*"
EOF
cat > "$T/bin/scp" <<'EOF'
#!/usr/bin/env bash
a=()
while [ "$#" -gt 0 ]; do case $1 in -o) shift 2 ;; -*) shift ;; *) a+=("$1"); shift ;; esac; done
src=${a[0]}; dst=${a[1]#*:}
cp -- "$src" "$FAR/$dst" || exit 1
case $dst in */job.sh) [ -e "$ST/scp-corrupt" ] && echo '# altered in transit' >> "$FAR/$dst" ;; esac
exit 0
EOF
chmod +x "$T/bin/ssh" "$T/bin/scp"

g() { git -C "$T/repo" -c user.name=t -c user.email=t@example.invalid "$@"; }
g init -q -b main; echo a > "$T/repo/f"; g add f; g commit -q -m base
BASE=$(g rev-parse HEAD)
g switch -q -c fix/x; echo b >> "$T/repo/f"; g commit -q -am head
HEADSHA=$(g rev-parse HEAD)
g switch -q main
printf '#!/usr/bin/env bash\nwant=%s\n[ "$(cat sha)" = "$want" ] || exit 3\n' "$HEADSHA" > "$T/job.sh"
printf '#!/usr/bin/env bash\nwant=%s\n' "$BASE" > "$T/job-old.sh"
printf '#!/usr/bin/env bash\nwant=%s\nif then\n' "$HEADSHA" > "$T/job-bad.sh"
run() { "$S" --host lanehost --repo "$T/repo" --head "$HEADSHA" --ref fix/x --ref main --job "$T/job.sh" "$@"; }
reset() { rm -rf -- "$T/far" "$T/st"; mkdir -p "$T/far" "$T/st"; }

# 1. a clean stage
out=$(run --name g1 --bundle-as x.bundle 2>&1); rc=$?
t "a clean stage exits 0 and says STAGED … (not submitted)" bash -c '[ "$1" = 0 ] && grep -q "^STAGED lanehost:~/.cache/g1 head $2 bundle [0-9a-f]\{64\} job [0-9a-f]\{64\} (not submitted)$" <<<"$3"' _ "$rc" "$HEADSHA" "$out"
t "the far dir is mode 700" bash -c '[ "$(stat -c %a "$1")" = 700 ]' _ "$T/far/.cache/g1"
t "the far dir holds the bundle (--bundle-as), job.sh and sha, nothing else" bash -c '[ "$(ls -A "$1" | sort | tr "\n" " ")" = "job.sh sha x.bundle " ]' _ "$T/far/.cache/g1"
t "sha holds the head" bash -c '[ "$(cat "$1/sha")" = "$2" ]' _ "$T/far/.cache/g1" "$HEADSHA"
t "job.sh is the job, byte for byte" cmp -s "$T/job.sh" "$T/far/.cache/g1/job.sh"
t "the far bundle clones and checks out the head; it carries main too" bash -c 'git clone -q "$1/x.bundle" "$3/c" && git -C "$3/c" checkout -q "$2" && git -C "$3/c" rev-parse -q --verify refs/remotes/origin/main' _ "$T/far/.cache/g1" "$HEADSHA" "$T/st"
t "the local temp dir is gone after the run" bash -c '[ -z "$(ls -A "$1")" ]' _ "$T/tmp"
t "nothing was submitted: no heavy-run, no systemd-run in any ssh command" bash -c '! grep -rqsE "heavy-run|systemd-run" "$1"' _ "$T/st"

# 2. a dir that exists is never reused
reset; mkdir -p "$T/far/.cache/g2"; echo keep > "$T/far/.cache/g2/marker"
out=$(run --name g2 2>&1); rc=$?
t "an existing far dir: exit 3, said, its files untouched, nothing copied" bash -c '[ "$1" = 3 ] && grep -q "exists: a job dir is never reused" <<<"$2" && [ "$(ls -A "$3")" = marker ] && [ "$(cat "$3/marker")" = keep ]' _ "$rc" "$out" "$T/far/.cache/g2"

# 3. refused input: nothing made on the host
reset; out=$("$S" --host lanehost --repo "$T/repo" --head "$HEADSHA" --ref fix/x --job "$T/job-old.sh" --name g3 2>&1); rc=$?
t "a job that does not name the head: exit 5, said, no far dir, no ssh" bash -c '[ "$1" = 5 ] && grep -q "does not name $3" <<<"$2" && [ ! -e "$4/.cache/g3" ] && [ ! -e "$5/ssh.hosts" ]' _ "$rc" "$out" "$HEADSHA" "$T/far" "$T/st"
reset; out=$("$S" --host lanehost --repo "$T/repo" --head "$HEADSHA" --ref main --job "$T/job.sh" --name g4 2>&1); rc=$?
t "no --ref has the head as its tip: exit 5, said, no far dir" bash -c '[ "$1" = 5 ] && grep -q "no --ref has $3 as its tip" <<<"$2" && [ ! -e "$4/.cache/g4" ]' _ "$rc" "$out" "$HEADSHA" "$T/far"
reset; out=$("$S" --host lanehost --repo "$T/repo" --head "$HEADSHA" --ref fix/x --job "$T/job-bad.sh" --name g5 2>&1); rc=$?
t "a job that fails bash -n: exit 5, said, no far dir" bash -c '[ "$1" = 5 ] && grep -q "does not pass bash -n" <<<"$2" && [ ! -e "$3/.cache/g5" ]' _ "$rc" "$out" "$T/far"
reset; out=$("$S" --host lanehost --repo "$T/repo" --head "${HEADSHA:0:12}" --ref fix/x --job "$T/job.sh" --name g6 2>&1); rc=$?
t "a short sha: exit 5" bash -c '[ "$1" = 5 ] && grep -q "full 40-hex" <<<"$2"' _ "$rc" "$out"

# 4. read-back: a job.sh altered in transit is caught and the dir this run made is removed
reset; touch "$T/st/scp-corrupt"; out=$(run --name g7 2>&1); rc=$?
t "a read-back miss: exit 4, the diff said, the dir removed and said so" bash -c '[ "$1" = 4 ] && grep -q "read-back differs" <<<"$2" && grep -q "removed lanehost:~/.cache/g7 (made by this run)" <<<"$2" && [ ! -e "$3/.cache/g7" ]' _ "$rc" "$out" "$T/far"

# 5. transport: ssh down
reset; touch "$T/st/ssh-fail"; out=$(run --name g8 2>&1); rc=$?
t "ssh failing: exit 6, said" bash -c '[ "$1" = 6 ] && grep -q "ssh lanehost failed" <<<"$2"' _ "$rc" "$out"

# 6. usage
reset
for bad_name in ../x .hidden 'a b' ''; do
  "$S" --host lanehost --repo "$T/repo" --head "$HEADSHA" --ref fix/x --job "$T/job.sh" --name "$bad_name" >/dev/null 2>&1; rc=$?
  t "--name '$bad_name' is usage (22)" test "$rc" = 22
done
"$S" --host lanehost --repo "$T/repo" --head "$HEADSHA" --ref fix/x --job "$T/job.sh" --name g9 --bundle-as job.sh >/dev/null 2>&1; rc=$?
t "--bundle-as job.sh is usage (22)" test "$rc" = 22
"$S" --host 'a;b' --repo "$T/repo" --head "$HEADSHA" --ref fix/x --job "$T/job.sh" --name g9 >/dev/null 2>&1; rc=$?
t "--host with a ; is usage (22)" test "$rc" = 22
t "nothing under the fake home after the refusals" bash -c '[ ! -e "$1/.cache" ]' _ "$T/far"

echo "gate-stage: $pass passed, $fail failed"
[ "$fail" = 0 ]
