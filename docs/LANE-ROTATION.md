# LANE-ROTATION: a lane moves to a fresh session

**Who runs this: the lane itself, at a quiet point, when `CHECK lane-transcript-size` names it.** The lead may ask
for a rotation; the lane does it. **The old session ends only after the new one has answered.** Until then the old
session is the lane and keeps everything it holds.

The lead has its own procedure, `docs/LEAD-ROTATION.md`, which this one follows step for step. A lane is simpler:
it has no watchdog, no lead record and no stamp key. Its record is in the lane registry (`scripts/lane-registry.sh`).

## Why

Claude Code re-reads a session's whole transcript at some turns. A lane session runs for days or weeks, and its
transcript only grows. On 2026-12-19 four transcripts on the fleet host were over 1 GB each, and each re-read fed an
NVMe stall. The same day, measured as RSS plus swap, **a lead or lane session 8 days old
held 1.1 to 1.6 GB of memory, and a session started fresh held about 0.1 GB**; sessions 5 days old held 0.75 to
0.82 GB. A rotation returns nearly all of what an old session holds. The check says when: `scripts/lane-transcript-size-check.sh`
(warn over 300 MB, fail over 500 MB; docs/CHECKS.md).

## What moves and what does not (read from the code)

- **The registry record** (`<registry>/<lane>.lane`) holds `sid=` and `pane=`. The boot relaunch
  (`scripts/lane-relaunch.sh`) resumes `sid` in the lane's tmux session. The check measures `sid`'s transcript.
  Step 6 writes the new id into it.
- **Mail and wake bind by PANE.** The raven bridge delivers into "the one live session in a target's pane", so
  whichever session sits in the lane's pane gets its live mail. Every message is first a line in the lane's mailbox
  file (`~/.local/state/agent-mail/<lane>.md`), so mail that arrives during the overlap is held, not lost.
- **`lane-launch.sh` refuses a tmux session name that exists.** So the new session starts as a temporary lane,
  `<lane>-next`, and is swapped into the lane's pane (step 5), as the lead's rotation does.
- **The old session's long jobs end with it.** Background shells, monitors and session crons belong to the Claude
  process that started them. They are dealt with first (step 1).

## The handoff file

`$HANDOFF` (`<lane directory>/scratch/<lane>/HANDOFF-rotation-<YYYYmmdd-HHMM>.md`, or the lane's own HANDOFF.md
with a rotation section) has:

- **old session**: the old id, so its transcript can still be searched.
- **open work**: what is in flight, with worktree, branch, head and the next step of each.
- **long jobs**: each long job of the old session, and what was done with it (step 1).
- **crons**: each session cron with its schedule and prompt, for the new session to arm again.
- **promises**: what the lane owes, to whom, by when (Flow rows by id).
- **in-process teammates**: each teammate of the old session with its state. They end with the old session.
- **mailbox line**: the line count of the lane's mailbox when the old session stopped reading (step 4).

## Before you start

- **Pick a quiet point:** no gate of yours mid-run on this host, no merge in progress, nothing a person is waiting
  on in the next minutes.
- **Note the check's line:** `bash scripts/lane-transcript-size-check.sh`.

## The procedure

The OLD session runs steps 1 to 6 in its own pane, in the dreamteam checkout.

