# LEAD-ROTATION: the lead moves itself to a fresh session

**Who runs this: the lead, on itself, at a quiet point. A teammate never kills or rotates the lead.** A teammate
that sees `CHECK lead-transcript-size warn` or `fail` tells the lead and stops there. Every step below is run by the
lead's own session from its own pane; the last step ends that session, and nothing that has to happen after it runs
inside it. (2026-11-18: a restart of the lead run from the lead's own teammate killed the teammate and its script
before the relaunch line, and the pane sat dead for 2.5 hours.)

## Why

Claude Code keeps a session's whole history in one transcript file and re-reads it whole at some turns. A lead
session runs for weeks, so its transcript only grows: on 2026-12-19 it was 510 MB, and an I/O stall report that
morning measured 547 MB a minute read from the NVMe. A fresh session starts from a small file. What the old session
knew reaches the new one through a written handoff, not through the transcript.

`scripts/lead-transcript-size-check.sh` (docs/CHECKS.md, row `lead-transcript-size`) measures the lead's CURRENT
transcript, found by the session id in the lead record, never by "the newest file". Over 300 MB it warns: rotate at
the next quiet point. Over 500 MB it fails: rotate at the first quiet point. Both limits are settings.

## What the pieces are

- **The lead record**, `<state>/lead.session` (`<state>` = `$LEAD_WATCHDOG_STATE`, default `~/.local/state/dreamteam`):
  `session=`, `pane=`, `cwd=`, written by the lead's SessionStart hook (`scripts/lead-session-write.sh`) and read by
  `scripts/lib/lead-record.sh`. It is the only thing that says who the lead is. The lead is never a lane: the lane
  registry has no record of it, and `scripts/lane-launch.sh` refuses the lead's name.
- **The launcher**, `scripts/lead-launch.sh`: the one way the lead is started. It resumes the recorded session id in
  the lead's pane, inside the lead's named scope, on the lead's model, with the lead's mail name. It only resumes;
  it never starts a new session.
- **The watchdog**, `scripts/lead-watchdog.sh` (every 2 minutes): when the lead is gone from its pane it types the
  launcher there. On each tick it also RECONCILES: when a Claude runs in the lead's pane and names another session
  than the record, it rewrites the record to that session. Its off switch is the file `<state>/lead-watchdog.off`:
  while that file exists the watchdog does nothing at all, reconcile included.

So the rotation is: start the new session as a temporary lane, prove it answers, point the record at it, end the
temporary lane, then end the old lead with the watchdog switched on again a minute later. The watchdog then resumes
the NEW id in the lead's pane through the launcher, in the lead's scope. The old pane stays open until the new
session has answered the probe.

## Before you start

- A quiet point: no gate of yours running, no merge in progress, nothing a person is waiting on in the next minutes.
- In-process teammates of this session end with it. Every one of them has committed its work and reported, or is
  named in the handoff with what it was doing. Lanes in their own tmux sessions are not touched.
- Run the check once and note the line: `bash scripts/lead-transcript-size-check.sh`.

## The procedure

Run from the lead's own session, in the dreamteam checkout, with these set once:

```bash
STATE="${LEAD_WATCHDOG_STATE:-$HOME/.local/state/dreamteam}"
. scripts/lib/lead-record.sh && lead_record_read "$STATE/lead.session" && OLD=$LR_SID LCWD=$LR_CWD && echo "old ${OLD:0:8} in $LCWD"
NONCE=$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')
HANDOFF="$LCWD/scratch/lead/HANDOFF-rotation-$(date +%Y%m%d-%H%M).md"
```

**1. Write the handoff.** `$HANDOFF` holds what the next session must know and cannot read anywhere else: the
open work and who holds it, the watches to re-arm, the gates in flight, the asks waiting on a person, the promises with
their times, and the old session id (`$OLD`), so the old transcript can still be searched.

**2. Switch the watchdog off.** From here until step 7 it must neither relaunch nor reconcile:

```bash
touch "$STATE/lead-watchdog.off"
```

**3. Start the new session as a temporary lane** in the lead's own directory, with a one-line brief that points at
the handoff and asks for one written answer:

```bash
bash scripts/lane-launch.sh lead-next --cwd "$LCWD" --model "${LEAD_MODEL:-claude-mythos-5-1}" \
  --brief "Lead rotation: read $HANDOFF in full. Then write exactly $NONCE into $STATE/lead-rotation.ack and do nothing else until you are resumed as the lead."
```

**4. The probe: the new session answers and the registry has its id.**

```bash
for i in $(seq 60); do [ "$(cat "$STATE/lead-rotation.ack" 2>/dev/null)" = "$NONCE" ] && break; sleep 5; done
cat "$STATE/lead-rotation.ack"; echo
NEW=$(bash scripts/lane-registry.sh get lead-next | sed -n 's/^sid=//p'); echo "new ${NEW:0:8}"
```

