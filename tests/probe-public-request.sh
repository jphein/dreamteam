#!/usr/bin/env bash
# probe-public-request.sh [host]: LIVE controls for scripts/public-request.sh (by hand, not under run.sh; it makes real requests).
#   negative: a plain curl in THIS shell's environment (on familiar: the teamclaude forwarder's HTTPS_PROXY), whose remote_ip is
#             what the friction row saw: the proxy's loopback address, not the edge;
#   positive: public-request.sh in the same environment, which must report a public remote_ip and exit 0.
# Prints which proxy variables are set (names only, never values).
set -u
S=$(cd "$(dirname "$0")/.." && pwd)/scripts/public-request.sh
host=${1:-sign.techempower.org}
echo "== $(hostname) $(date '+%F %T %Z'); proxy variables set here: $(env | grep -io '^[a-z_]*_proxy=' | tr -d = | tr '\n' ' ')"
plain=$(curl -sS -o /dev/null --max-time 20 -w '%{http_code} %{remote_ip}' "https://$host/" 2>&1); echo "plain curl (this env):     $plain"
out=$(bash "$S" "$host" 2>&1); rc=$?; echo "public-request.sh (same env): $out (rc $rc)"
