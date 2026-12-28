# lead-watchdog: --dry-run and --dry-run --as-if-down

**Suite:** `tests/test-lead-watchdog.sh` (a new DRY RUN group at the end) and `tests/perturb-lead-watchdog-dry.sh` (new, 15
mutants).

**Why:** before the fleet host's reboot window, the lead watchdog has to be shown doing the right thing when the lead's tmux
session is gone. With the lead alive, a real tick only says "ok", and the one way to see the relaunch path was to kill the lead.

**Change:** `scripts/lead-watchdog.sh --dry-run` makes every look a real tick makes (the record, the reconcile with the live
pane, the pane child, the host-wide id search, the scope, client activity, the hour's budget, session/window/pane/prompt state)
and says what it would report, mail, make and type. `--as-if-down` (only with `--dry-run`) takes the lead's session, pane and
process as gone: what the gate finds alive is shown and set aside, and the plan says what it would make (with or without a tmux
server) and the one line it would type. A dry run makes no directory, opens and takes no lock (a real tick is never told "the
lock is held" by it), writes no check line, sends no mail, keeps the relaunch history unrewritten, rewrites no lead.session,
and makes, respawns and types nothing. Every line starts with `DRY `. `--as-if-down` alone and any unknown argument exit 2;
each as-if-down branch also tests `DRY`, so a slip in the parser can never turn a real tick's gate off.

**Pins:** argument refusals (2); no state dir made and no mail when there is no record; a live lead gives the ok report and no
plan; as if down with a live lead: the gate's finding shown, the session it would make in the recorded directory, the typed
line with the locked state path, the verdict, an existing lead.lock left as it was, the live process the same one; the lead
dead at a prompt; the session gone (server up); the budget counted and the history file byte-identical (its old line kept);
a held lock neither waited on nor taken; the kill switch reported and left; a stale record shown with what it would become
and not rewritten. Each case checks that nothing was typed, made, written or mailed.

**Red first:** the new group against main's script is red (`r2-suite-old.log`), green against this one (`r2-suite-new.log`);
the 15 mutants (`tests/perturb-lead-watchdog-dry.sh`) each red. Counts are in the PR's gate comment.

**Not covered:** the last gate inside the dry plan (the gate before it always decides first in a dry run); the "no tmux server"
plan line is shown by hand, not pinned (the suite always has its private server up); the launcher's own launch-time checks
(`lead-launch.sh` has no dry run).

## lane-type.sh --exit (same PR, Sen 06:4x; TOOLING-FRICTION 2026-12-22 06:36)

**Suite:** `tests/test-lane-type-exit.sh` (new; a private tmux server, a stub `claude` that writes its own sessions file and
on /exit shows the dialog captured from Claude Code 2.1.355, `tests/fixtures/exit-dialog-pane.txt`) and
`tests/perturb-lane-type-exit.sh` (new, 23 mutants).

**Why:** an /exit met the "Background work is running" dialog; answering 2 ("Move to background and exit") re-homed the
conversation into a resumed background session that ran beside the fresh lane. The dialog was captured live from a
throwaway Haiku session with one background `sleep 600`; answering 1 there ended Claude, its shell and the sleep, and
afterwards no process carried the session id and none held its transcript (the green case, by hand).

**Pins:** /exit with no dialog; the dialog answered 1 once and /exit typed once; the RED case (a process still carrying the
session id after the exit, as the 06:35 duplicate did: exit 3, NOT clean, named) with its control (answer 2 leaves such a
process); a holder of `<sid>.jsonl` with no id in its command line; a dialog of that title with another option 1 never
answered; a Claude that does not end; no sessions file, a sessions file whose procStart is not the process's own, no Claude
in the pane: nothing typed; usage 22.

**Holders are named, never decided by a command line (Sen 08:0x; TOOLING-FRICTION 03fe151):** at 08:00 a `pgrep -af <sid>`
match was familiar's tmux server, which keeps the argv of the first `new-session … claude --resume <sid>` it forked; killing
it ended every lane and the lead. The proof is an open fd on `<sid>.jsonl`; every holder is printed with comm, parent and
child count; a Claude comm holding the transcript is "a leftover Claude"; a command-line match whose comm is tmux, or that
has more than one child, is "infrastructure, not a leftover". Any holder is exit 3; the script stops nothing. Pinned: a
tmux-server-shaped process (comm `tmux: server`, the id in its argv: named infrastructure, still running after), a
process with two children (the same), a Claude-comm fd holder (a leftover Claude), a `sleep` fd holder and a `sleep`
argv carrier (named, neither called infrastructure nor a leftover Claude). Mutants E9 to E11.

**xreview round 1 (7 findings, fixed):** watchdog: a dry run never runs the test hook (D13); after a would-rewrite the dry
run decides from the record as it would have been rewritten, held in memory (D14; a stale and a corrupt record pinned).
`--exit`: the Claude must own the pane's input (its process group is the terminal's foreground group; E12, a background-job
Claude pinned); the screen must show an input box and no dialog before any key (E13, a dialog already up pinned); the
active dialog is read as one block from its last title to the end of the screen, options 1-3 and one footer, nothing
after it (E14, a known dialog above an unknown one pinned); a deleted transcript still counts (E15); the fd scan reads
this user's processes, and one whose open files cannot be read and that is younger than the Claude is "not proven",
exit 3 (E16). Older unreadable processes are named in the clean line: on the lane host five always are (sd-pam,
fusermount3, gpg-agent, ssh-agent, an sshd session), so "any unreadable process" would make every exit unprovable.

**xreview round 2 (6 findings; 5 fixed, 1 declined):** watchdog: a dry run never reopens the record it replaced in
memory, and the display-only read of a valid one is bounded (D15; a FIFO at the record pinned). `--exit`: the Claude's
controlling terminal must be the pane's terminal, not only foreground on its own (E17; a Claude that made itself a session
on a new terminal pinned); the dialog must be exactly the known one: the exact title, the task list, options 1-3 with their
texts in order, the one footer (E18, E19; a changed title, option 2 and option 3 pinned); the sessions file is read as the
watchdog reads it: no symlink, a regular file of this user's on the open descriptor, at most 64 KiB (E20, E21; a symlink
and a 70 KB file that is valid JSON once cut pinned); in the fd scan an unreadable status or descriptor is a gap, never
"gone" (E22, E23; pinned on a made-up /proc, the scan's root being an argument for the tests), and an unreadable process
whose age cannot be read is not proven. Declined (#1): counting OLDER unreadable processes against clean. A leftover of
this Claude is its descendant and so younger; the older ones are named in the clean line as not read, and the script's
header states the limit.

**Not covered:** option texts of other Claude Code versions (any change is refused, not answered); a Claude deeper
than the pane's first child; a sessions file owned by another user (needs root to make); an unreadable process whose
start time cannot be read (the same user can always read /proc/<pid>/stat); an older unreadable process that holds the
transcript (named as not read, by design).

**Order:** Flow row f5640d41 (Sen 2026-12-22 06:0x, re-scoped: the watchdog survives a reboot; the registry guard stands).
