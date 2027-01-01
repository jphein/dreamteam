# The seen-mark suite passes when its caller ignores SIGINT (2026-12-30)

**Suite:** `tests/test-sen-watch-seen-mark.sh`, case 3. Friction row of 12-27 17:10. Test only: no script changes.

**Fault:** the case says TERM, HUP and INT are back to default after `emit_seen`. A background job of a script starts with SIGINT
ignored, and `trap -` goes back to what the shell started with, so the case was red there and green alone.

**Now** the case runs in a child that `env --default-signal` starts at the defaults, under a caller that ignores SIGINT.

**Checked:** with SIGINT ignored: before 7 passed and 1 failed, now 8 and 0; plain: 8 and 0. Three mutants of `emit_seen`, each
leaving one of the three signals ignored: red.

**Not covered:** a caller that ignores TERM too. The suite is red there by its own control: case 1 needs TERM to end the writer.
