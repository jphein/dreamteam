#!/usr/bin/env bash
# CHECK audit-push-url (scripts/audit-push-url-check.sh) on real temp git repositories, a stub visibility command (no
# network), and its own state and checks dirs. The rule (2026-12-13, Flow da8f83d0): audit work stays in a clone whose push
# URL is disabled, a bundle, or a private repo; that day audit branches were pushed to a public fork.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
S="${AUDIT_PUSH_SCRIPT:-$ROOT/scripts/audit-push-url-check.sh}"
T=$(mktemp -d "${TMPDIR:-/tmp}/audit-push.XXXXXX") || { echo "no temp dir"; exit 1; }
trap 'rm -rf -- "${T:?}"' EXIT
pass=0; fail=0
ok() { pass=$((pass+1)); echo "  ok: $1"; }
bad() { fail=$((fail+1)); echo "  FAIL: $1"; }

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid \
       GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
P="$T/Projects"; V="$T/srv"; mkdir -p "$P" "$V/wt" "$T/state" "$T/checks" "$T/bin"
# the visibility seam: prints the visibility named for owner/repo in $T/vis.tsv; a repo not listed fails like a 404
cat > "$T/bin/vis" <<EOS
#!/usr/bin/env bash
echo "\$1" >> "$T/vis.log"
v=\$(awk -F'\t' -v r="\$1" '\$1 == r { print \$2 }' "$T/vis.tsv")
[ -n "\$v" ] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
printf '%s\n' "\$v"
EOS
chmod +x "$T/bin/vis"
printf 'example-owner/public-fork\tpublic\nexample-owner/private-fork\tprivate\nexample-org/internal-repo\tinternal\n' > "$T/vis.tsv"
: > "$T/vis.log"

run() { DREAMTEAM_AUDIT_ROOTS="${ROOTS_OVERRIDE:-$P:$V:$V/wt}" XDG_STATE_HOME="$T/state" DREAMTEAM_CHECKS_DIR="$T/checks" \
        DREAMTEAM_AUDIT_VIS_CMD="$T/bin/vis" DREAMTEAM_AUDIT_RETRY_S=0 DREAMTEAM_CHECK_HOST=lead-host HOME="$T" bash "$S" "$@" > "$T/stdout" 2> "$T/stderr"; }
line() { head -n 1 "$T/stdout"; }
mkrepo() { # dir [branch...]: a repo with one commit on main and the named local branches
  local d=$1 b; shift
  git init -q -b main "$d" && git -C "$d" commit -q --allow-empty -m init || return 1
  for b in "$@"; do git -C "$d" branch "$b"; done
}
reset_roots() { rm -rf "$P" "$V"; mkdir -p "$P" "$V/wt"; }

# --- 0. no audit clone at all: ok, 0 of 0
reset_roots
mkrepo "$P/plain"; git -C "$P/plain" remote add origin https://github.com/example-owner/public-fork.git
run; rc=$?
[ "$rc" = 0 ] && [[ "$(line)" == "CHECK audit-push-url-lead-host ok · 0 of 0 audit clones can push to a public repo · daily, owner Sen" ]] \
  && ok "a non-audit clone with a public push URL is not a finding (0 of 0)" || bad "non-audit clone: rc $rc [$(line)]"

# --- 1. an audit clone (branch audit/…) with a live push URL to a PUBLIC repo: warn, named
reset_roots
mkrepo "$P/fork-audit" audit/tenant-x; git -C "$P/fork-audit" remote add origin https://github.com/example-owner/public-fork.git
mkrepo "$P/plain"; git -C "$P/plain" remote add origin https://github.com/example-owner/public-fork.git
run; rc=$?
[ "$rc" = 0 ] && [[ "$(line)" == "CHECK audit-push-url-lead-host warn · 1 of 1 audit clones can push to a public repo: fork-audit (origin → example-owner/public-fork, public) · list: "* ]] \
  && ok "an audit clone pushing to a public repo warns and is named" || bad "public push: rc $rc [$(line)]"
