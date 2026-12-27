# dreamteam tests — tests/lib/trusted-tmp.sh: a temp parent that scripts/lib/ssh-mux.sh will trust as a base.
#
# Flow 4ea25294: test-transcripts-push-mux.sh was red on the gate hosts (33 passed, 24 failed, 34 logins, no master) and
# green on the lead host. The suite built its base under $TMPDIR. A gate's TMPDIR is a dir the job made with mkdir, and the
# hosts' umask is 0002, so it is 0775: group-writable. The library rightly refuses a base with a group/other-writable
# ancestor (mux_trusted), so no run got a master and every call was a plain login. Reproduced on a lane host with
# TMPDIR at a fresh 0775 dir (33/24, 34 logins); 57/0 with TMPDIR unset.
#
#   trusted_tmp_parent WANT [FALLBACK]
#     prints WANT's realpath when the library trusts it, else FALLBACK (default /tmp) when the library trusts that,
#     with one NOTE line on stderr naming WANT; exit 1 and prints nothing when neither is trusted.
# The judgement is the library's own mux_trusted, sourced in a subshell from this checkout (never a mutant under test),
# so the suite and the code it tests cannot disagree about what a trusted base is.
trusted_tmp_parent() {
  local want="$1" fb="${2:-/tmp}" lib r
  lib="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/scripts/lib/ssh-mux.sh"
  r="$(realpath -e -- "$want" 2>/dev/null)" || r=""
  if [ -n "$r" ] && ( . "$lib" > /dev/null 2>&1 && mux_trusted "$r" ); then printf '%s' "$r"; return 0; fi
  r="$(realpath -e -- "$fb" 2>/dev/null)" || r=""
  if [ -n "$r" ] && ( . "$lib" > /dev/null 2>&1 && mux_trusted "$r" ); then
    echo "NOTE: $want is not a trusted base for ssh-mux (missing, a symlink, or a group/other-writable ancestor): the suite's temp dirs go under $r instead" >&2
    printf '%s' "$r"; return 0
  fi
  return 1
}
