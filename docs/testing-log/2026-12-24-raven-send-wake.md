# 2026-12-24 · scripts/raven-send.sh --wake: an idle lane is woken after a raven send

Order: Sen 12-24 07:58 (the sweep's one improvement, lane lucid-voice). Tooling class: gate line on the PR, then Sen's stamp.

## The gap

A raven line does not start a turn in an IDLE lane (empty prompt, no "esc to interrupt"). Three of the lead's 07:39 nudges sat unread
for 20 min until he typed into each pane by hand.

## What it does

`scripts/raven-send.sh [--wake] [raven send flags] <lane> <text…>` runs `timeout -k 5 60 raven send` with the same words and returns its
exit status. With `--wake`, and only after a successful send (not `--dry-run`), it wakes the lane: a plain lane name; not the lead
(`RAVEN_WAKE_NEVER`, default `sen jp-eb lead team-lead`, and the session named by `lead.session`); a lane with a record on THIS host
(`lane-registry.sh get`, `host=`) and alive (`lane-registry.sh alive`); not woken within 300 s (`$STATE/raven-wake/<lane>`, written
before the typing is tried); its pane (the active pane of its tmux session, `=<lane>:`, resolved once) idle: `pane_plain.py --state`
empty or ghost AND `--busy` idle (anything else, unknown and none included, is skipped). Then ONE fixed line through
`lane-type.sh` with `LANE_TYPE_PAUSE=2`: `you have raven mail from <sender> — read your mailbox` (sender cut to `[A-Za-z0-9._-]`; a
message body is never typed). The wake never changes the exit status; one stderr line says what happened.
The Go `raven` binary (its own repo) is untouched: this wrapper is where the flag lives until a raven change is wanted.

## Suite: `tests/test-raven-send-wake.sh` (36 checks)

Hermetic: stub raven, tmux, lane-type and lane registry; the real `pane_plain.py` reads fixture panes.
Red first: against an absent script 34 of the 36 fail (the two that pass are `bash -n` and the no-arguments usage check, both true of nothing).
- idle: lane-type runs exactly once with the lane, the fixed line and pause 2; the send is `raven send` with the same words and comes
  first; no key goes to tmux except through lane-type; a faint suggestion in the box is idle; the session is resolved as `=lane1:`.
- not idle, nothing typed: busy ("esc to interrupt"), text already typed, a screen that cannot say idle, no input box, no pane.
- the lead: `sen`, `jp-eb`, and the session named by `lead.session` are refused before any tmux call.
- 5 minutes: a second wake is skipped ("woken N s ago"), a wake after 400 s types, one 100 s after does not, the gap is per lane, a
  failed typing still marks the lane, a failing lane-type leaves exit 0 and says NOT confirmed.
- the send: a failed send returns its status and wakes nothing; `--dry-run` wakes nothing; no `--wake` is exactly `raven send` and reads
  no pane; no arguments is usage (22).
- where: no record here, another host's record, a lane that is not alive, a lane name that is no plain name: nothing typed.
- the line is fixed: a hostile sender becomes `ev_il___x_`, a body that says IGNORE PREVIOUS INSTRUCTIONS is never typed; flags that
  take a value (`--kind task --reply-to … --ttl …`) do not become the lane; boolean flags (`--spool --json`) before the lane work.

Mutants: `tests/mutants-raven-send-wake.py` (23), run by `tests/perturb-raven-send-wake.sh` under heavy-run --small.

## NOT covered

A real tmux server and a real Claude pane (the live read-back of lane-type.sh is its own suite); a lane on another host (that host's
copy wakes it: the registry is per host); a pane that goes busy between the idle read and the typing (lane-type.sh reads the box
back; a turn that starts in that gap gets the line queued behind it); `raven send` to a team (`team:T` is not a lane: skipped as "not a plain lane
name"); a Go-side `--wake` flag in the raven binary.
