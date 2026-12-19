# LEAD-ROTATION: the lead moves itself to a fresh session

**Who runs this: the lead, on itself, at a quiet point. A teammate never kills or rotates the lead.** A teammate
that sees `CHECK lead-transcript-size warn` or `fail` tells the lead and stops there.

**A live lead at every instant.** The new session is started and proven before anything about the lead changes. The
old session hands over and stops acting. The new session, by then the lead, retires the old one. No step leaves the
lead's pane without a running lead, and none ends a session from inside a script that still has steps to run.
(2026-11-18: a restart of the lead, run from the lead's own teammate, killed the teammate and its script before the
relaunch line, and the pane sat dead for 2.5 hours.)

## Why

Claude Code keeps a session's whole history in one transcript file and re-reads all of it at some turns. A lead
session runs for weeks, so its transcript only grows. On 2026-12-19 it was 510 MB, and an I/O stall report that
morning measured 547 MB a minute read from the NVMe. A fresh session starts from a small file. What the old session
knew reaches the new one through a written handoff, not through the transcript.

`scripts/lead-transcript-size-check.sh` (docs/CHECKS.md, row `lead-transcript-size`) measures the lead's CURRENT
transcript. It finds that transcript by the session id in the lead record, never by "the newest file".
- Over 300 MB it warns: rotate at the next quiet point.
- Over 500 MB it fails: rotate at the first quiet point.
- Both limits are settings.

## What decides who the lead is (read from the code)

**The lead record.** `<state>/lead.session` holds `session=`, `pane=` and `cwd=`. (`<state>` is
`$LEAD_WATCHDOG_STATE`, default `~/.local/state/dreamteam`.)
- The lead's SessionStart hook writes it (`scripts/lead-session-write.sh`), and only for a session in the lead's
  pane, `<lead session>:0.0`.
- `scripts/lib/lead-record.sh` reads it for the watchdog and the launcher.
- `scripts/lead-stamp` (`is_lead`) and `scripts/stamp-guard.py` read it: the lead-stamp key belongs to the session
  id it names.
- `scripts/lane-style-hook.sh` reads it too.
- The lead is never a lane. The lane registry has no record of it, and `scripts/lane-launch.sh` refuses its name.

**The writer takes no arguments.**
- It reads the SessionStart payload (`{"session_id": "<id>"}`) on stdin.
- It takes the pane from `$TMUX_PANE`, as tmux reports it, and the directory from where it runs.
- It writes only when that pane is the lead's pane.
- Run by hand, it is given the same JSON on stdin, from a process in the lead's pane. The record is read back after.

**Mail and wake bind by PANE, not by the record.**
- The raven bridge's config names the lead's wake target as a tmux pane (`wake: {<lead>: "<lead session>:0.0"}`).
- Its injector (raven `internal/peer/inject.go`) looks up "the one live session in a target's pane" at the moment
  it delivers.
- So whichever session sits in the lead's pane gets the lead's live mail and wake pokes.

**Mail sent during the overlap is held, not lost.**
- Every message is first written as a line in the lead's mailbox file, `~/.local/state/agent-mail/<lead>.md`
  (`agent-mail` header, "Mailbox").
- Only then does the bridge try to deliver it into a session. When it cannot, it falls back to a wake, then to the
  file, "which already holds the mail" (inject.go).
- When the broker is down, `agent-mail send` puts the message in raven's spool, which sends it, in order, when the
  broker is back.
- The new lead reads the mailbox from the line the handoff names, so a line that reached the old session during
  the overlap is read again.

**plan-chat binds by its watch cursor.**
- Each message is a row in the plan's database. `plan-chat watch` resumes after the cursor it saved in its
  `watch.json`.
- `plan-chat inbox` lists every message with no reply yet. The lead's presence on /chat drops while no watch runs.
- In `uds` delivery mode the target is a tmux session (`plan-chat target`, default `tmux:<lead session>`). That is
  not the record either.

**So there are two handover instants, run back to back with the watchdog off:**
- Rewriting `lead.session` (step 6) moves the stamp key and the watchdog's idea of the lead. This is THE handover.
- Swapping the panes (step 7) moves live mail, wake, and the watchdog's pane check.

## What the watchdog does around a rotation (read from the code)