run --list
grep -qxF "$P/fork-audit	origin	example-owner/public-fork	public" "$T/stdout" && ok "--list names the clone, the remote, the repo and the verdict" || bad "--list: [$(cat "$T/stdout")]"
grep -qxF "example-owner/public-fork" "$T/vis.log" && ok "the visibility was asked for owner/repo" || bad "vis log: [$(cat "$T/vis.log")]"

# --- 2. the same clone with its push URL DISABLED: ok (the fetch URL still points at the public repo)
git -C "$P/fork-audit" remote set-url --push origin DISABLED-no-public-push
run; rc=$?
[ "$rc" = 0 ] && [[ "$(line)" == *" ok · 0 of 1 audit clones can push to a public repo · "* ]] \
  && ok "pushurl DISABLED: ok, though remote.origin.url is public" || bad "disabled pushurl: rc $rc [$(line)]"
git -C "$P/fork-audit" remote set-url --push origin DISABLED:git@github.com:example-owner/public-fork.git
run
[[ "$(line)" == *" ok · 0 of 1 "* ]] && ok "a push URL disabled by a DISABLED prefix on the old URL: ok" || bad "DISABLED-prefixed URL: [$(line)]"

# --- 3. a public fetch URL but a pushurl to a PRIVATE repo: ok; the reverse (private url, public pushurl): warn
git -C "$P/fork-audit" remote set-url --push origin git@github.com:example-owner/private-fork.git
run
[[ "$(line)" == *" ok · 0 of 1 "* ]] && ok "the push URL decides, not the fetch URL (pushurl private)" || bad "pushurl private: [$(line)]"
git -C "$P/fork-audit" remote set-url origin https://github.com/example-owner/private-fork.git
git -C "$P/fork-audit" remote set-url --push origin ssh://git@github.com/example-owner/public-fork
run
[[ "$(line)" == *" warn · 1 of 1 "*"fork-audit"* ]] && ok "a public pushurl beside a private url warns (ssh:// form)" || bad "pushurl public: [$(line)]"

# --- 4. an audit clone pointing at a PRIVATE repo (and an internal one): ok
reset_roots
mkrepo "$P/priv-audit" security-audit/scan; git -C "$P/priv-audit" remote add origin git@github.com:example-owner/private-fork.git
mkrepo "$V/int-audit" audit/a; git -C "$V/int-audit" remote add up https://github.com/example-org/internal-repo
run; rc=$?
[ "$rc" = 0 ] && [[ "$(line)" == *" ok · 0 of 2 audit clones can push to a public repo · "* ]] \
  && ok "audit clones on a private and an internal repo: ok (security-audit/ prefix counted)" || bad "private: rc $rc [$(line)]"

# --- 5. visibility unreadable: warn (fail closed), and a network URL that is not GitHub: warn
reset_roots
mkrepo "$P/gone-audit" audit/x; git -C "$P/gone-audit" remote add origin https://github.com/example-owner/no-such-repo.git
run
[[ "$(line)" == *" warn · 1 of 1 "*"gone-audit (origin → example-owner/no-such-repo, visibility unknown)"* ]] \
  && ok "unreadable visibility counts (fail closed)" || bad "unknown vis: [$(line)]"
reset_roots
mkrepo "$P/other-audit" audit/x; git -C "$P/other-audit" remote add origin https://git.example.invalid/x/y.git
run
[[ "$(line)" == *" warn · 1 of 1 "*"other-audit"* ]] && ok "a push URL on another network host counts (visibility unknown)" || bad "non-GitHub: [$(line)]"

# --- 6. a local push target (a path or a bundle-side bare repo) is not a finding
reset_roots
git init -q --bare "$T/bare.git"
mkrepo "$P/local-audit" audit/x; git -C "$P/local-audit" remote add origin "$T/bare.git"
run
[[ "$(line)" == *" ok · 0 of 1 "* ]] && ok "an audit clone whose push target is a local path: ok" || bad "local path: [$(line)]"

# --- 7. the .git/AUDIT marker form: no audit branch, still an audit clone
reset_roots
mkrepo "$P/marked"; git -C "$P/marked" remote add origin https://github.com/example-owner/public-fork.git; : > "$P/marked/.git/AUDIT"
run
[[ "$(line)" == *" warn · 1 of 1 "*"marked"* ]] && ok "the .git/AUDIT marker makes an audit clone" || bad "marker: [$(line)]"

