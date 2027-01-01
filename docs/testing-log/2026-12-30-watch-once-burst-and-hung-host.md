# CHECK fails that arrive together, and a host whose ssh hangs (2026-12-30)

**Suites:** `tests/test-watch-once-check-fail-burst.sh` (23 checks, new), `tests/test-sen-watch-remote-hosts.sh` (34, was 29).
Flow bb4023d7. Both faults are older than the followers for other hosts, which only made them easier to meet.

**Fault 1:** `watch-once.sh` stopped at its first line and closed the pipe. The followers had already recorded the fails behind
it as announced, so of 6 that came together 1 to 3 were printed; the rest came back only when their detail changed.
**Now** the first event still ends the watch, and what is already on its way from a source that marks its lines as said is
printed too, through the same rules, for 5 s at most: check-fail, sent, squire and plan-chat. The last writer of a follower
ignores TERM and ends with its input. Other lines behind the first event are dropped as before.

**Found in review:** the first version printed CHECK fails only. Reading the pipe to its end lets every write succeed, so
`emit_seen` marked six `[sent]` lines of one poll and one was printed; before, the closed pipe failed the write and nothing was
marked. Three rows with the real `emit_seen` and `plan_chat_loop` were red first.

**Fault 2:** an ssh that connects and then says nothing was never reported, and any first line (a login banner) counted as a
reading. **Now** a host must send a journal line within 30 s; without one the ssh is ended and tried again, and the host is
reported after 10 minutes like any other that cannot be read. A host that was read once and is quiet is left alone.

**Red first:** 16 of the first 18 checks, and 2 of 33. **Mutants:** `tests/perturb-watch-once-check-fail-burst.sh` 9, all red;
`tests/perturb-sen-watch-remote-hosts.sh` 26 (4 new), all red.

**Changed pins:** `test-watch-once-dedupe.sh` row 12 sent two CHECK fails and expected the first alone; it now expects both.
`test-sen-watch-lineatomic.sh` names the follower's pipeline by its new spelling.

**Not covered:** a real ssh. A fail printed after the 5 s, or while the watch is KILLed, can still be recorded and not shown.
A journal with no line at all in its last 200 is reported as unreadable.
