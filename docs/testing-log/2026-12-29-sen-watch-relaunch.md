# sen-watch.sh runs an ended plan-chat watch again (2026-12-29)

**Suite:** `tests/test-sen-watch-relaunch.sh` (18 checks). Friction row 361, Flow 2f2ca743.

**Change:** `plan_chat_loop` runs `plan-chat watch` again whenever it ends, after 5 s, doubling to 60 s. It asks again for a
held lock, says each case at most once an hour (a stamp file, so a restart of the script does not repeat it), and ends when
nobody reads its output.

**Pins:** a SIGKILLed child is back; the wait doubles to its cap; one line per kind, also across a restart; a held lock is
taken once free; the loop ends with its parent and with its reader. CONTROL: the old command line gives up after one run.

**Red first:** against the old script 3 of the first 4 checks fail and the suite stops there. Mutants, one copy each, all red:
no cap (2a), no stamp (2b, 2c, 3b, 3d), a gone reader ignored for the child's lines (6b) and for the loop's own (6a), "taken"
always said (3d).

**mawk (found by the full suite on a host whose awk is mawk):** the child's lines went through awk, and mawk keeps a pipe's
lines until the writer ends, so a message was shown only once its watch had ended (1a, 3a, 3b, 3d red there; green with
gawk). A bash read loop passes each line on at once; check 1 says that a message arrives while its watch still runs.

**Not covered:** the real plan-chat (a stub takes the lock); a whole sen-watch run with a child that dies; the 5 s, 60 s and
one-hour defaults over real time. A reader that goes while the child is silent is noticed only at the next line.