**Panes and positions.** The record's `pane=` is a POSITION (`session:window.pane`), and so is `$LPANE`. `tmux
swap-pane` moves a pane id (`%N`) together with its process: after step 5 the lane's position holds the new session,
and the new session keeps `$NEWPANE` while the old one keeps the id it had. So a record is never given a `%N`, and
anything that does hold a `%N` still reaches the process it named, not the lane's place.

**Helpers.** `pane_claude`, `pane_sid`, `unit_of`, `rotation_back` and `rotation_retire` are in
`scripts/lib/rotation.sh`. Each block below that calls one sources it, so it works for either session, in any shell.

Set these once:

```bash
. scripts/lib/rotation.sh
: "${LANE:?set LANE to the name of this lane: its tmux session name and its registry name}"
REC=$(bash scripts/lane-registry.sh get "$LANE") || echo "no record: stop"
OLD=$(sed -n 's/^sid=//p' <<<"$REC"); LCWD=$(sed -n 's/^cwd=//p' <<<"$REC"); LPANE=$(sed -n 's/^pane=//p' <<<"$REC")
LMODEL=$(sed -n 's/^model=//p' <<<"$REC")
echo "old ${OLD:0:8} in $LCWD at $LPANE${LMODEL:+ on $LMODEL}"
NONCE=$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')
ACK="$LCWD/scratch/$LANE/rotation.ack"; mkdir -p "$(dirname "$ACK")"
HANDOFF="$LCWD/scratch/$LANE/HANDOFF-rotation-$(date +%Y%m%d-%H%M).md"
MBOX="$HOME/.local/state/agent-mail/$LANE.md"
```

**1. Long jobs first.** For each long job the old session started (background shells, monitors, waits on a gate):
- let it finish, if it ends within the quiet window; or
- move it out of the session: a gate goes through `scripts/heavy-run.sh` as its own detached run, a watcher becomes
  a one-line note for the new session to start again; or
- stop it by its own pid, never by a pattern.

Write each one and what was done with it into the handoff's **long jobs** field, and every session cron into
**crons**. Nothing that must outlive the old session is left running under it.

**2. Write the handoff.** Fill in every field except the mailbox line.

**3. Start the new session as a temporary lane** in the lane's directory, on the lane's model. Its brief asks for one
written answer, then a wait:

```bash
bash scripts/lane-launch.sh "$LANE-next" --cwd "$LCWD" ${LMODEL:+--model "$LMODEL"} \
  --brief "Lane rotation: you are about to become the lane $LANE. Write exactly $NONCE into $ACK, then wait for a message that starts with 'rotation: you are $LANE'."
```

**4. Probe it: it answers, and the registry has its id. Then stop reading mail.**

```bash
. scripts/lib/rotation.sh
for i in $(seq 60); do [ "$(cat "$ACK" 2>/dev/null)" = "$NONCE" ] && break; sleep 5; done
cat "$ACK"; echo
NEW=$(bash scripts/lane-registry.sh get "$LANE-next" | sed -n 's/^sid=//p'); echo "new ${NEW:0:8}"
[ -n "$NEW" ] && SEEN=$(pane_sid "$LANE-next:0.0") && [ "$SEEN" = "$NEW" ] && echo "$LANE-next runs the new id"
NEWPANE=$(tmux display -p -t "$LANE-next:0.0" '#{pane_id}'); echo "new pane $NEWPANE"
echo "mailbox line: $(wc -l < "$MBOX")" >> "$HANDOFF"
```

Expected: the nonce; `new` and 8 hex characters that are not `${OLD:0:8}`; `<lane>-next runs the new id`;
`new pane %N`. If any is missing after 5 minutes, roll back (below): nothing about the lane has changed yet.
From the mailbox line on, the old session starts no work and answers no mail.

**5. Swap the panes, and verify by pane and process.** The new session moves into the lane's pane, the old one into
`<lane>-next:0.0`:

```bash
. scripts/lib/rotation.sh
tmux swap-pane -d -s "$LANE-next:0.0" -t "$LPANE"
[ "$(tmux display -p -t "$LPANE" '#{pane_id}')" = "$NEWPANE" ] && echo "lane pane is the new pane"
[ "$(pane_sid "$LPANE")" = "$NEW" ] && echo "lane pane runs the new id"
[ "$(pane_sid "$LANE-next:0.0")" = "$OLD" ] && echo "$LANE-next runs the old id"
```

Expected: all three lines. If any is missing, roll back (below). Do not swap by hand: the rollback does the one reversal.

**6. Write the new id into the lane's record, read it back, and hand over.** This is the old session's last act:

```bash
bash scripts/lane-registry.sh record "$LANE" --sid "$NEW" --pane "$LPANE"
[ "$(bash scripts/lane-registry.sh get "$LANE" | sed -n 's/^sid=//p')" = "$NEW" ] && echo "record ${NEW:0:8}"
bash scripts/lane-transcript-size-check.sh
AGENT_MAIL_FROM="$LANE" agent-mail send "$LANE" "rotation: you are $LANE. Read $HANDOFF, then run step 7 of docs/LANE-ROTATION.md. The old session is in $LANE-next:0.0."
```

Expected: `record <the new 8>`, and the check no longer names this lane. The mail reaches the new session through
the pane binding, so it also proves that mail moved. If the new session has not acted on it within 2 minutes, type
the same line into the lane's pane.

**The NEW session runs step 7, as its first act as the lane:**

**7. Retire the old session, then pick the work back up.** The kill comes AFTER the swap, never before it: before
the swap, `<lane>-next` holds the NEW session. The guard refuses the kill unless the lane's pane holds this id and
`<lane>-next` does not:

```bash
. scripts/lib/rotation.sh
: "${LANE:?set LANE to the name of this lane}"
NEW=$(bash scripts/lane-registry.sh get "$LANE" | sed -n 's/^sid=//p'); LPANE=$(bash scripts/lane-registry.sh get "$LANE" | sed -n 's/^pane=//p')
NSID=$(pane_sid "$LPANE"); OSID=$(pane_sid "$LANE-next:0.0")
if [ "$NSID" = "$NEW" ] && [ -n "$OSID" ] && [ "$OSID" != "$NEW" ]; then
  rotation_retire "$LANE-next" "$OSID" && echo "old session retired" && bash scripts/lane-registry.sh forget "$LANE-next"
  bash scripts/lane-registry.sh alive "$LANE" && echo "$LANE alive"
