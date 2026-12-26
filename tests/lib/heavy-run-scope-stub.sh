# Sourced by the heavy-run suites that run under tests/run.sh (Flow row 4fc22976: no suite there reaches the REAL user
# manager; run.sh's systemd-run shim fails any --user call). heavy-run makes a capped job's scope through
# HEAVY_RUN_SCOPE_RUN (systemd-run --user --scope) and reads and stops it through HEAVY_RUN_SYSTEMCTL (systemctl --user).
# hr_scope_stub DIR writes a stand-in for each under DIR/scope-stub and exports both seams:
#   scope: records its arguments in DIR/scope-stub/calls and runs the command after `--` in place, as systemd-run
#          --scope does (the job keeps its pid);
#   ctl:   records its arguments, names no cgroup (so a cap finds nothing left in the scope) and signals nothing.
# Real scopes (an orphan ended, a sibling outside the scope spared, a nested run bound, the trap) are
# tests/probe-heavy-run-cap-tree.sh's, run by hand.
hr_scope_stub() {
  local d="$1/scope-stub"
  mkdir -p "$d" || return 1
  cat > "$d/scope" <<EOF
#!/bin/sh
printf 'scope %s\n' "\$*" >> '$d/calls'
while [ \$# -gt 0 ]; do
  if [ "\$1" = -- ]; then shift; exec "\$@"; fi
  shift
done
exit 1
EOF
  cat > "$d/ctl" <<EOF
#!/bin/sh
printf 'ctl %s\n' "\$*" >> '$d/calls'
exit 0
EOF
  chmod +x "$d/scope" "$d/ctl" || return 1
  export HEAVY_RUN_SCOPE_RUN="$d/scope" HEAVY_RUN_SYSTEMCTL="$d/ctl"
}
