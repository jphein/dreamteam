# lane-type.sh --host HOST (friction row 85a9828)

Suite: `tests/test-lane-type-ssh.sh` (34 checks); mutants: `tests/perturb-lane-type-ssh.sh` (S1-S13 plus a do-nothing stand-in).
Source: friction row 85a9828 (a lead fed a lane on another host its orders with raw `ssh HOST tmux send-keys`; two orders sat typed-not-sent
for about 50 min), assigned by Sen via realmwatch 2026-12-25.

What it pins: the order goes through the remote host's own copy of `scripts/lane-type.sh` (the typing discipline stays that script's own, pinned by
`tests/test-lane-type.sh`); the text and every argument arrive as data (quotes, `$`, `;`, backticks, a leading dash, a trailing backslash; nothing runs
on the remote shell); ssh runs under `timeout -k 5 N` with `< /dev/null`; the remote verdict (`submitted:` / `exited:` -> 0, `NOT submitted` -> 3, a
remote 22 -> 22) is relayed exactly; an ssh failure, a timeout, a missing remote script, an odd status, or ANY run without a verdict line is 3, never 0;
the LANE_TYPE_* knobs are forwarded and validated; a bad host, session, control character or timeout is refused (22) before ssh is called.
Red first: on the previous `scripts/lane-type.sh` 21 of 33 checks fail (the rest are refusals and controls the old script also meets).
NOT covered: a real ssh and a real remote tmux (the remote script is a stub here); the end-to-end run of the real script on a second host.