`scripts/lead-watchdog.sh` runs every 2 minutes from `dreamteam-lead-watchdog.timer`. Its off switch is
`<state>/lead-watchdog.off`. While that file exists the watchdog does nothing at all, reconcile included. The
switch is on from step 2 to step 9; turning it off is a numbered step with its own probe. **A rotation that leaves
the watchdog off has failed.**

Once the switch is off again, the new lead sits in the lead's pane, but it was started as a lane. So its id is not
on its command line, and it is not in the lead's named scope. Here is what each part of a tick does with that:

- **Reconcile** looks only at the lead's pane (`$DREAMTEAM_LEAD_PANE`, default `<lead session>:0.0`). It counts the
  pane's own process as the nearest level.
  - It reads that Claude's sessions file (`~/.claude/sessions/<pid>.json`, through `lib/session_meta.py`), which
    names the NEW id. The record names the NEW id too, so nothing is rewritten.
  - The old session, by then in `lead-next`, is never looked at.
- **Liveness, step 1**, is "the lead's pane has a running child" (`pgrep -P` of the pane's pid).
  - A lane's pane runs `bash -lc '…; claude …'`, and bash replaces itself with claude. So the pane's process is
    the new lead itself, and step 1 sees the lead only while that claude has a child process (MCP servers, a
    tool's shell).
  - On 2026-12-19, 22 of 22 pane-level claude processes on the fleet host had one. That is not guaranteed.
  - On a tick where it has none, step 1 misses. The gate's other two tests miss too: the id is not on any command
    line, and the lead's scope ended with the old session. The pane then fails the shell-prompt test, and the
    watchdog would run `respawn-pane -k`, killing the new lead mid-turn, then type the launcher, which resumes the
    same id.
  - **This is open: see "What this procedure does not have yet". Do not run the procedure until it is closed.**
- **`lead_id_holders` reads wrong for the new lead.** It finds no holder, because the id is not on any command line.
  This lasts until the next relaunch through `lead-launch.sh` resumes the recorded id in the lead's scope, with the
  id on the command line.
  - A relaunch happens only when the lead is gone from its pane, so the window lasts until a quiet point where the
    lead chooses to be relaunched, or until a crash.

## The handoff file

`$HANDOFF` (`<lead directory>/scratch/lead/HANDOFF-rotation-<YYYYmmdd-HHMM>.md`) has these fields:

- **old session**: the old id, so its transcript can still be searched.
- **open work**: who holds what, gates in flight, merges in progress.
- **asks and promises**: asks waiting on a person, and promises with their times.
- **in-process teammates**: every teammate of the old session, with its state (done and reported, or what it was
  doing and where its work is). They end with the old session. The new lead re-spawns or re-briefs each one that
  was not done.
- **watches**: the watch loops to start (`scripts/watch-once.sh`, both modes).
- **mailbox line**: the line count of the lead's mailbox when the old lead stopped its watches. It is filled in at
  step 5, and the new lead reads every line after it.
- **plan-chat**: nothing to record. `plan-chat inbox` lists every message with no reply.

## The procedure

The OLD lead runs steps 1 to 8 in its own session, in the dreamteam checkout. Set these once:

```bash
STATE="${LEAD_WATCHDOG_STATE:-$HOME/.local/state/dreamteam}"
: "${LEAD_MODEL:?set LEAD_MODEL to the model of the lead, as the launch-env file names it: the rotation does not guess}"
. scripts/lib/lead-record.sh && lead_record_read "$STATE/lead.session" && OLD=$LR_SID LCWD=$LR_CWD LPANE=$LR_PANE
echo "old ${OLD:0:8} in $LCWD at $LPANE"
NONCE=$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')
HANDOFF="$LCWD/scratch/lead/HANDOFF-rotation-$(date +%Y%m%d-%H%M).md"
MBOX="$HOME/.local/state/agent-mail/${AGENT_MAIL_FROM:?the lead names its mailbox}.md"
pane_sid() {   # pane_sid <tmux target>: the session id of the ONE Claude in that pane (its own process or a child)
  local pp p n=0 got=""
  pp=$(tmux display -p -t "$1" '#{pane_pid}') || return 1
  for p in "$pp" $(pgrep -P "$pp"); do
    [ -f "$HOME/.claude/sessions/$p.json" ] || continue
    n=$((n + 1)); got=$(python3 -I scripts/lib/session_meta.py "$p" < "$HOME/.claude/sessions/$p.json" | cut -d' ' -f2)
  done
  [ "$n" = 1 ] && [ -n "$got" ] && echo "$got"
}
```

**1. Write the handoff.** Fill in every field above except the mailbox line.

**2. Turn the watchdog's off switch on.** It stays on until step 9.

```bash
touch "$STATE/lead-watchdog.off"
```

**3. Start the new session as a temporary lane** in the lead's directory, on the lead's model. Its one-line brief
asks for one written answer, then a wait:

```bash
bash scripts/lane-launch.sh lead-next --cwd "$LCWD" --model "$LEAD_MODEL" \
  --brief "Lead rotation: you are about to become the lead. Write exactly $NONCE into $STATE/lead-rotation.ack, then wait for a message that starts with 'rotation: you are the lead'."
```

**4. Probe it: it answers, and the registry has its id.**

```bash
for i in $(seq 60); do [ "$(cat "$STATE/lead-rotation.ack" 2>/dev/null)" = "$NONCE" ] && break; sleep 5; done
cat "$STATE/lead-rotation.ack"; echo
NEW=$(bash scripts/lane-registry.sh get lead-next | sed -n 's/^sid=//p'); echo "new ${NEW:0:8}"
[ "$(pane_sid lead-next:0.0)" = "$NEW" ] && echo "lead-next runs the new id"
NEWPANE=$(tmux display -p -t lead-next:0.0 '#{pane_id}'); echo "new pane $NEWPANE"
```

Expected output:
- The first line is exactly `$NONCE`: the session read its brief and acted on it.
- `new` is followed by 8 hex characters that are not `${OLD:0:8}`: its SessionStart hook wrote its id into the
  lane registry.
- `lead-next runs the new id`.
- `new pane %N`.

If any of these is missing after 5 minutes, roll back (below). Nothing about the lead has changed yet.

**5. Stop the old lead's watches, and fill in the mailbox line.**
- Stop the old lead's two watch-once loops (`scripts/watch-once.sh <mode>`, both modes). End each background job by
  its own pid, never by a pattern.
- Then: `echo "mailbox line: $(wc -l < "$MBOX")" >> "$HANDOFF"`.
- From here on the old session sends no stamp and starts no work.

**6. Rewrite the lead record and read it back: THE HANDOVER.** The record's own writer is run with the new id, using
the SessionStart payload's shape on stdin. It runs from this pane, which is still the lead's pane, in the lead's
directory:

```bash
(cd "$LCWD" && printf '{"session_id":"%s"}' "$NEW" | bash "$OLDPWD/scripts/lead-session-write.sh")
lead_record_read "$STATE/lead.session" && echo "record ${LR_SID:0:8} at $LR_PANE"
bash scripts/lead-transcript-size-check.sh
```

Expected output:
- `record <the new 8> at <the lead pane>`.
- The check now reads the NEW, small transcript: `CHECK lead-transcript-size ok · lead transcript 0 MB (session <the
  new 8>), warn over 300 MB, fail over 500 MB · …`.

From this instant the lead-stamp key belongs to the new session.

**7. Swap the panes, and verify by pane and process.** The new session moves into the lead's pane, and the old one
into `lead-next:0.0`:

```bash
tmux swap-pane -d -s lead-next:0.0 -t "$LPANE"
[ "$(tmux display -p -t "$LPANE" '#{pane_id}')" = "$NEWPANE" ] && echo "lead pane is the new pane"
[ "$(pane_sid "$LPANE")" = "$NEW" ] && echo "lead pane runs the new id"
[ "$(pane_sid lead-next:0.0)" = "$OLD" ] && echo "lead-next runs the old id"
```

Expected: all three lines. If any is missing, swap back with the same command and roll back.

**8. Hand over.** This is the old session's last act. Afterwards it only waits, and the new lead retires it:

```bash
agent-mail send "$AGENT_MAIL_FROM" "rotation: you are the lead. Read $HANDOFF, then run steps 9 and 10 of docs/LEAD-ROTATION.md. The old session is in lead-next:0.0; the nonce is $NONCE."
```

This is the first lead mail to reach the new session through the pane binding, so it also proves that mail moved.
If the new session has not acted on it within 2 minutes, type the same line into the lead's pane.

**The NEW lead runs steps 9 and 10, as its first acts as the lead:**

**9. Retire the old session, then turn the watchdog back on.** The kill comes AFTER the swap, never before it: run
before the swap, `lead-next` would still hold the NEW session. The guard refuses the kill unless `lead-next` holds
the old id and the lead's pane holds this one.

```bash
STATE="${LEAD_WATCHDOG_STATE:-$HOME/.local/state/dreamteam}"
. scripts/lib/lead-record.sh && lead_record_read "$STATE/lead.session" && NEW=$LR_SID LPANE=$LR_PANE
# pane_sid as defined in the setup above
if [ "$(pane_sid lead-next:0.0)" != "$NEW" ] && [ "$(pane_sid "$LPANE")" = "$NEW" ]; then
  tmux kill-session -t lead-next && echo "old session retired"
else
  echo "REFUSED: lead-next holds the new id, or the lead's pane does not: swap first"
fi
bash scripts/lane-registry.sh alive lead-next; echo "alive rc $?"
bash scripts/lane-registry.sh forget lead-next
rm -f -- "$STATE/lead-rotation.ack"
rm -f -- "$STATE/lead-watchdog.off"
[ ! -e "$STATE/lead-watchdog.off" ] && echo "switch gone"
systemctl --user is-active dreamteam-lead-watchdog.timer
systemctl --user start dreamteam-lead-watchdog.service; cat ~/.local/state/checks/lead-liveness.line
lead_record_read "$STATE/lead.session" && echo "record still ${LR_SID:0:8}"
```

Expected output:
- `old session retired`;
- `alive rc 1`;
- `switch gone`;
- `active`;
- a `CHECK lead-liveness ok · pane <the lead pane> has a running child …` line, not `warn · watchdog off`;
- `record still <the new 8>`: the tick just run reconciled nothing away.

The lane record is forgotten so a boot relaunch never brings `lead-next` back. If the switch cannot be removed, or
the line is not `ok`, the rotation has failed: fix it now, before anything else.

**10. Start the watches, read what came in, and pick the team back up.**
1. Start `scripts/watch-once.sh` in both modes as background jobs.
2. Read the lead's mailbox from the handoff's `mailbox line` (`tail -n +<line + 1>
   ~/.local/state/agent-mail/<lead>.md`), and answer what is waiting.
3. Run `plan-chat inbox` and answer what is waiting.
4. Re-spawn or re-brief each in-process teammate the handoff lists as not done.
5. Run the check once: `bash scripts/lead-transcript-size-check.sh` reads `ok` with the new id and a few MB.

## Rolling back

- **Before step 6** (a probe failed, or anything else):
  - end the temporary lane: `tmux kill-session -t lead-next`, then `bash scripts/lane-registry.sh forget lead-next`;
  - `rm -f "$STATE/lead-watchdog.off" "$STATE/lead-rotation.ack"`;
  - restart the old lead's watches if step 5 stopped them.

  The record was never changed.
- **After step 6, before step 7:** run step 6's writer again with `$OLD` instead of `$NEW` and read it back. Then do
  all of the above.
- **After step 7, before step 9:** swap back (`tmux swap-pane -d -s lead-next:0.0 -t "$LPANE"`), check with
  `pane_sid` that the lead's pane runs `$OLD`, write `$OLD` back with step 6's writer, then do all of the above.
  The old transcript is untouched throughout.

## What this procedure does not have yet

These go in the PR body. Nothing here builds them.

- **OPEN, blocks use:** the watchdog's liveness test (step 1, `pane_child`) needs a child of the pane's process. The
  new lead IS the pane's process, so a tick where it has no child would respawn the pane (see "What the watchdog
  does around a rotation").
- **No verb records a replacement lead id.** Step 6 feeds a hand-made SessionStart payload to the hook's writer.
- **No launch of a FRESH lead.** `lane-launch.sh` refuses the lead's name and `lead-launch.sh` only resumes. So the new
  lead starts as the lane `lead-next`, and until its first relaunch through `lead-launch.sh`:
  - it runs outside the lead's named scope and its OOM preference;
  - its id is not on its command line, so `lead_id_holders` finds no holder;
  - its outgoing mail carries the lane's name (`AGENT_MAIL_FROM` from `lib/lane-launch-lib.sh`), not the lead's;
  - lane tooling that acts on lane scopes by name could act on it.
- **raven learns the new session's class late.** The bridge records a session's class (`raven session register
  --hook`) on that session's next prompt or Bash call; until then, live delivery may fall back to a wake. The
  mailbox still holds every line.
- **In-process teammates of the old lead end with it.** The handoff lists them, and the new lead re-spawns or
  re-briefs them by hand.
