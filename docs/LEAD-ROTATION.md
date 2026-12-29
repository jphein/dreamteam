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

Once the switch is off again, the new lead sits in the lead's pane. It was started by `lead-launch.sh --fresh`, so its id
is on its command line, but its scope is `lead-next-<8 hex>.scope`, not `lead-<lead session>.scope`. Here is what each
part of a tick does with that:

- **Reconcile** looks only at the lead's pane (`$DREAMTEAM_LEAD_PANE`, default `<lead session>:0.0`). It counts the
  pane's own process as the nearest level.
  - It reads that Claude's sessions file (`~/.claude/sessions/<pid>.json`, through `lib/session_meta.py`), which
    names the NEW id. The record names the NEW id too, so nothing is rewritten.
  - In one line: reconcile takes the id from Claude's own sessions file (matched by pid and procStart), never from
    the command line (`scripts/lead-watchdog.sh`, `reconcile` and `live_lead`).
  - The old session, by then in `lead-next`, is never looked at.
- **Liveness, step 1**, is "the lead's pane has a running child" (`pgrep -P` of the pane's pid).
  - Step 3 starts the launcher as the pane's own process, and the launcher replaces itself with claude. So the pane's
    process is the new lead itself, and step 1 sees the lead only while that claude has a child process (MCP servers, a
    tool's shell).
  - On 2026-12-19, 22 of 22 pane-level claude processes on the fleet host had one. That is not guaranteed.
  - On a tick where it has none, step 1 misses. The gate then finds the id on the new lead's command line, so nothing
    is respawned or typed, but the line reads `warn`, not `ok`.
  - **This procedure requires the watchdog-liveness fix (its own PR, merged before this one).** That fix counts a
    Claude that IS the pane's process as alive, in step 1 and in the gate. See "Before you start".
- **The next relaunch** (the lead is gone from its pane) goes through `lead-launch.sh`: it resumes the recorded id, by
  then the new one, in `lead-<lead session>.scope`. If something the old lead started still holds that scope, the watchdog
  moves it out first (`scripts/lib/lead-scope.sh`).

## What the old session's end can stop (read from the code)

Step 9 ends the old session with `rotation_retire`, which kills the judged pane of `lead-next` by its `%N`, and
refuses when `lead-next` holds any other live pane. That signals the processes of that pane only, and after the swap
it is the old session's pane. Nothing that can run then stops a unit the new
lead lives in:

- **The old session's SessionEnd hook** (`scripts/cleanup-marker.sh`) stops two scopes at most: this project's
  `dreamteam-<project>.scope` and the legacy `dreamteam-agents.scope`, each only when no `claude/versions` process is
  inside.
  - Both leads run in the same directory, so they share that project scope's NAME. But neither lead is ever placed in
    it: `scripts/scope-attach.sh` attaches only teammate processes (`--agent-id` on the command line).
  - The hook also removes the dreamteam `active` marker and files a "clean shutdown" card. Both are telemetry, not a
    stop.
- **`lane-registry.sh forget`** removes the record file and its settings sidecar, nothing else.
- **`scripts/lane-slice.sh`** moves processes and never stops a scope ("nothing here stops a scope"). Its `name` verb
  moves only processes in tmux's own `tmux-spawn-*.scope`, and leaves a session holding a `lead-*.scope` alone.
- **`scripts/scope-leak-sweep.sh`** stops only a `dreamteam-*.scope` whose one process is `sleep infinity`, and only
  with `--stop`.
- **The old lead's own `lead-<session>.scope`** was created by `lead-launch.sh`, which execs the old Claude in it. It
  holds that Claude and its descendants; it ends when they do.
  - The new lead is in a scope of its own, made by the same launcher: `lead-next-<the first 8 characters of the
    nonce>.scope`. The nonce makes the name new at every rotation, so a lead that was itself rotated in can rotate again.
  - Measured 2026-12-19: the lead's Claude was in `app.slice/lead-<session>.scope`. Every pane-level lane Claude was
    in a `tmux-spawn-*`, `lane-*` or `dreamteam-<project>` scope.

Step 9's guard prints both units and refuses the kill when the new lead shares the old one's unit, or sits in anything
but a `lead-next-*` scope. The trace above says that cannot happen; the guard is there in case it does.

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

## Before you start

- **Never run this live until the watchdog-liveness fix is deployed on the lead's host and its probe has been
  read.** The fix is its own PR, merged before this one: the watchdog counts a Claude that IS the lead pane's own
  process as alive. Without it, the watchdog can kill the new lead (see "What the watchdog does around a rotation").
- **Pick a quiet point:** no gate of yours running, no merge in progress, nothing a person is waiting on in the
  next minutes.
- **In-process teammates of the old session end with it.** Every one of them has committed its work and reported,
  or the handoff lists it with its state, for the new lead to re-spawn or re-brief. Lanes in their own tmux sessions
  are not touched.
- **Note the check's line:** `bash scripts/lead-transcript-size-check.sh`.

## The procedure

The OLD lead runs steps 1 to 8 in its own session, in the dreamteam checkout.

**Panes and positions.** The lead record's `pane=` is a POSITION (`session:window.pane`), and so is `$LPANE`. `tmux
swap-pane` moves a pane id (`%N`) together with its process: after step 7 the lead's position holds the new session,
and each session keeps the `%N` it had.

**Helpers.** `pane_claude`, `pane_sid`, `unit_of`, `rotation_back` and `rotation_retire` are in
`scripts/lib/rotation.sh`. Each block below that calls one sources it, so it works for either session, in any shell.

Set these once:

```bash
. scripts/lib/rotation.sh
STATE="${LEAD_WATCHDOG_STATE:-$HOME/.local/state/dreamteam}"
. scripts/lib/lead-record.sh && lead_record_read "$STATE/lead.session" && OLD=$LR_SID LCWD=$LR_CWD LPANE=$LR_PANE
echo "old ${OLD:0:8} in $LCWD at $LPANE"
NONCE=$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')
HANDOFF="$LCWD/scratch/lead/HANDOFF-rotation-$(date +%Y%m%d-%H%M).md"
MBOX="$HOME/.local/state/agent-mail/${AGENT_MAIL_FROM:?the lead names its mailbox}.md"
```

**1. Write the handoff.** Fill in every field above except the mailbox line.

**2. Turn the watchdog's off switch on.** It stays on until step 9.

```bash
touch "$STATE/lead-watchdog.off"
```

**3. Start the new session beside this one**, in the tmux session `lead-next` and the lead's directory:

```bash
. scripts/lib/rotation.sh
rotation_lead_start "$STATE" "$LCWD" "$NONCE" "$HANDOFF"
```

It runs `scripts/lead-launch.sh --fresh`, the one way a lead is started, so the model, the scope's OOM preference and the
mail name are the lead's. It is not a lane: `scripts/lane-launch.sh` starts lanes only, and every lane runs on Opus.
- `--fresh` refuses while the recorded lead is alive, and here the old lead is. So the launcher gets a small state
  directory of its own, `$STATE/lead-next`, whose record names an id nobody has. The real record is not touched.
- `--fresh` tells the new session to read `scratch/lead/HANDOFF.md` first. A note is put at the top of that file: you are
  not the lead yet, write the nonce into `$STATE/lead-rotation.ack`, then wait. The rest of the file stays as it is, and
  step 9 and the rollback take the note out again.

Expected: `lead-next started: <8 hex characters>`. On `REFUSED` or `did not start`, roll back (below).

**4. Probe it: it answers, and its pane runs the id it was started with.**

```bash
. scripts/lib/rotation.sh
for i in $(seq 60); do [ "$(cat "$STATE/lead-rotation.ack" 2>/dev/null)" = "$NONCE" ] && break; sleep 5; done
cat "$STATE/lead-rotation.ack"; echo
NEW=$(rotation_lead_id); echo "new ${NEW:0:8}"
[ -n "$NEW" ] && SEEN=$(pane_sid lead-next:0.0) && [ "$SEEN" = "$NEW" ] && echo "lead-next runs the new id"
NEWPANE=$(tmux display -p -t lead-next:0.0 '#{pane_id}'); echo "new pane $NEWPANE"
```

Expected output:
- The first line is exactly `$NONCE`: the session read the note and acted on it.
- `new` is followed by 8 hex characters that are not `${OLD:0:8}`: the id on its command line.
- `lead-next runs the new id`: Claude's own sessions file names the same id.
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
. scripts/lib/rotation.sh
tmux swap-pane -d -s lead-next:0.0 -t "$LPANE"
[ "$(tmux display -p -t "$LPANE" '#{pane_id}')" = "$NEWPANE" ] && echo "lead pane is the new pane"
[ "$(pane_sid "$LPANE")" = "$NEW" ] && echo "lead pane runs the new id"
[ "$(pane_sid lead-next:0.0)" = "$OLD" ] && echo "lead-next runs the old id"
```

Expected: all three lines. If any is missing, roll back (below). Do not swap by hand: the rollback does the one reversal.

**8. Hand over.** This is the old session's last act. Afterwards it only waits, and the new lead retires it:

```bash
agent-mail send "$AGENT_MAIL_FROM" "rotation: you are the lead. Read $HANDOFF, then run steps 9 and 10 of docs/LEAD-ROTATION.md. The old session is in lead-next:0.0; the nonce is $NONCE."
```

This is the first lead mail to reach the new session through the pane binding, so it also proves that mail moved.
If the new session has not acted on it within 2 minutes, type the same line into the lead's pane.

**The NEW lead runs steps 9 and 10, as its first acts as the lead:**

**9. Retire the old session, then turn the watchdog back on.** The kill comes AFTER the swap, never before it: run
before the swap, `lead-next` would still hold the NEW session. The guard refuses the kill unless BOTH hold:
- `lead-next` does not hold this id, and the lead's pane does;
- this session's process lives in a unit that the old session's end cannot stop. The probe prints both units, and
  refuses when the new lead shares the old one's unit, or sits in anything but a `lead-next-*` scope (see "What the
  old session's end can stop").

```bash
STATE="${LEAD_WATCHDOG_STATE:-$HOME/.local/state/dreamteam}"
. scripts/lib/lead-record.sh && lead_record_read "$STATE/lead.session" && NEW=$LR_SID LPANE=$LR_PANE
. scripts/lib/rotation.sh
read -r NPID NSID < <(pane_claude "$LPANE"); read -r OPID OSID < <(pane_claude lead-next:0.0)
NUNIT=$(unit_of "$NPID"); OUNIT=$(unit_of "$OPID")
echo "new ${NSID:0:8} pid $NPID in $NUNIT"; echo "old ${OSID:0:8} pid $OPID in $OUNIT"; cat "/proc/$NPID/cgroup"
ok=1
[ "$NSID" = "$NEW" ] && [ -n "$OSID" ] && [ "$OSID" != "$NEW" ] || { ok=0; echo "REFUSED: lead-next holds the new id, or the lead's pane does not: swap first"; }
own=0; case "$NUNIT" in "$OUNIT") ;; lead-next-*.scope) own=1 ;; esac
[ "$own" = 1 ] || { ok=0; echo "REFUSED: the new lead is in '$NUNIT', the old one in '$OUNIT': the old session's end could stop it"; }
if [ "$ok" = 1 ] && rotation_retire lead-next "$OSID"; then
  echo "old session retired"
  kill -0 "$NPID" && [ "$(unit_of "$NPID")" = "$NUNIT" ] && echo "new lead still running in $NUNIT"
  rotation_lead_clean "$STATE" "$LR_CWD" && echo "note and temporary state gone"
  rm -f -- "$STATE/lead-watchdog.off"
  [ ! -e "$STATE/lead-watchdog.off" ] && echo "switch gone"
  systemctl --user is-active dreamteam-lead-watchdog.timer
  systemctl --user start dreamteam-lead-watchdog.service; cat ~/.local/state/checks/lead-liveness.line
  lead_record_read "$STATE/lead.session" && echo "record still ${LR_SID:0:8}"
fi
```

If either REFUSED line prints, stop: the switch stays on. Roll back (below). If `rotation_retire` refuses or says
`incomplete retirement`, the switch stays on too: see "A retirement that is refused or incomplete".

Expected output:
- the two unit lines and the new lead's cgroup. Expected: `lead-next-<8 hex>.scope` for the new lead, and
  `lead-<session>.scope` for the old one (or an older `lead-next-….scope`, when it was rotated in itself);
- `old session retired`;
- `new lead still running in <its unit>`;
- `note and temporary state gone`;
- `switch gone`;
- `active`;
- a `CHECK lead-liveness ok · pane <the lead pane> has a running child …` line, not `warn · watchdog off`;
- `record still <the new 8>`: the tick just run reconciled nothing away.

If the switch cannot be removed, or the line is not `ok`, the rotation has failed: fix it now, before anything else.

**10. Start the watches, read what came in, and pick the team back up.**
1. Start `scripts/watch-once.sh` in both modes as background jobs.
2. Read the lead's mailbox from the handoff's `mailbox line` (`tail -n +<line + 1>
   ~/.local/state/agent-mail/<lead>.md`), and answer what is waiting.
3. Run `plan-chat inbox` and answer what is waiting.
4. Re-spawn or re-brief each in-process teammate the handoff lists as not done.
5. Run the check once: `bash scripts/lead-transcript-size-check.sh` reads `ok` with the new id and a few MB.

## Rolling back

One rollback, for a failure at any step up to step 9. The OLD lead runs it, with `LPANE`, `LCWD`, `OLD` and `NEW`
still set from the steps above (`NEW` may be empty when the new session never started). The record is rewritten
with step 6's writer, run for the lead's pane, whether or not step 6 ran:

```bash
. scripts/lib/rotation.sh
. scripts/lib/lead-record.sh
STATE="${LEAD_WATCHDOG_STATE:-$HOME/.local/state/dreamteam}"
if rotation_back "$LPANE" lead-next:0.0 "$OLD" "$NEW"; then
  LP=$(tmux display -p -t "$LPANE" '#{pane_id}')
  (cd "$LCWD" && printf '{"session_id":"%s"}' "$OLD" | TMUX_PANE=$LP bash "$OLDPWD/scripts/lead-session-write.sh")
  if lead_record_read "$STATE/lead.session" && [ "$LR_SID" = "$OLD" ]; then
    echo "record ${OLD:0:8}"
    rotation_retire lead-next "$NEW" && {
      rotation_lead_clean "$STATE" "$LCWD"
      rm -f -- "$STATE/lead-watchdog.off"; }
  fi
else echo "REFUSED: nothing retired; the watchdog's off switch stays on"; fi
```

`rotation_back` swaps at most once (not at all when step 7 never ran) and reads both panes back before anything is
retired. Expected: its line naming the old session, then `record <the old 8>`. Then restart the old lead's watches if
step 5 stopped them. The old transcript is untouched throughout. On `REFUSED`, leave both sessions running, keep the
switch on and file it. A temporary pane that "could not be judged" holds a live process with no readable session:
look at it (`tmux capture-pane -p -t lead-next:0.0`) before anyone ends it.

**A retirement that is refused or incomplete.** `rotation_retire` refuses when `lead-next` holds another live pane or
a judged pane changed, and says `incomplete retirement` when the session still has panes afterwards. Either way nothing
is reported retired, `$STATE/lead-next` and the note are kept and the watchdog's off switch stays on. Look at every pane
(`tmux list-panes -s -t =lead-next`), end them by hand once seen, then `rotation_lead_clean "$STATE" "$LCWD"` and
`rm -f -- "$STATE/lead-watchdog.off"`. A process replaced inside a pane,
with no respawn, between its last check and the kill (typically milliseconds, potentially longer under contention) is
not caught. A respawn, or a window another session links in, is refused by tmux itself in the kill.

## What this procedure does not have yet

These go in the PR body. Nothing here builds them.

- **Precondition, built in its own PR:** the watchdog-liveness fix. Without it the watchdog's liveness test (step 1,
  `pane_child`) needs a child of the pane's process. The new lead IS the pane's process, so a tick where it has no
  child would read `warn` (see "What the watchdog does around a rotation").
- **cleanup-marker's "empty" test is `pgrep -f 'claude/versions'`.** A Claude started through a wrapper path has no
  such string on its command line. The lead's own process does not (it runs as `…/bin/claude --resume …`). So a
  project scope that held only such Claudes would be judged empty at another session's end. Neither lead is ever in
  that scope (only `--agent-id` teammates are attached to it); the new lead's tmux teammates would be. This is
  pre-existing for every session end in a project, not something the rotation adds.
- **No verb records a replacement lead id.** Step 6 feeds a hand-made SessionStart payload to the hook's writer.
- **No launch of a second lead beside a live one.** `lead-launch.sh --fresh` starts a new lead only when the recorded one
  is gone. Step 3 gets past that with a state directory of its own, not with an option of the launcher. Until its first
  relaunch the new lead's scope is `lead-next-<8 hex>.scope`: the same OOM preference, another name.
- **Between steps 3 and 6 both sessions can send mail as the lead.** Only the note keeps the new one quiet.
- **raven learns the new session's class late.** The bridge records a session's class (`raven session register
  --hook`) on that session's next prompt or Bash call; until then, live delivery may fall back to a wake. The
  mailbox still holds every line.
- **In-process teammates of the old lead end with it.** The handoff lists them, and the new lead re-spawns or
  re-briefs them by hand.