else echo "REFUSED: $LANE-next holds the new id, or the lane's pane does not: swap first"; fi
```

Then:
1. Read the lane's mailbox from the handoff's mailbox line (`tail -n +<line + 1> ~/.local/state/agent-mail/<lane>.md`)
   and answer what is waiting.
2. Arm the handoff's crons again, and start again the watchers it lists.
3. Re-spawn or re-brief each in-process teammate the handoff lists as not done.
4. Run the check once: `bash scripts/lane-transcript-size-check.sh` no longer names this lane.

## A new session in another window

**Not supported.** The rotation is complete only through the swap (steps 5 to 7). A new session left in a second window
or tmux session is not the lane: the registry's SessionStart hook leaves the record alone while
the recorded pane still holds the old session, step 7 cannot retire anything, and no record is written for it by hand.
Swap it into the lane's pane (step 5, with its pane as the temporary one), or roll back.

## Rolling back

One rollback, for a failure at any step up to step 7. The OLD session runs it, with `LANE`, `LPANE`, `OLD`, `NEW` and
`ACK` still set from the steps above (`NEW` may be empty when the new session never registered):

```bash
. scripts/lib/rotation.sh
if rotation_back "$LPANE" "$LANE-next:0.0" "$OLD" "$NEW"; then
  bash scripts/lane-registry.sh record "$LANE" --sid "$OLD" --pane "$LPANE"
  if [ "$(bash scripts/lane-registry.sh get "$LANE" | sed -n 's/^sid=//p')" = "$OLD" ]; then
    echo "record ${OLD:0:8}"
    rotation_retire "$LANE-next" "$NEW" && { bash scripts/lane-registry.sh forget "$LANE-next"; rm -f -- "$ACK"; }
  fi
else echo "REFUSED: nothing retired, nothing rewritten"; fi
```

`rotation_back` swaps at most once (not at all when step 5 never ran) and reads both panes back before anything is
retired. Expected: its line naming the old session, then `record <the old 8>`. The old session is the lane again; it
picks its work back up and reads the mail from the mailbox line. The old transcript is untouched throughout. On
`REFUSED`, leave both sessions running and ask the lead. A temporary pane that "could not be judged" holds a live
process with no readable session: look at it (`tmux capture-pane -p -t "$LANE-next:0.0"`) before anyone ends it.
`rotation_retire` refuses when the temporary session holds any other live pane: look at every pane of it first
(`tmux list-panes -s -t "=$LANE-next"`). It also refuses when a judged pane changed, and says `incomplete
retirement` when the session still has panes afterwards. Either way nothing is reported retired and the temporary
record is kept: look at the panes, end them by hand once seen, then `bash scripts/lane-registry.sh forget
"$LANE-next"` and `rm -f -- "$ACK"`. A process replaced inside a pane, with no respawn, between its last check and the
kill (typically milliseconds, potentially longer under contention) is not caught. A respawn, or a window another
session links in, is refused by tmux itself in the kill.

## What this procedure does not have yet

These go in the PR body. Nothing here builds them.

- **The new session's mail does not carry the lane's name until its first relaunch.** `lane-launch-lib.sh` sets
  `AGENT_MAIL_FROM` to the name it launched, and leaves it unset for a name raven does not know, which `<lane>-next`
  normally is (it says so on stderr). Until the boot relaunch (or a resume through `lane-launch.sh <lane>
  --sid <new>`), the new session prefixes its mail commands with `AGENT_MAIL_FROM=<lane>`, as step 6 does.
- **The new session runs in the `lane-<lane>-next` scope** that `lane-launch.sh` named, not `lane-<lane>`, until its
  first relaunch. Lane tooling that acts on scopes by name sees the wrong name for it until then.
- **No timer runs either check yet.** Both are run by hand until their units come in their own reviewed PR.
- **No verb rotates a lane in one command.** The steps above are typed; a `lane-rotate.sh` is a later change.
