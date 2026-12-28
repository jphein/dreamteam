# hearth: the hearth/1 live fleet feed (collector, builder, edges)

**Suite:** `tests/test-hearth-feed.sh` (new, 53 checks; hermetic: stub tmux and systemctl, fixture panes, mailboxes, holder
files, /proc, registry and Flow list; the redaction cases run the real gitleaks 8.30.1).

**Why:** realmwatch's /realm-at-work and plan-62's /hearth read a fixture today. Sen's 10:5x order (Flow 0e097724): one
fleet.json on familiar, rewritten every 5 s by atomic rename at 0640, every pane line redacted before it leaves its host, broker
edges read as the existing read-only checker. Contract: `~/.local/state/hearth/CONTRACT.md` on familiar (d6dda352).

**Change:** `scripts/hearth/hearth_collect.py` (one host: Claude Code panes and their state, the newest mailbox line, heavy-run
units and which one holds its lock), `scripts/hearth/hearth_feed.py` (familiar: joins the hosts over ssh, the plan's Flow rows
and the edge deltas, writes fleet.json), `scripts/hearth/hearth_edges.py` (per-subject counts of the INBOX_/TEAM_ streams as the
checker user), `systemd/hearth-feed.service` (user unit).

**Pins:** pane classes (dialog, busy, walled, idle, unknown) and model/ctx bits; the mailbox line and its time; redaction of a
fake token on the line it sits on, and every line dropped with a named error when the gitleaks pass fails or its report is bad;
the holding unit is the one whose cgroup holds the holder pid, queued = n-1; Flow row choice by state then newest, blocked_since
from state_at; edge deltas are rises only (a fall or the first tick is no edge), a team fans out to its members' hosts;
edges_error when the broker read fails; an unreachable host keeps its last-seen lanes as unknown with empty lines and
"host unreachable"; the file is written by rename at 0640 in a 0750 dir.

**Mutants (red first):** M1 no redaction (5 red), M2 a failed pass keeps its lines (4), M3 holding always true (1), M4 no
clamp on a fall (1), M5 blocked_since always set (1), M6 mode 0644 (1), M7 no dialog class (1), M8 an unreachable host
forgotten (1); the suite against main's tree: 51 red. Run hrd-hearthmut2 (serialhub small, heavy-run exit 0 at 14:22:44)
at 53398252. The unit pin (3 checks) came after that run; its mutant, a wrong ExecStart path, is red.

**Live checks:** a familiar tick 13:18 (4 hosts reachable, 13 lanes each with a Flow row, 6 gate units, 0 errors, mode 0640);
the edges positive control 13:19 (one raven send counted as one edge, morpheus-raven to sen).

**Not covered:** the palace redaction needles (v1 is gitleaks only, per the contract); a real broker in the suite (edges are
stubbed; the live control above is the check); why two lanes read unknown in the live tick (money, teamclaude) was not looked
into.

**PR:** 596. Order: Sen 10:5x resume item 3; contract additions Sen 12:0x (blocked_since).