Expected: the first line is exactly `$NONCE` (the session read the brief and acted on it), and `new` is followed by
8 hex characters that are not `${OLD:0:8}` (the session's SessionStart hook wrote its id into the registry). If
either is missing after 5 minutes, stop and roll back (below): nothing about the lead has changed yet.

**5. Point the lead record at the new session.** The record's own writer is run with the new id, from this pane
(it accepts only the lead's pane, and takes the directory from where it is run):

```bash
(cd "$LCWD" && printf '{"session_id":"%s"}' "$NEW" | bash "$OLDPWD/scripts/lead-session-write.sh")
lead_record_read "$STATE/lead.session" && echo "record ${LR_SID:0:8}"
bash scripts/lead-transcript-size-check.sh
```

Expected: `record <the new 8>`, and the check now reads the NEW, small transcript:
`CHECK lead-transcript-size ok · lead transcript 0 MB (session <the new 8>), warn over 300 MB, fail over 500 MB · …`

**6. End the temporary lane.** The new session's id is not on its command line (it was started fresh), so the
launcher's search for a running lead cannot see it: it must be gone before the launcher resumes the same id, or
two processes would write one transcript.

```bash
tmux kill-session -t lead-next
bash scripts/lane-registry.sh alive lead-next; echo "alive rc $?"
bash scripts/lane-registry.sh forget lead-next
rm -f "$STATE/lead-rotation.ack"
```

Expected: `alive rc 1`. The record is forgotten so a boot relaunch never brings `lead-next` back.

**7. Retire the old session, itself.** Arm the watchdog's return first, in a transient unit that does not belong to
this session, then stop this session's own scope. The minute gives the old process time to be gone before the
watchdog looks, so its reconcile finds no Claude in the pane and leaves the new record alone.

```bash
systemd-run --user --on-active=60 --unit="lead-rotation-on-$(date +%s)" /usr/bin/rm -f -- "$STATE/lead-watchdog.off"
lead_unit "$(sed -n 's/^pane=//p' "$STATE/lead.session")" && systemctl --user stop "$LR_UNIT.scope"
```

This is the last command the old session runs. If the old lead was not started by the launcher (no scope is
active), end it by its process instead: the `claude` process that is a child of the pane's shell.

## After: the new lead checks itself

Within about 3 minutes the watchdog sees the pane without a lead and types the launcher there, which resumes the new
id in the lead's scope with the relaunch brief. The new lead's first turn runs:

```bash
STATE="${LEAD_WATCHDOG_STATE:-$HOME/.local/state/dreamteam}"
. scripts/lib/lead-record.sh && lead_record_read "$STATE/lead.session" && echo "record ${LR_SID:0:8}"
lead_id_holders "$LR_SID"
cat ~/.local/state/checks/lead-liveness.line
bash scripts/lead-transcript-size-check.sh
```

Expected: `record <the new 8>`; one `<pid>(claude)` line (the launcher put the id on the command line); `CHECK
lead-liveness ok · …`; and `CHECK lead-transcript-size ok · lead transcript <a few> MB (session <the new 8>) …`.
Then it re-reads `$HANDOFF` and re-arms its watches.

## Rolling back

- **Before step 5** (the probe failed): `tmux kill-session -t lead-next`, `bash scripts/lane-registry.sh forget
  lead-next`, `rm -f "$STATE/lead-watchdog.off" "$STATE/lead-rotation.ack"`. The record was never changed.
- **After step 5, before step 7**: run the step-5 writer again with `$OLD` instead of `$NEW`, end the temporary
  lane (step 6), remove the off switch. The old session keeps running.
- **After step 7, no lead within 5 minutes**: a person runs `bash scripts/lead-launch.sh` in the lead's pane (its
  refusal line says why). If the new id cannot be resumed, write the record back to `$OLD` with the step-5 writer,
  setting `TMUX_PANE` to the lead pane's id (`tmux display -p -t <lead pane> '#{pane_id}'`), and launch again: the
  old transcript is still there.

## What this procedure does not have yet

These are listed so they can be built on their own; the steps above work around each one.

- No verb records a replacement lead id: step 5 feeds a hand-made SessionStart payload to the hook's writer.
- No launch of a FRESH lead: `lane-launch.sh` refuses the lead's name and `lead-launch.sh` only resumes, so the new
  session starts as a temporary lane and is resumed by the launcher afterwards (a gap of up to one watchdog tick plus
  the launch, with no lead).
- A fresh session's id is not on its command line, so nothing but step 6 keeps two processes off one transcript.
- The arming of the watchdog's return (step 7) is a transient unit, not part of any script.
