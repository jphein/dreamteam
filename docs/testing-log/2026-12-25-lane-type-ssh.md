# lane-type.sh --host HOST (friction row 85a9828)

Suite: `tests/test-lane-type-ssh.sh` (86 checks); mutants: `tests/perturb-lane-type-ssh.sh` (S1-S33, S7 split per knob a-f, plus a do-nothing stand-in; all RED).
Source: friction row 85a9828 (a lead fed a lane on another host its orders with raw `ssh HOST tmux send-keys`; two orders sat typed-not-sent
for about 50 min), assigned by Sen via realmwatch 2026-12-25.

What it pins: the order goes through the remote host's own copy of `scripts/lane-type.sh` (the typing discipline stays that script's own, pinned by
`tests/test-lane-type.sh`); the text and every argument arrive as data (quotes, `$`, `;`, backticks, a leading dash, a trailing backslash; nothing runs
on the remote shell); ssh runs under `timeout -k 5 N` with `< /dev/null`; the remote verdict (`submitted:` / `exited:` -> 0, `NOT submitted` -> 3, a
remote 22 -> 22) is relayed exactly; an ssh failure, a timeout, a missing remote script, an odd status, or ANY run without a verdict line is 3, never 0;
the LANE_TYPE_* knobs are forwarded and validated; a bad host, session, control character or timeout is refused (22) before ssh is called.
Red first: on the previous `scripts/lane-type.sh` (before this change) 21 of 33 checks failed; the r1 fixtures (verdict bound to the session and operation, no unterminated line) failed 7 of 65 on the first head.
The verdict is a complete stdout line for THIS session and the operation asked for, with remote exit 0; fixtures isolate each guard (stderr-only, verdict then exit 5/3, verdict then hang, hang ignoring TERM, unterminated, other session, session suffix, no pane id, exited: for a submit, submitted: for --exit). The remote login shell must be POSIX-sh compatible (checked with bash, dash, sh).
NOT covered: a real ssh and a real remote tmux (the remote script is a stub here); the end-to-end run of the real script on a second host.
The NUL check compares the DIGITS of both counts (a BSD-style padded count such as "      49" is a count; fixture: a padding wc stub, clean verdict exit 0, NUL verdict exit 3). S30b drops ONLY the exit status of the tr pipeline and is killed by trfail; S30 drops both statuses. wcnum (right count, then exit 1) proves the first count's status check and trfail the second's; wcfail alone proves neither (a failing wc with no output is also refused by the numeric match).
