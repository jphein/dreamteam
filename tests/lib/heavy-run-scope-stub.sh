# Sourced by the heavy-run suites that run under tests/run.sh (Flow row 4fc22976: no suite there reaches the REAL user
# manager; run.sh's systemd-run shim fails any --user call). heavy-run makes a capped job's scope through
# HEAVY_RUN_SCOPE_RUN (systemd-run --user --scope) and reads and stops it through HEAVY_RUN_SYSTEMCTL (systemctl --user).
# hr_scope_stub DIR writes a stand-in for each under DIR/scope-stub and exports both seams:
#   scope: records its arguments in DIR/scope-stub/calls (and the XDG_RUNTIME_DIR it was given in DIR/scope-stub/xrd),
#          then runs the command after `--` in place, as systemd-run --scope does (the job keeps its pid). Without
#          --expand-environment=no it first rewrites that command line as systemd 258 and later do for a scope (review
#          round 1 of the scope PR, reproduced on a real user scope): $$ becomes $, and ${NAME} and $NAME become NAME's
#          value in its own environment (empty when unset);
#   ctl:   records its arguments, names no cgroup (so a cap finds nothing left in the scope) and signals nothing.
# Real scopes (an orphan ended, a sibling outside the scope spared, a nested run bound, the trap, the argv as given)
# are tests/probe-heavy-run-cap-tree.sh's, run by hand.
hr_scope_stub() {
  local d="$1/scope-stub"
  mkdir -p "$d" || return 1
  { printf '#!/usr/bin/env bash\nD=%q\n' "$d"
    cat <<'EOF'
printf 'scope %s\n' "$*" >> "$D/calls"
printf '%s\n' "${XDG_RUNTIME_DIR-unset}" >> "$D/xrd"
noexp=0; found=0
while [ $# -gt 0 ]; do
  case $1 in --expand-environment=no) noexp=1 ;; --) shift; found=1; break ;; esac
  shift
done
[ "$found" = 1 ] && [ $# -gt 0 ] || exit 1
[ "$noexp" = 1 ] && exec "$@"
exec python3 -I -c 'import os, re, sys
pat = re.compile(r"\$\$|\$\{([A-Za-z_][A-Za-z0-9_]*)\}|\$([A-Za-z_][A-Za-z0-9_]*)")
def ex(a):
    return pat.sub(lambda m: "$" if m.group(0) == "$$" else os.environ.get(m.group(1) or m.group(2), ""), a)
args = [ex(a) for a in sys.argv[1:]]
os.execvp(args[0], args)' "$@"
EOF
  } > "$d/scope"
  cat > "$d/ctl" <<EOF
#!/bin/sh
printf 'ctl %s\n' "\$*" >> '$d/calls'
exit 0
EOF
  chmod +x "$d/scope" "$d/ctl" || return 1
  export HEAVY_RUN_SCOPE_RUN="$d/scope" HEAVY_RUN_SYSTEMCTL="$d/ctl"
}