# --- 8. a clone under the worktree root is seen (top level of each root)
reset_roots
mkrepo "$V/wt/wt-audit" audit/y; git -C "$V/wt/wt-audit" remote add origin https://github.com/example-owner/public-fork
run
[[ "$(line)" == *" warn · 1 of 1 "*"wt-audit"* ]] && ok "a clone under the worktree root is checked" || bad "wt root: [$(line)]"

# --- 8b. a worktree of an audit clone is the same clone (shared config and refs): counted once, visibility asked once
reset_roots; : > "$T/vis.log"
mkrepo "$P/main-audit" audit/z; git -C "$P/main-audit" remote add origin https://github.com/example-owner/public-fork.git
git -C "$P/main-audit" worktree add -q "$V/wt/main-audit-wt" -b feat/x 2>/dev/null
run
[ -e "$V/wt/main-audit-wt/.git" ] && [[ "$(line)" == *" warn · 1 of 1 "*"main-audit (origin"* ]] && ok "a worktree of an audit clone is not a second clone" || bad "worktree: [$(line)]"
[ "$(grep -cxF example-owner/public-fork "$T/vis.log")" = 1 ] && ok "one visibility read per repository a run" || bad "vis reads: $(wc -l < "$T/vis.log")"

# --- 8c. a visibility read that fails once and then answers is retried, not reported unknown
reset_roots
printf 'example-owner/flaky-fork\tpublic\n' >> "$T/vis.tsv"; : > "$T/flaky.once"
sed -i "2a [ \"\$1\" = example-owner/flaky-fork ] && [ -e \"$T/flaky.once\" ] && { rm -f \"$T/flaky.once\"; exit 1; }" "$T/bin/vis"
mkrepo "$P/flaky-audit" audit/x; git -C "$P/flaky-audit" remote add origin https://github.com/example-owner/flaky-fork.git
run
[[ "$(line)" == *"flaky-audit (origin → example-owner/flaky-fork, public)"* ]] && ok "a failed visibility read is retried once" || bad "retry: [$(line)]"

# --- 8d. a repository git cannot read (a worktree whose main checkout is gone) warns and is named in the list
reset_roots
mkdir -p "$V/wt/orphan-wt"; printf 'gitdir: %s/gone/.git/worktrees/orphan-wt\n' "$T" > "$V/wt/orphan-wt/.git"
run --list
[[ "$(line)" == *" warn · 0 of 0 audit clones can push to a public repo, 1 repositories unreadable · list: "* ]] \
  && ok "an unreadable repository warns (it was not measured)" || bad "unreadable: [$(line)]"
grep -qxF "$V/wt/orphan-wt	-	-	unreadable" "$T/stdout" && ok "--list names the unreadable repository" || bad "unreadable not listed: [$(cat "$T/stdout")]"

# --- 9. a missing root: fail, not zero; a relative root: fail
reset_roots
ROOTS_OVERRIDE="$P:$T/no-such-root" run; rc=$?
[ "$rc" = 0 ] && [[ "$(line)" == *" fail · "*"no-such-root"*"unreadable or absent"* ]] && ok "a missing root is fail, not zero" || bad "missing root: rc $rc [$(line)]"
ROOTS_OVERRIDE="relative/root" run
[[ "$(line)" == *" fail · "*"not an absolute path"* ]] && ok "a relative root is fail" || bad "relative root: [$(line)]"

# --- 10. read-only: no fetch, nothing written in the repository
reset_roots
mkrepo "$P/ro-audit" audit/x; git -C "$P/ro-audit" remote add origin https://github.com/example-owner/public-fork.git
sleep 1; touch "$T/mark"; run
after=$(cd "$P/ro-audit/.git" && find . -type f -newer "$T/mark" | wc -l)
[ "$after" = 0 ] && ok "nothing written in the repository's .git (no fetch, no index refresh)" || bad "the run wrote $after file(s) in .git"

# --- 11. usage
bash "$S" --bogus > /dev/null 2>&1; [ $? = 22 ] && ok "an unknown argument is 22" || bad "bad argument not 22"

echo "audit-push-url: $pass passed, $fail failed"
[ "$fail" = 0 ]
