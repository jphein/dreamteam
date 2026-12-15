#!/usr/bin/env bash
# Friction row 2026-12-04 07:48 (Squire, familiar after the NVMe swap): 20 user units started four seconds before
# home-jp-Projects.mount and died with "No such file" on every script under ~/Projects. 148 of 162 user units under
# ~/Projects name no mount dependency, and a user unit cannot order itself after a SYSTEM mount it cannot see.
# The fix is ONE drop-in on the user manager: user@<uid>.service starts after the mount (Wants, not Requires: a failed
# mount must never keep the session from starting; After alone would not pull the mount in).
# Static checks on the copy of record. What the host has installed is a CHECK's job (README row).
set -uo pipefail
ROOT="${DT_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
F="$ROOT/systemd/system/user@.service.d/30-projects-mount.conf"
fail=0; bad() { fail=$((fail+1)); echo "  FAIL: $1"; }
[ -f "$F" ] || { bad "missing $F"; echo "projects-mount drop-in: $fail failed"; exit 1; }
grep -qx '\[Unit\]' "$F" || bad "no [Unit] section"
grep -qx 'After=home-jp-Projects.mount' "$F" || bad "no After=home-jp-Projects.mount"
grep -qx 'Wants=home-jp-Projects.mount' "$F" || bad "no Wants=home-jp-Projects.mount"
grep -qE '^[[:space:]]*(Requires|BindsTo|RequiresMountsFor)[[:space:]]*=' "$F" && bad "a hard dependency (Requires/BindsTo/RequiresMountsFor) could stop every session when the mount fails"
grep -qE '^[[:space:]]*\[Service\]' "$F" && bad "a [Service] section: this drop-in orders only"
[ "$(grep -cE '^[[:space:]]*[A-Za-z]+=' "$F")" = 2 ] || bad "expected exactly two directives"
if command -v systemd-analyze >/dev/null 2>&1; then
  d=$(mktemp -d); trap 'rm -rf "${d:?}"' EXIT
  mkdir -p "$d/u.service.d"; printf '[Service]\nExecStart=/bin/true\n' > "$d/u.service"; cp "$F" "$d/u.service.d/30.conf"
  out=$(systemd-analyze verify "$d/u.service" 2>&1) && ! grep -qi "unknown section\|unknown key\|bad" <<<"$out" || bad "systemd-analyze verify: $out"
else echo "  (systemd-analyze missing: verify step skipped)"; fi
[ "$fail" = 0 ] && echo "projects-mount drop-in: ok" || echo "projects-mount drop-in: $fail failed"
exit "$fail"
