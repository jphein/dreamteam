# LEAD-ROTATION: the lead moves itself to a fresh session

**Who runs this: the lead, on itself, at a quiet point. A teammate never kills or rotates the lead.** A teammate
that sees `CHECK lead-transcript-size warn` or `fail` tells the lead and stops there. The old session runs every
step up to the handover from its own pane. The new session runs every step after it. The old session ends itself
last, and nothing that has to happen after that runs inside it. (2026-11-18: a restart of the lead run from the
lead's own teammate killed the teammate and its script before the relaunch line, and the pane sat dead for 2.5 hours.)

## Why

Claude Code keeps a session's whole history in one transcript file and re-reads it whole at some turns. A lead
session runs for weeks, so its transcript only grows: on 2026-12-19 it was 510 MB, and an I/O stall report that
morning measured 547 MB a minute read from the NVMe. A fresh session starts from a small file. What the old session
knew reaches the new one through a written handoff, not through the transcript.

`scripts/lead-transcript-size-check.sh` (docs/CHECKS.md, row `lead-transcript-size`) measures the lead's CURRENT
transcript. It finds it by the session id in the lead record, never by "the newest file". Over 300 MB it warns:
rotate at the next quiet point. Over 500 MB it fails: rotate at the first quiet point. Both limits are settings.

## What decides who the lead is (read from the code)

**The lead record.** `<state>/lead.session` (`<state>` = `$LEAD_WATCHDOG_STATE`, default `~/.local/state/dreamteam`)
holds `session=`, `pane=` and `cwd=`.
- The lead's SessionStart hook writes it (`scripts/lead-session-write.sh`), only for a session in the lead's pane
  (`<lead session>:0.0`).
- `scripts/lib/lead-record.sh` reads it for the watchdog and the launcher.
- `scripts/lead-stamp` (`is_lead`) and `scripts/stamp-guard.py` read it: the lead-stamp key belongs to the session
  id it names.
- `scripts/lane-style-hook.sh` reads it too.
- The lead is never a lane: the lane registry has no record of it, and `scripts/lane-launch.sh` refuses its name.

**The writer takes no arguments.** It reads the SessionStart payload (`{"session_id": "<id>"}`) on stdin. It takes
the pane from `$TMUX_PANE`, asked of tmux, and the directory from where it runs. It writes only when that pane is the
lead's pane. Run by hand, it gets the same JSON on stdin, from a process in the lead's pane, and the record is read
back after.

**Mail and wake bind by PANE, not by the record.**
- The raven bridge's config names the lead's wake target as a tmux pane (`wake: {<lead>: "<lead session>:0.0"}`).
- Its injector (raven `internal/peer/inject.go`) resolves "the one live session in a target's pane" at delivery
  time. Whichever session sits in the lead's pane receives the lead's live mail and wake pokes.

**Mail sent during the overlap is held, not lost.**
- Every message is first committed as a line in the lead's mailbox file, `~/.local/state/agent-mail/<lead>.md`
  (`agent-mail` header, "Mailbox").
- Only then does the bridge try to deliver it into a session. When delivery cannot happen it falls back to a wake,
  then to the file, "which already holds the mail" (inject.go).
- When the broker is down, `agent-mail send` queues the message in raven's spool and sends it in order when the
  broker returns.

**plan-chat binds by its watch cursor.**
- Each message is a row in the plan's database. `plan-chat watch` resumes after the cursor it saved in its
  `watch.json`.
- `plan-chat inbox` lists every message with no reply yet, so nothing sent while no watch runs is lost. The lead's
  presence on /chat drops while no watch runs.
- In `uds` delivery mode the target is a tmux session (`plan-chat target`, default `tmux:<lead session>`), again not
  the record.

**So there are two handover instants:**
- Rewriting `lead.session` (step 3) moves the stamp key and the watchdog's idea of the lead.
- Swapping the panes (step 4) moves live mail, wake and the watchdog's pane check.

The record is rewritten first and the panes swapped right after, while the watchdog is off.

**The watchdog.** `scripts/lead-watchdog.sh` runs every 2 minutes from `dreamteam-lead-watchdog.timer`.
- It relaunches the lead when the lead's pane has none.
- On each tick it also RECONCILES: when a Claude runs in the lead's pane and names another session than the record,
  it rewrites the record to that session.
- Its off switch is `<state>/lead-watchdog.off`. While that file exists it does nothing at all, reconcile included.
  So the switch is on for the whole overlap, and turning it off again is a step of its own, with its own probe.
  **A rotation that leaves the watchdog off has failed.**

## Before you start

- **Pick a quiet point:** no gate of yours running, no merge in progress, nothing a person is waiting on in the
  next minutes.
- **In-process teammates of the old session end with it.** Every one of them has committed its work and reported,
  or the handoff names it with what it was doing. Lanes in their own tmux sessions are not touched.
- **Note the check's line:** `bash scripts/lead-transcript-size-check.sh`.

## The procedure

The old lead runs steps 0 to 4 in its own session, in the dreamteam checkout. Set these once:

```bash
STATE="${LEAD_WATCHDOG_STATE:-$HOME/.local/state/dreamteam}"
. scripts/lib/lead-record.sh && lead_record_read "$STATE/lead.session" && OLD=$LR_SID LCWD=$LR_CWD LPANE=$LR_PANE
echo "old ${OLD:0:8} in $LCWD at $LPANE"
NONCE=$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')
HANDOFF="$LCWD/scratch/lead/HANDOFF-rotation-$(date +%Y%m%d-%H%M).md"
MBOX="$HOME/.local/state/agent-mail/$(printf '%s' "${AGENT_MAIL_FROM:?the lead names its mailbox}").md"
```

**0. Turn the watchdog's off switch on.** It stays on until step 6.

```bash
touch "$STATE/lead-watchdog.off"
```

**1. Start the new session, and probe it.** It starts as a temporary lane in the lead's own directory. Its one-line
brief asks for one written answer and then a wait:

```bash
bash scripts/lane-launch.sh lead-next --cwd "$LCWD" --model "${LEAD_MODEL:-claude-mythos-5-1}" \
  --brief "Lead rotation: you are about to become the lead. Write exactly $NONCE into $STATE/lead-rotation.ack, then wait for a message that starts with 'rotation: you are the lead'."
for i in $(seq 60); do [ "$(cat "$STATE/lead-rotation.ack" 2>/dev/null)" = "$NONCE" ] && break; sleep 5; done
cat "$STATE/lead-rotation.ack"; echo
NEW=$(bash scripts/lane-registry.sh get lead-next | sed -n 's/^sid=//p'); echo "new ${NEW:0:8}"
NEWPANE=$(tmux display -p -t lead-next:0.0 '#{pane_id}'); echo "new pane $NEWPANE"
```

Expected output:
- the first line is exactly `$NONCE`: the session read its brief and acted on it;
- `new` is followed by 8 hex characters that are not `${OLD:0:8}`: its SessionStart hook wrote its id into the lane
  registry;
- `new pane` is a `%N` pane id.

If any of these is missing after 5 minutes, roll back (below). Nothing about the lead has changed yet.

**2. Write the handoff, and stop the old lead's watches.** `$HANDOFF` holds what the next session must know and
cannot read anywhere else:
- the open work and who holds it;
- the gates in flight;
- the asks waiting on a person, and the promises with their times;
- the old session id (`$OLD`), so the old transcript can still be searched;
- **the mailbox line to read from**: `wc -l < "$MBOX"`, taken now. The new lead reads every line after it.
  plan-chat needs no line: `plan-chat inbox` lists every message with no reply.

Then stop the old lead's two watch-once loops (`scripts/watch-once.sh <mode>`, both modes). End each background job
by its own pid, never by a pattern. From here until step 5, the lead's mail goes on landing in `$MBOX`, and plan-chat
messages wait in the plan's database. A line that reaches this old session live before step 4 is left for the new
lead, which reads it from the mailbox line.

**3. Rewrite the lead record and read it back.** From step 2 on, the old session does nothing but these steps: it
sends no stamp and starts no work. Run the record's own writer with the new id. Its stdin is the
SessionStart payload's shape. It runs from this pane, which is still the lead's pane, and from the lead's directory:

```bash
(cd "$LCWD" && printf '{"session_id":"%s"}' "$NEW" | bash "$OLDPWD/scripts/lead-session-write.sh")
lead_record_read "$STATE/lead.session" && echo "record ${LR_SID:0:8} at $LR_PANE"
bash scripts/lead-transcript-size-check.sh
```

Expected output:
- `record <the new 8> at <the lead pane>`;
- the check reads the NEW, small transcript: `CHECK lead-transcript-size ok · lead transcript 0 MB (session <the new
  8>), warn over 300 MB, fail over 500 MB · …`.

From this instant the lead-stamp key is the new session's.

**4. Swap the panes, and hand over.** The new session moves into the lead's pane, and the old one into `lead-next:0.0`:

```bash
tmux swap-pane -d -s lead-next:0.0 -t "$LPANE"
[ "$(tmux display -p -t "$LPANE" '#{pane_id}')" = "$NEWPANE" ] && echo "lead pane holds the new session"
agent-mail send "$AGENT_MAIL_FROM" "rotation: you are the lead. Read $HANDOFF, then run steps 5 and 6 of docs/LEAD-ROTATION.md and write $NONCE into $STATE/lead-rotation.done"
```

Expected: `lead pane holds the new session`. The message is the first piece of lead mail to reach the new session
through the pane binding, so it doubles as the proof that mail moved. If the new session has not acted on it within
2 minutes, type the same line into the lead's pane.

**The new lead runs steps 5 and 6, as its first acts as the lead:**

**5. Start the watches, and read what came in during the overlap.** Start `scripts/watch-once.sh` in both modes as
background jobs. Read the mailbox from the line the handoff names (`tail -n +<line + 1> <mailbox>`), and read
`plan-chat inbox`. Answer anything waiting.

**6. Turn the watchdog's off switch off, and probe it.**

```bash
STATE="${LEAD_WATCHDOG_STATE:-$HOME/.local/state/dreamteam}"
rm -f -- "$STATE/lead-watchdog.off"
[ ! -e "$STATE/lead-watchdog.off" ] && echo "switch gone"
systemctl --user is-active dreamteam-lead-watchdog.timer
systemctl --user start dreamteam-lead-watchdog.service; cat ~/.local/state/checks/lead-liveness.line
printf '%s\n' "${NONCE_FROM_THE_MESSAGE:?}" > "$STATE/lead-rotation.done"
```

Expected output:
- `switch gone`;
- `active`;
- a `CHECK lead-liveness ok · …` line, not `warn · watchdog off`. The tick ran now, so the record, the pane and the
  live session agree, and reconcile changed nothing.

The record still names the new id, so `bash scripts/lead-transcript-size-check.sh` still reads the small file.

**7. The old session retires itself.** It now sits in `lead-next:0.0`. It waits for the done file, checks the
watchdog itself, and only then ends:

```bash
for i in $(seq 60); do [ "$(cat "$STATE/lead-rotation.done" 2>/dev/null)" = "$NONCE" ] && break; sleep 5; done
[ ! -e "$STATE/lead-watchdog.off" ] && grep -q '^CHECK lead-liveness ok ' ~/.local/state/checks/lead-liveness.line && echo "watchdog on"
rm -f "$STATE/lead-rotation.ack" "$STATE/lead-rotation.done"
bash scripts/lane-registry.sh forget lead-next
tmux kill-session -t lead-next
```

- `watchdog on` must print. If it does not, the old session removes the switch itself (step 6's `rm`) and checks
  again before it ends. A rotation never ends with the switch on.
- The lane record is forgotten before the session goes, so a boot relaunch never brings `lead-next` back.
- `kill-session` ends the tmux session that now holds the OLD pane, and the old session with it. That is its last
  command.

## After: the probe that the rotation held

The new lead runs this once after step 7:

```bash
STATE="${LEAD_WATCHDOG_STATE:-$HOME/.local/state/dreamteam}"
. scripts/lib/lead-record.sh && lead_record_read "$STATE/lead.session" && echo "record ${LR_SID:0:8} at $LR_PANE"
[ ! -e "$STATE/lead-watchdog.off" ] && echo "switch gone"
cat ~/.local/state/checks/lead-liveness.line
bash scripts/lead-transcript-size-check.sh
tmux has-session -t lead-next 2>/dev/null; echo "lead-next rc $?"
```

Expected output:
- `record <the new 8> at <the lead pane>`;
- `switch gone`;
- `CHECK lead-liveness ok · …`;
- `CHECK lead-transcript-size ok · lead transcript <a few> MB (session <the new 8>) …`;
- `lead-next rc 1`.

## Rolling back

- **Before step 3** (the probe failed, or anything else): `tmux kill-session -t lead-next`, then
  `bash scripts/lane-registry.sh forget lead-next`, then
  `rm -f "$STATE/lead-watchdog.off" "$STATE/lead-rotation.ack"`. Restart your watches. The record was never changed.
- **After step 3, before step 4**: run step 3's writer again with `$OLD` instead of `$NEW` and read it back. Then do
  the above.
- **After step 4**: swap back (`tmux swap-pane -d -s lead-next:0.0 -t "$LPANE"`), write `$OLD` back with step 3's
  writer, then do the above. The old transcript is untouched throughout.

## What this procedure does not have yet

These go in the PR body; nothing here builds them. The steps above work around each one.

- **No verb records a replacement lead id.** Step 3 feeds a hand-made SessionStart payload to the hook's writer.
- **No launch of a FRESH lead.** `lane-launch.sh` refuses the lead's name, and `lead-launch.sh` only resumes. So the
  new lead starts as the lane `lead-next`, and until its next relaunch by the watchdog:
  - it runs in that lane's scope, not the lead's named scope with its OOM preference;
  - its outgoing mail carries the lane's name (`AGENT_MAIL_FROM` from `lib/lane-launch-lib.sh`), not the lead's.
  - Lane tooling that acts on lane scopes by name could act on it.
- **A fresh session's id is not on its command line.** So the launcher's host-wide search for a running lead cannot
  see the new session until it is relaunched once.
- **The raven bridge's registration of a session's class** (`raven session register --hook`) happens on the new
  session's next prompt or Bash call. Until then, live delivery may fall back to a wake. The mailbox still holds
  every line.
- **In-process teammates of the old lead end with it.** Nothing hands them to the new session.
