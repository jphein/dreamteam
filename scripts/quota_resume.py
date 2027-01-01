#!/usr/bin/env python3
"""Auto-resume Claude panes stalled on teamclaude's "all N accounts are at their quota" error (JP 2026-09-29).

A systemd user timer runs this every 2 min. For each tmux pane running claude:
- the latest output block (the last "●" line before the input box) is the API Error,
- no spinner / "esc to interrupt" line follows it (the agent is not working),
- the reset time has passed (first sighting + "resets in Ns" + 30 s), and
- the ❯ input box holds no TYPED text (Claude Code's dim ghost-text suggestions don't count),
then type "continue (jp-ab auto-resume after quota reset)" and press Enter, at most once per error sighting.
Everything is logged to quota_resume.log. It never touches a pane that has typed input or a dialog open.

2026-10-05 (jp-main) — three misses measured on familiar, all fixed here:
- ghost-text in the ❯ box (rendered dim, SGR 2) was read as typed input → the pane was skipped;
- stale "│" split-border residue counted as non-blank lines, pushing a wrapped error out of the 6-line window;
- any pane that merely QUOTED the error text (a reviewer, a dry-run command) matched → anchored on the "●" bullet.
Options: --dry-run (print decisions, type nothing); --fixture FILE... (treat saved `capture-pane -e -p` files as panes).

2026-11-21 (Sen, row 55bd0a23): after the 10:10 wall this resumed familiar's panes, and five lanes on serialhub
sat on the same notice for 3.5 h. Two reasons, both fixed by running THIS script on each lane host (the unit files
are in systemd/; the proxy's quota endpoint is local on every host that runs lanes):
- no timer ran on serialhub, so nothing looked at its panes;
- the script wrote no line anywhere, so a walled fleet was visible only to whoever opened a pane.
It now ends every run with one CHECK line (docs/CHECKS.md), named for the host, that NAMES the walled panes by
tmux session and says why each one was not resumed (waiting for the reset, typed text in its box, a dialog, no
seat can serve):
    CHECK quota-resume[-<host>] ok   · 9 panes read, 0 walled · every 2 min, owner Sen
    CHECK quota-resume[-<host>] warn · 9 panes read, 3 walled: luna-map (resumed), morpheus-roam (typed text in its box), nebula (waits 412 s for the reset) · every 2 min, owner Sen
    CHECK quota-resume[-<host>] fail · tmux cannot be read (<reason>) · every 2 min, owner Sen
THE FAILOVER TURN (rows daf22d99, 55bd0a23; measured 2026-11-23 from the lanes' transcripts). When no seat can
serve, the proxy answers a turn itself with a small local model and marks it:
    ● ⚠ FAILOVER: local qwen36-coder served this turn; no tools ran; treat as unavailable
That turn does nothing and ENDS, so the lane sits at its prompt with no error on screen. 19 such turns in six
days on serialhub, and each "pane hung" or "context emptied by a restart" report matches one to the minute
(Fri 14:40 and Sat 19:14/19:17 this lane, Sat 19:11 raven, four lanes Thu 02:04-02:06). No process had been
restarted. A pane whose LATEST output block starts with that mark is therefore treated like a walled one: after
120 s (exactly: the 30 s of grace belongs to a quota notice's own reset time), with nothing typed in its box
and a seat serving again, it is told to continue, at most 3 times an hour per pane (a proxy that keeps failing
over is not fed forever). The line names it "(failover turn …)".

BEFORE ANY KEY (xreview #283 r1): the seat check comes first, so with no seat the pane is not touched at all;
then the pane is captured AGAIN and must still show the same stall, an empty box, no dialog and no work (the first
capture is as old as the walk over every other pane); then Ctrl-U, the text and Enter are sent one by one and each
result is checked. A refused key stops the sequence and is reported in the line; it is never recorded as a resume.
The line names EVERY walled pane. With no tmux server it is ok (a host without lanes) unless claude processes of
this user run here: then it warns that the timer is looking at the wrong user or socket.

ROUND 2 of that review (7125633596):
- WORKING IS LOOKED FOR OVER THE WHOLE CAPTURE, AND ONLY THE FOOTER CAN UNWALL A PANE (ruling after round 3). A
  marker BELOW the input box, where Claude Code draws its footer ("esc to interrupt", the spinner's line), means
  the agent works: the pane is not walled. A marker anywhere ABOVE the box is transcript body: a quoted
  "esc to interrupt" in an answer reads exactly like a real one, so it never unwalls a pane. Such a pane stays
  walled and NAMED, "(a working marker is on screen above the input box: not typed into)", and gets no key.
- A TURN'S IDENTITY IS NOT ITS TEXT, AND NOT WHAT THE SCREEN SHOWS (ruling after round 3). The key is the pane,
  the stall block, and a DURABLE element read from the session's own transcript: the id of its last assistant
  record at the time of the sighting. Every turn the model (or the proxy's failover model) answers appends one
  such record with a new id, so a second failover turn with the very same answer is another turn whatever is or
  is not still on the screen (the earlier design hashed the visible lines around the stall, and a short pane that
  had scrolled our stamped message away read as the same turn for ever). The transcript is found from the pane:
  its shell's descendant named claude, that process's working directory and its `--resume`/`--session-id`
  argument → ~/.claude/projects/<directory, non-alphanumerics as dashes>/<session id>.jsonl.
  WHEN NO TRANSCRIPT CAN BE READ (a session started without an id on its command line, an unreadable file), the
  script says so in the line and falls back to time: a failover turn OR A WALL (W7 fix 2, 2026-12-18: a wall naming
  no reset prints the same words every time, so its key never changed and it was held until a person typed) it resumed
  that is still stalled, not working, after another full wait counts as a new turn, under the same hourly allowance. It never holds a pane
  for ever on what a screen shows. The typed message still carries the time, for a person reading the pane.
- THE TMUX SOCKET IS EXPLICIT. Every tmux call is `tmux -S <socket>`: $QUOTA_RESUME_TMUX_SOCKET, else the default
  socket of this user (/tmp/tmux-<uid>/default). Nothing is left to what the calling environment happens to hold
  (TMUX, TMUX_TMPDIR): a user service and a login shell then reach the same server or the run says which socket
  had none. `quota-resume-ctl.sh install` finds the lanes' socket, writes it into a drop-in when it is not the
  default, and refuses to enable the timer unless a process started BY THE USER MANAGER lists the same panes.
  One timer watches one socket; lanes on a second server need a second instance.

2026-12-05 (Sen, Flow row efbe60b2; TOOLING-FRICTION 12-04 13:1x, "friction row 11"): THE PER-SEAT WALL. Three
times that day a serialhub lane sat on Claude Code's own notice while the proxy read live_seats ≥ 1: the pool was
not walled, one seat was, and the typed line bounced back into the box (nebula-management 11:1x and 11:51,
morpheus-raven 11:1x; plan-62's retry moved seats on its own). That notice is not the proxy's ● block this script
knew: it is the FOOTER line below the input box, "⚠ Usage limit reached · limit resets 1pm · clau.de/wrap-up", and
the bounced message sits in the box rendered faint (pane_plain --state: ghost). Since the seat is not the pool there
is nothing to wait for when another seat serves: such a pane gets Enter on that line AT ONCE (an empty box gets
"continue", 2 s, Enter), is read back after 5 s (resumed when the notice is gone, the box changed or the agent
works; else "bounced", named), at most once per 10 min per pane, never while a working marker shows, and never
when the words stand above the box (a quote). The box is read through scripts/lib/pane_plain.py, the one reader.
The fixture in tests/ is the real capture of that pane. The line is the same CHECK, quota-resume-<host>; the lead's
sweep reads familiar's and serialhub's (docs/CHECKS.md). Round 1 of PR 349: a pane walled MID-TURN carries a second
footer line, "Continuing automatically at <time> · Esc to cancel" (Claude Code's own resume; money's and plan-62's
panes on familiar that day), and is never typed into: the line says "Claude Code resumes it at <time>". On the
empty-box path the pane is captured again between the text and Enter and must hold exactly our text under the same
notice; else the text is left and no Enter is sent. The seat question is proxy_serves(): seats_serving(q) > 0 from
/teamclaude/quota, the proxy's own live_seats (the instrument CLAUDE.md names), and an answer that cannot be read
(the endpoint down, a timeout, not JSON) holds too, but reads "TeamClaude not answering (<ExceptionType>): a connection
fault, not a usage limit", never "no seat can serve", which the CHECK line and the lead read as a usage wall
(2026-12-12, Sen 2026-12-11 20:05; mirrors plan 030f094, FRICTION 267); an answer that is read but whose shape
this script does not know reads "TeamClaude quota answer not understood (<field>): not a usage limit" (Sen 08:29);
no key either way. A limit, by design: the state file is this user's own; a planted timestamp or a reused
pane id costs at most one 10-min debounce.

2026-12-10 (Flow row 5392d858): THE HOLD IS PER MODEL. teamclaude PR 130 gives /teamclaude/quota a live_by_model map,
one entry per model family (opus, haiku, sonnet, fable, mythos: {model, live_seats, next_reset, barred}). The default
live_seats is the verdict for the default model only, so a haiku lane whose haiku was barred on every seat was told to
continue into the wall, and an opus wall held a lane running sonnet. The seat question now names the pane: its model is
the model of the last assistant record in its transcript that is a claude- id (a failover turn records the local model,
Claude Code's own error records "<synthetic>", a record marked isSidechain is a subagent's), else claude's --model
argument (no session id on the command line); a fixture's is '<fixture>.model'. With a family the map carries, its
live_seats decides and a hold reads "no seat for haiku until <reset>" (this host's local time, a weekday when it is not
today; "no reset known" when the proxy names none or one that cannot be read). An entry whose count cannot be read is
doubt: held, "its count cannot be read". A model not known, a family the map does not carry, or no map at all (an older
proxy): the default live_seats, as before, and the hold reads "no seat can serve". A default live_seats that is there but
cannot be read is doubt too (0); the per-seat walk is only for a proxy that sends no live_seats at all. The family is
read from the transcript's last 4 MB: a lane whose last claude- record lies further back falls back to --model, then to
the default count (bounded: a hold is asked again every run, never kept).

2026-12-18 (Flow row 7c51a434; realmwatch W7 "seat walls", 2026-12-02): A SEAT SERVING ENDS A WALL'S HOLD. The proxy's ●
wall held a pane until its named reset (at most LONG_WAIT_CAP) even while live_seats said a seat serves: four or five
lanes sat 16-34 min past a reopened pool, and a pane re-walled after its resume restarted the whole hold. Now a wall
pane is asked about every run while it is held: when proxy_serves(pane) has said yes on two runs EARLY_SERVING (120 s)
apart, with no "no" between them (state: serving_since), the hold ends and the line reads "(resumed: a seat serves
before the notice's reset)". Wall resumes now share the failover turns' hourly allowance, ONE list per pane
(_resume:<pane key>, RESUMES_PER_HOUR = 3): a proxy that says "serving" but refuses this lane gets at most three
continues an hour, never the 146 of 11-21.

W7 xreview r1 (2026-12-19): every resume path is charged to and checked against that ONE allowance, the per-seat wall
included (#1). A serving_since counts only when this script's PREVIOUS run wrote it (serving_run = that run's id,
the state's "_run"; #2), and a "no" from the seat check right before the key clears it too (#3). The box's border
characters are stripped only BEFORE the prompt glyph, and a frame's closer only when the line opened with one: `❯ |`
is typed text (#4). The pane's state is keyed by its tmux server and incarnation, pane_key() = socket | pane id |
pid of the pane's shell: another server's (or a restarted server's) pane of the same id starts with no history, and
a pane-id-only list from before (_failover:<pane>, _resume:<pane>) is no longer read: after the upgrade a pane may
get up to RESUMES_PER_HOUR more resumes in that first hour (#5).

W7 fix 3 (2026-12-18): THE BOX IS READ BY PANE_PLAIN'S RULE. The old typed_text read an SGR's parameters as a set, so
tmux's "reset, then faint" (ESC[0;2m, what grid.c emits when an attribute is removed) cleared faint again and the
rest of a suggestion read as TYPED: the pane was skipped as "typed text in its box" for as long as it showed. The box
line is now split by pane_plain.split_line (parameters in order, colon groups and extended colours as operands) and
found by pane_plain.is_prompt (a `│ ❯` box behind a split border is a box). Real typed text still blocks. The faint
text the resume's Ctrl-U may clear is logged with its first 40 characters ("cleared dim box text <pane>: '…'"): a
queued line rendered faint (raven's /compact, 12-02) is never wiped silently.

2026-12-18 (Sen 19:5x; TOOLING-FRICTION 2026-12-18 19:14): A FAINT BOX IS A PLACEHOLDER. morpheus-raven stopped on
the per-seat notice at 19:12:29 with live_seats 6; at 19:13:31 this script pressed Enter on the faint line in its box
and read back "bounced": the faint text was Claude Code's predicted next prompt, and Enter on a placeholder sends
nothing (no message reached the lane's transcript). The pane was then held for the retry interval until the lead typed
by hand. Faint text in a walled composer is a placeholder (the 12-04 row's "Resend your message to try again" is one
too), so such a box gets the empty box's path: "continue", the gap, Enter. The retry is once per 30 min per pane (it
was 10). With no seat, nothing is typed, as before. And a TYPED box gets no key at all (Sen 20:1x on #514: a tool that
types into agents' panes never answers a prompt for them): typed text is a draft, or the ❯ cursor line of a menu the
dialog words do not name, and Enter would choose for the agent. Before this the seat path pressed Enter on it, the
one path that broke this file's first promise. So the seat path types only into an empty or faint box, inside a frame,
with no dialog, queue or working marker, checked again before the text and again before Enter. 2026-12-19 (#514 round
1, gpt-6.1-sol; Sen 00:0x): faint is not proof of a placeholder (a menu whose options render faint reads ghost too), so
that box must also be POSITIVELY the composer: the frame's two rules enclose exactly one line, the ❯ line, and it is
not shaped like a menu option (not_a_composer), on every one of those captures. The window from the last capture to
its key remains (tmux cannot check and type in one step): see the residual-window note in seat_wall.
2026-12-19 09:4x (Sen; #514 DO-NOT-MERGE in rounds 1 and 2, both on this path): the seat path was shipped off.
2026-12-26 01:4x (Sen; #514 Oracle r1, medium 1): off, a seat-walled lane never resumed, a regression on the path
main types into today, so THE SEAT PATH IS ON BY DEFAULT. Only QUOTA_RESUME_SEAT_TYPE exactly 0 turns it off (a seat
wall is then seen and named in the line and nothing is typed); the unit sets nothing. Flow row 74628087 is the row
for turning it off.
Scope of that claim (#514 round 3): it covers the seat path, seat_wall(), and no more. A pane that shows both the seat
footer and a pool-error or failover block is dispatched by the pool path (it needs kind is None) and keys as before; that is
inherited, not new. QUOTA_RESUME_QUOTA_URL also steers the pool path's routing read (proxy_serves), and the dry-run summary
line gained "typing=on|off": behaviour with the default URL is as on main, output is not byte-identical.

2026-12-21 (L712, #576, on main): the faint-box-types-continue part landed there first, from the same 12-18 pane; this
file keeps it, with the composer check and the typed-box refusal above on top.

2027-01-01 (Flow 3b0933ff): two lanes sat 5 min on a 429 wall (the "Request rejected (429)" block, matched by ERR) and
nothing on disk showed whether this script had seen it: a hold wrote only the CHECK line, replaced every run. A wall's
hold now writes ONE log line when it starts ("wall seen <pane>: <the error's words>; serves=…; holds Ns, resume at
HH:MM:SS"), nothing more while its key stands, and one "wall gone" line when it leaves the screen unresumed.

Seams: QUOTA_RESUME_STATE_DIR (state and log; default ${XDG_STATE_HOME:-~/.local/state}/dreamteam/quota-resume, out of
the synced tree), DREAMTEAM_CHECKS_DIR, DREAMTEAM_CHECK_HOST,
QUOTA_RESUME_TMUX_SOCKET, QUOTA_RESUME_QUOTA_URL (the proxy's quota endpoint; default http://127.0.0.1:3456/teamclaude/quota),
QUOTA_RESUME_KEY_GAP and QUOTA_RESUME_READBACK (seconds; tests only).
A fixture pane is never typed into: the run goes through every decision and logs what it would have typed.
"""
import hashlib, json, os, re, socket, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "lib"))
from pane_plain import process as pane_state   # the one reader of the input box (typed | queued | ghost | empty | none)
from pane_plain import split_line, is_prompt, BORDER as BOX_BORDER, PAD as BOX_PAD   # its line rule, used for the box too (W7 fix 3)
from pane_plain import box_index, split_line_plain, RULE as BOX_RULE   # the composer check (#514)
SPACE = " \t\u00a0"   # the box's padding that is never text: blanks and Claude Code's NBSP (BOX_PAD less the borders)

# a menu option's shape: an optional cursor, a number, then "." or ")" and a space ("1. Keep", "2) Drop", "❯ 3. Other")
MENU_OPTION = re.compile(r"^(?:❯\s*)?\d+[.)]\s")


def not_a_composer(raw):
    """'' when the pane's input box is POSITIVELY Claude Code's composer, else why not (dreamteam #514 round 1,
    gpt-6.1-sol; Sen 2026-12-19 00:0x). Faint rendering alone is not proof of a placeholder: a menu whose option text
    renders faint reads as ghost. So the frame's two rules must enclose exactly one line, the ❯ line, and that line's
    text (normal and faint) must not be shaped like a menu option."""
    raws = raw.split("\n")
    wholes = [split_line_plain(r) for r in raws]
    box = box_index(wholes, raws)          # raws too: a sent echo is never the box (dreamteam#502)
    if box is None:
        return "no input box on screen"
    if not (0 < box < len(wholes) - 1 and BOX_RULE.match(wholes[box - 1]) and BOX_RULE.match(wholes[box + 1])):
        return "its frame holds more than the input line (a menu?)"
    body = wholes[box].lstrip(BOX_PAD)
    body = body[1:] if body.startswith("❯") else body
    if MENU_OPTION.match(body.strip(BOX_PAD)):
        return "its line is shaped like a menu option"
    return ""
HOST = socket.gethostname()
# State and log live OUT of the synced tree (Flow 6b75702e, 2026-12-22): beside this script they were rewritten every
# 2 min in a Syncthing'd scripts/ dir, and every peer pulled each write. The old file beside the script is read once
# when the new one is missing, and removed after the first write here.
SDIR = os.environ.get("QUOTA_RESUME_STATE_DIR") or os.path.join(
    os.environ.get("XDG_STATE_HOME") or os.path.join(os.path.expanduser("~"), ".local", "state"), "dreamteam", "quota-resume")
STATE = os.path.join(SDIR, f"quota_resume_state.{HOST}.json")   # host-suffixed: the dir may be mirrored
LOG = os.path.join(SDIR, f"quota_resume.{HOST}.log")
OLD_STATE = os.path.join(HERE, f"quota_resume_state.{HOST}.json")


def state_dir():   # made only by a run that writes (a dry run writes nothing), the owner's alone
    os.makedirs(SDIR, mode=0o700, exist_ok=True)
# Claude Code starts each output block with a bullet: "●" for a turn, and since 2.1.35x "∷" for an API error
# (2026-12-31, Sen 17:05: with "●" alone every wall went unseen, "0 walled" through a 3 h wall). The block walk and
# both marks accept every bullet in BULLETS.
BULLETS = ("●", "∷")
# The real error is one output block that STARTS with its bullet; a quote inside another block never does.
ERR = re.compile(r"^[●∷] API Error: .*?(Server is temporarily limiting requests|all \d+ accounts are at their quota)")
# A turn the proxy served from its local failover model: the mark is the first words of the block.
FAILOVER = re.compile(r"^[●∷] ⚠ FAILOVER: local \S+ served this turn")
FAILOVER_WAIT = 120
# Every resume of one pane, wall or failover turn, counts against ONE hourly allowance (W7: walls were uncapped).
RESUMES_PER_HOUR = 3
# A wall's hold ends early when the proxy says a seat serves the pane's model on two runs this far apart (W7 fix 1).
EARLY_SERVING = 120
# A named reset past an hour (a weekly wall reads "2d 5h") holds the pane at most this long before the proxy is asked
# again: a seat logged back in or a redeemed reset must not leave lanes held for days on an old notice (row 1a6f6b4e).
# The once-per-sighting rule still bounds a wall no seat can clear for this model to one resume per hold.
LONG_WAIT_CAP = 3600
# "resets in 42s" (older notices) or "Quota resets in 1h 55m" / "in 7m" (teamclaude since 2026-11), and past a day
# "in 2d 5h" / "in 3d" (teamclaude's formatWait on a weekly wall; row 1a6f6b4e)
RESET = re.compile(r"resets in (?=\d)(?:(\d+)d\s*)?(?:(\d+)h\s*)?(?:(\d+)m\s*)?(?:(\d+)s)?")
# A working agent shows a spinner line like "✢ Wibbling… (3m 49s · ↓ 17.0k tokens)" or "esc to interrupt".
WORKING = re.compile(r"esc to interrupt|↓ [\d.]+k? tokens|^[✢✻✶✳✽]\s\S+…\s*\(")
SGR = re.compile(r"\x1b\[[0-9;]*m")
BLANKISH = re.compile(r"^[\s│─┃┆┊╎┊]*$")   # whitespace or leftover split borders only
# THE PER-SEAT WALL (Flow row efbe60b2, TOOLING-FRICTION 12-04 13:1x; three on 2026-12-05 with live_seats ≥ 1). Not the
# proxy's ● block: Claude Code's own footer line below the input box, "⚠ Usage limit reached · limit resets 1pm ·
# clau.de/wrap-up", with the message that bounced put back in the box rendered FAINT (pane_plain reads it as ghost).
# The seat is not the pool: there is no reset to wait for when another seat serves, so the pane gets "continue" then
# Enter AT ONCE when the box is empty or holds only a faint placeholder (2026-12-18; a TYPED box gets no key),
# SEAT_KEY_GAP seconds between text and Enter, a
# read-back of SEAT_READBACK seconds that decides resumed or bounced, at most once per SEAT_RETRY seconds per pane.
# Only the footer counts: the same words above the box are a quote (a report, an echo), never a wall.
SEAT = re.compile(r"Usage limit reached")
# Claude Code's OWN resume (PR 349 round 1 S1; measured on money and plan-62 on familiar 2026-12-05): a pane walled
# MID-TURN shows a second footer line, "Continuing automatically at 1pm · Esc to cancel", and resumes by itself at the
# reset. A key would submit a new message and cancel that, and a pane the seat affinity keeps on its walled seat
# would then be bounced AND un-resumed. Such a pane is never typed into; the line names the time.
CONTINUING = re.compile(r"Continuing automatically at (\S+)")
# 2026-12-18 (Sen 19:5x): once per 30 min per pane; it was 10 min.
SEAT_RETRY = 1800
# The proxy's quota endpoint: local on every lane host, so the unit needs no setting; the seam is for the tests' fake.
QUOTA_URL = os.environ.get("QUOTA_RESUME_QUOTA_URL") or "http://127.0.0.1:3456/teamclaude/quota"
SEAT_KEY_GAP = float(os.environ.get("QUOTA_RESUME_KEY_GAP") or 2)
SEAT_READBACK = float(os.environ.get("QUOTA_RESUME_READBACK") or 5)
# THE SEAT PATH IS ON unless QUOTA_RESUME_SEAT_TYPE is exactly 0 (Sen 2026-12-26 01:4x: off, a seat-walled lane
# never resumed). Off, a seat wall is seen and named in the line and nothing is typed; the unit sets nothing.
SEAT_TYPE = os.environ.get("QUOTA_RESUME_SEAT_TYPE") != "0"

TMUX_SOCKET = os.environ.get("QUOTA_RESUME_TMUX_SOCKET") or f"/tmp/tmux-{os.getuid()}/default"
TMUX = ["tmux", "-S", TMUX_SOCKET]        # the ONE way tmux is called here: always this socket, never a guess

DRY = "--dry-run" in sys.argv
FIXTURES = sys.argv[sys.argv.index("--fixture") + 1:] if "--fixture" in sys.argv else []


def sh(*a):
    return subprocess.run(a, capture_output=True, text=True).stdout


def log(msg):
    if DRY:
        print(msg)
        return
    state_dir()
    with open(LOG, "a") as f:
        f.write(time.strftime("%F %T ") + msg + "\n")


def box_text(raw_line):
    """(typed, faint) text of the input box line, by pane_plain's rule (W7 fix 3): the SGR parameters in order, so
    ESC[0;2m is a reset THEN faint; a split border before ❯ and the box's padding are not text. Ghost-text
    suggestions render faint; typed input does not."""
    normal, faint = split_line(raw_line)
    body = normal.lstrip(BOX_BORDER)
    opener = normal[:len(normal) - len(body)].strip(SPACE)      # the border glyphs before ❯, if any
    inner = (body[1:] if body.startswith("❯") else body).strip(SPACE)
    # xreview r1 #4: border characters are text once the prompt is past: `❯ |` is typed. Only a frame the line OPENED
    # with is closed by the same glyph at its end (`│ ❯ … │`), and that one glyph is not text.
    if opener and inner.endswith(opener[-1]) and (len(inner) == 1 or inner[-2] in SPACE):
        inner = inner[:-1].strip(SPACE)
    return inner, faint.strip()


def check_line(status, fact):
    """Publish the one CHECK line through scripts/lib/check-line.sh (the single writer: three segments, a fact
    that cannot hold a separator, an atomic replace). Never raises; a line that cannot be published is logged."""
    lib = os.path.join(HERE, "lib", "check-line.sh")
    try:
        r = subprocess.run(["bash", "-c", '. "$1" && check_line "$(check_name quota-resume)" "$2" "$3" "$4"', "_", lib, status, fact,
                            "every 2 min, owner Sen"], capture_output=True, text=True, timeout=20)
        if r.returncode != 0:
            log(f"check line not published: {r.stderr.strip()[:120]}")
        return r.stdout.strip()
    except Exception as e:
        log(f"check line not published ({type(e).__name__})")
        return ""


import os as _os
PARKED=set(_os.environ.get("PARKED_PANES","").split())
NAMES = {}          # pane id → tmux session name (a fixture: its file name)
NO_SERVER = False   # tmux answered "no server running": this user has no tmux server
PANE_PID = {}       # pane id → the pid of the pane's shell (from tmux)
RUN_ID = os.urandom(6).hex()   # this run, written to the state as "_run": the next run trusts only its stamps (r1 #2)
PROJECTS = os.environ.get("QUOTA_RESUME_PROJECTS_DIR") or os.path.join(os.environ.get("CLAUDE_CONFIG_DIR") or os.path.expanduser("~/.claude"), "projects")
PROCROOT = os.environ.get("QUOTA_RESUME_PROC") or "/proc"


def claude_running():
    """Does any process of this user named claude run on the host? (With no tmux server that means the timer is
    looking at the wrong user or socket: the silent miss this script was extended to end.)"""
    try:
        for n in os.listdir(PROCROOT):
            if n.isdigit():
                try:
                    if os.stat(f"{PROCROOT}/{n}").st_uid == os.getuid() and open(f"{PROCROOT}/{n}/comm").read().strip() == "claude":
                        return True
                except OSError:
                    pass
    except OSError:
        pass
    return False



def session_of(pane_pid):
    """(cwd, session id) of the claude process under a pane's shell, or None. Walks the process table once."""
    c = claude_of(pane_pid)
    return (c[0], c[1]) if c and c[0] and c[1] else None


def claude_of(pane_pid):
    """(cwd or None, session id or None, argv) of the first claude process under a pane's shell, or None."""
    try:
        kids = {}
        for n in os.listdir(PROCROOT):
            if n.isdigit():
                try:
                    st = open(f"{PROCROOT}/{n}/stat").read()
                    kids.setdefault(st[st.rindex(")") + 2:].split()[1], []).append(n)
                except (OSError, ValueError, IndexError):
                    pass
        todo, seen = [str(pane_pid)], set()
        while todo:
            q = todo.pop(0)
            if q in seen:
                continue
            seen.add(q)
            try:
                if q != str(pane_pid) and open(f"{PROCROOT}/{q}/comm").read().strip() == "claude":
                    argv = open(f"{PROCROOT}/{q}/cmdline", "rb").read().decode("utf-8", "replace").split("\0")
                    sid = None
                    for i, a in enumerate(argv):
                        if a in ("--resume", "-r", "--session-id") and i + 1 < len(argv):
                            sid = argv[i + 1]
                        elif a.startswith("--resume=") or a.startswith("--session-id="):
                            sid = a.split("=", 1)[1]
                    if not (sid and re.fullmatch(r"[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}", sid)):
                        sid = None
                    try:
                        cwd = os.readlink(f"{PROCROOT}/{q}/cwd")
                    except OSError:
                        cwd = None
                    return cwd, sid, argv
            except OSError:
                pass
            todo.extend(kids.get(q, []))
    except OSError:
        pass
    return None


def fixture_note(pid, ext):
    """The content of '<fixture>.<ext>' beside a fixture pane ('' when there is none)."""
    f = next((x for x in FIXTURES if os.path.basename(x) == pid), None)
    try:
        return open(f + "." + ext, encoding="utf-8").read().strip() if f else ""
    except OSError:
        return ""


def assistant_records(pid):
    """The session's assistant records, newest first (dicts), read from the last 4 MB of its transcript; nothing when
    the transcript cannot be found or read."""
    who = session_of(PANE_PID.get(pid, "")) if PANE_PID.get(pid) else None
    if not who:
        return
    cwd, sid = who
    path = os.path.join(PROJECTS, re.sub(r"[^A-Za-z0-9]", "-", cwd), sid + ".jsonl")
    try:
        with open(path, "rb") as f:
            f.seek(0, 2)
            size = f.tell()
            f.seek(max(0, size - 4_000_000))
            lines = f.read().split(b"\n")
    except OSError:
        return
    if size > 4_000_000:
        lines = lines[1:]                               # the first piece may be half a record
    for raw in reversed(lines):
        if b'"assistant"' not in raw:
            continue
        try:
            r = json.loads(raw)
        except (ValueError, RecursionError):   # a deeply nested line raises RecursionError (xreview PR 381 r1)
            continue
        if isinstance(r, dict) and r.get("type") == "assistant":
            yield r


def turn_mark(pid):
    """The DURABLE identity of the pane's current turn: the uuid of the last assistant record in the session's
    transcript ('' when it cannot be read). A fixture's mark is the content of '<fixture>.turn' beside it."""
    if FIXTURES:
        return fixture_note(pid, "turn")
    for r in assistant_records(pid):
        if isinstance(r.get("uuid"), str) and r["uuid"]:
            return r["uuid"]
    return ""


FAMILIES = ("mythos", "fable", "sonnet", "opus", "haiku")   # teamclaude's modelFamily(), in its order


def model_family(model):
    """The family teamclaude files a model id or alias under (its modelFamily()), or None."""
    if not isinstance(model, str):
        return None
    return next((f for f in FAMILIES if f in model.lower()), None)


def pane_family(pid):
    """The model family the pane's lane runs, or None when it cannot be told. The transcript first: the last assistant
    record whose model is a claude- id and that is not a subagent's (a failover turn records the local model, Claude
    Code's own errors "<synthetic>"). Else claude's --model argument. A fixture's: '<fixture>.model'."""
    if FIXTURES:
        return model_family(fixture_note(pid, "model"))
    for r in assistant_records(pid):
        m = r.get("message")
        model = m.get("model") if isinstance(m, dict) else None
        if isinstance(model, str) and model.startswith("claude-") and r.get("isSidechain") is not True:
            return model_family(model)
    c = claude_of(PANE_PID.get(pid, "")) if PANE_PID.get(pid) else None
    argv = c[2] if c else []
    for i, a in enumerate(argv):
        if a == "--model" and i + 1 < len(argv):
            return model_family(argv[i + 1])
        if a.startswith("--model="):
            return model_family(a.split("=", 1)[1])
    return None


def panes():
    global NO_SERVER
    if FIXTURES:
        for f in FIXTURES:
            NAMES[os.path.basename(f)] = os.path.basename(f)
            yield os.path.basename(f), "fixture", open(f, encoding="utf-8", errors="replace").read()
        return
    try:
        r = subprocess.run([*TMUX, "list-panes", "-a", "-F", "#{pane_id} #{pane_pid} #{session_name} #{pane_current_command}"],
                           capture_output=True, text=True, timeout=20)
    except (OSError, subprocess.SubprocessError) as e:
        raise RuntimeError(f"tmux: {type(e).__name__}")
    if r.returncode != 0:
        if "no server running" in r.stderr or "No such file or directory" in r.stderr:
            NO_SERVER = True
            return                                         # no tmux server for this user: no panes (judged below)
        raise RuntimeError(r.stderr.strip()[:80] or f"tmux exit {r.returncode}")
    for line in r.stdout.split("\n"):
        if line.split(" ",1)[0] in PARKED: continue
        if line.count(" ") >= 3:
            pid, ppid, sess, cmd = line.split(" ", 3)
            NAMES[pid] = sess
            PANE_PID[pid] = ppid
            yield pid, cmd, sh(*TMUX, "capture-pane", "-e", "-p", "-t", pid)



def seats_serving(q):
    """How many seats the proxy can route to now; 0 on any doubt (a dead fleet → don't type).

    The proxy's own `live_seats` is the answer: it is the routing predicate itself (throttles, switch thresholds,
    family buckets). 2026-11-21 (Sen, row seat-walls): the old test here counted any seat with a sliver of 5h and week
    left, so it typed "continue" 146 times into two walls (10:10-12:01, 14:05-17:00) while the proxy refused every
    request; and a seat whose fiveHour bucket is null raised AttributeError 254 times. Without `live_seats` (an older
    proxy) a seat counts only when it is active, its week is under 98 % and its 5h under 97 % (the proxy's rules)."""
    live = q.get("live_seats")
    if isinstance(live, int) and not isinstance(live, bool):
        return max(live, 0)
    if "live_seats" in q:
        return 0          # the proxy gave its count and it cannot be read: doubt (xreview PR 381 r1), not the seat walk
    n = 0
    for a in q.get("accounts") or []:
        if not isinstance(a, dict) or a.get("disabled") or a.get("status") != "active":
            continue
        b = a.get("buckets") or {}
        fh, wk = b.get("fiveHour") or {}, b.get("weeklyShared") or {}
        fu, wu = fh.get("utilization"), wk.get("utilization")
        if isinstance(wu, (int, float)) and wu < 0.98 and (fu is None or (isinstance(fu, (int, float)) and fu < 0.97)):
            n += 1
    return n


def reset_words(iso):
    """'until 14:05' (today, this host's local time), 'until Fri 03:04' (another day), or ', no reset known' when
    the proxy names none or one that cannot be read (never the raw text: it goes into the CHECK line)."""
    import datetime as _d
    m = re.fullmatch(r"(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)(?:\.\d+)?Z", iso) if isinstance(iso, str) else None
    if not m:
        return ", no reset known"
    try:
        at = _d.datetime.strptime(m.group(1), "%Y-%m-%dT%H:%M:%S").replace(tzinfo=_d.timezone.utc).astimezone()
    except (ValueError, OverflowError, OSError):
        return ", no reset known"
    return " until " + at.strftime("%H:%M" if at.date() == _d.datetime.now().astimezone().date() else "%a %H:%M")


def family_seats(q, family):
    """(seats, why held) for one model family from the proxy's live_by_model; None when the proxy gives no entry for
    it (no family, no map, an older proxy): then the default live_seats decides. An entry whose count cannot be read
    is doubt: 0."""
    lbm = q.get("live_by_model")
    if not family or not isinstance(lbm, dict) or family not in lbm:
        return None
    e = lbm[family]
    live = e.get("live_seats") if isinstance(e, dict) else None
    if not isinstance(live, int) or isinstance(live, bool):
        return 0, f"no seat for {family}: its count cannot be read"
    return max(live, 0), f"no seat for {family}" + reset_words(e.get("next_reset"))


QUOTA_FAULT = None   # the first unanswered quota ask of this run: every later ask in the run gets the same doubt


def proxy_serves(pid=None):
    """(True, '') when the proxy says a seat can serve the pane's model; else (False, why) on any doubt (dead fleet →
    don't type). With a pane, its model family's live_by_model entry decides when the proxy gives one. An endpoint
    that did not answer is not asked again in the same run (Oracle round 2 note 2: a hung one cost 5 s per held wall)."""
    global QUOTA_FAULT
    if QUOTA_FAULT is not None:
        return False, QUOTA_FAULT
    try:
        import urllib.request, json as _j
        src = os.environ.get("QUOTA_RESUME_QUOTA_FILE")   # tests read a file instead of the endpoint
        if src:
            q = _j.load(open(src))
        else:
            opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))   # loopback, never via a proxy
            with opener.open(QUOTA_URL, timeout=5) as r:
                q = _j.load(r)
    except Exception as e:
        # the quota could not be READ: doubt holds, but this is a connection fault, never a usage wall, and the CHECK
        # line and the lead read these words (Sen 2026-12-11 20:05; mirrors plan 030f094, FRICTION 267)
        log(f"proxy quota unreadable ({type(e).__name__}); not resuming")
        QUOTA_FAULT = f"TeamClaude not answering ({type(e).__name__}): a connection fault, not a usage limit"
        return False, QUOTA_FAULT
    try:   # the pane's model is read from its own transcript, not the quota: a failure there is "model unknown"
        fam = pane_family(pid) if pid is not None else None
    except Exception as e:
        log(f"pane {pid}: its model could not be read ({type(e).__name__}); the default seat count decides")
        fam = None
    try:
        per = family_seats(q, fam) if pid is not None else None
        if per is not None:
            return (True, "") if per[0] > 0 else (False, per[1])
        return (True, "") if seats_serving(q) > 0 else (False, "no seat can serve")
    except Exception as e:
        # the quota was read but its shape is not one this script knows: doubt holds, and it is no wall either (Sen
        # 2026-12-12 08:29 on dreamteam #390): the field is named where it can be
        what = ("the answer is not an object" if not isinstance(q, dict)
                else "accounts" if "accounts" in q else type(e).__name__)
        log(f"proxy quota read, but not understood ({what}: {type(e).__name__}); not resuming")
        return False, f"TeamClaude quota answer not understood ({what}): not a usage limit"


def reset_wait(text):
    """Seconds the notice says to wait: 'resets in 42s', teamclaude's 'Quota resets in 1h 55m' or, past a day,
    'Quota resets in 2d 5h'; None if it names none."""
    m = RESET.search(text)
    if not m or not any(m.groups()):
        return None
    d, h, mi, s = (int(x) if x else 0 for x in m.groups())
    return d * 86400 + h * 3600 + mi * 60 + s

ERR_WORDS = re.compile(r"API Error: (.*?) · ")


def wall_words(collapsed):
    """The error's own words for the hold line: "Request rejected (429)", "Server is temporarily limiting requests ..."."""
    m = ERR_WORDS.search(collapsed)
    return " ".join((m.group(1) if m else "API Error").split())[:80]


def look(raw):
    """What one capture of a pane shows. None when it is not a Claude Code pane at a prompt; else a dict:
    kind 'wall' | 'failover' | None (no stall) · working (a marker in the live area: the stall block after its
    first line, the box, and everything BELOW the box) · above (a marker anywhere above the stall: history, or a
    quote; not judged, so not typed into) · dialog · typed (text in the box) · collapsed (the latest output block
    as one line) · context (from the PREVIOUS output block down to the box, as one line: the turn's identity)."""
    raw_lines = raw.split("\n")
    plain_lines = [SGR.sub("", l) for l in raw_lines]
    keep = [i for i, l in enumerate(plain_lines) if not BLANKISH.match(l)]
    lines = [plain_lines[i] for i in keep]
    # the input box: the last line starting with ❯ after any split border
    box = next((i for i in range(len(lines) - 1, -1, -1) if is_prompt(lines[i])), None)   # pane_plain's rule: `│ ❯` too
    if box is None or box < 2:
        return None
    text = "\n".join(lines)
    # the stall must be the LATEST output block: the last bullet line (any of BULLETS) before the box.
    # A real bullet starts at column 0; an indented one is a quote inside a block (a report), not a block.
    bullets = [i for i in range(box) if lines[i].startswith(BULLETS)]
    block = lines[bullets[-1]:box] if bullets else []
    collapsed = " ".join(" ".join(block).split())
    start = bullets[-1] if bullets else box
    context = " ".join(" ".join(lines[(bullets[-2] if len(bullets) > 1 else 0):box]).split())
    typed, faint = box_text(raw_lines[keep[box]])
    kind = None
    if block and FAILOVER.search(collapsed):
        kind = "failover"
    elif block and ERR.search(collapsed):
        kind = "wall"
    return {"kind": kind, "collapsed": collapsed, "context": context,
            "seat": any(SEAT.search(l) for l in lines[box + 1:]),           # the per-seat wall: the footer's notice
            "continuing": next((m.group(1) for l in lines[box + 1:] for m in [CONTINUING.search(l)] if m), ""),
            "working": any(WORKING.search(l) for l in lines[box + 1:]),      # the footer, below the box: the live UI
            "above": any(WORKING.search(l) for l in lines[:box]),          # anywhere in the transcript body: not judged
            "dialog": "Do you want" in text or "Enter to select" in text or "Enter to confirm" in text,
            "typed": typed, "faint": faint}


def capture(pid):
    """A fresh capture of one pane (a fixture: its file, read again)."""
    if FIXTURES:
        f = next((x for x in FIXTURES if os.path.basename(x) == pid), None)
        return open(f, encoding="utf-8", errors="replace").read() if f else ""
    return sh(*TMUX, "capture-pane", "-e", "-p", "-t", pid)


def keys(pid, *args):
    """One tmux send-keys; True only when tmux said it worked. A fixture is never typed into."""
    if FIXTURES:
        return True
    try:
        return subprocess.run([*TMUX, "send-keys", "-t", pid, *args], capture_output=True, timeout=20).returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False


def pane_key(pid):
    """The pane's identity in the state (xreview r1 #5): its tmux server (the socket), the pane id and the pid of the
    pane's shell. A pane of the same id on another server, or after a server restart, starts with no history."""
    return f"{TMUX_SOCKET}|{pid}|{PANE_PID.get(pid, '')}"


def allowance(pid):
    """(state key, the resumes of the last hour) of this pane: the ONE hourly allowance of every resume path."""
    rs_key = "_resume:" + pane_key(pid)
    v = state.get(rs_key)
    recent = sorted(t for t in v if isinstance(t, (int, float)) and not isinstance(t, bool) and now - 3600 < t <= now) if isinstance(v, list) else []
    return rs_key, recent


# our own seat text, exactly as step 3 of seat_wall types it (the stamp included): found typed in a box, it is the text
# an earlier run left when its gap check or Enter failed, not somebody's draft (Flow 0f601dbe)
# SEAT_TEXT fits one line of a 40-column pane with its stamp (31 characters; Flow 74628087): the older 76-character text
# wrapped in any pane under about 82 columns, so not_a_composer saw two lines in the frame, the gap capture held only
# the first part, and the pane never got Enter. A pane under about 34 columns still wraps it: there the gap check fails
# and no Enter is sent, the same safe stop as before. OUR_LEFT also knows the older text, which a run of the previous
# version may have left in a wide pane's box.
SEAT_TEXT = "continue (seat wall)"
OUR_LEFT = re.compile(r"continue \((?:seat wall|auto-resume: per-seat usage wall, a seat serves again)\) \[\d\d:\d\d:\d\d\]")


def seat_wall(pid, cmd, name, raw, v):
    """The per-seat wall on one pane (row efbe60b2): the footer's notice with no working marker. Decides, types only into an
    empty or faint box (the text, a gap, Enter; a typed box gets no key), reads the pane back and names the outcome in the line."""
    why = "seat wall: "
    if v["continuing"]:   # Claude Code resumes this one itself; a key would cancel that
        walled.append((name, why + f"Claude Code resumes it at {v['continuing']}: not typed into"))
        return
    if v["dialog"]:
        walled.append((name, why + "a dialog is open"))
        return
    st = pane_state(raw)[3]
    if st == "none":
        if DRY: print(f"skip {pid}: seat notice with no input box on screen")
        # named, never silent (TOOLING-FRICTION 2026-12-18 19:14: a walled lane sat unseen; from closed #534)
        walled.append((name, why + "no input box read on screen: not typed into"))
        return
    if st == "queued":
        walled.append((name, why + "input is queued behind a turn: not typed into"))
        return
    # TYPED text is somebody's: a draft, or the cursor line of a menu whose words the dialog check does not know
    # (Claude Code draws a menu's cursor as ❯ too, and Enter on it would choose for the agent). A tool that types
    # into agents' panes never answers a prompt for them (Sen 2026-12-18 20:1x on dreamteam #514), so a typed box
    # gets no key, as on every other path of this script.
    # The one typed text that is not somebody's: our own, left by a run whose gap check or Enter failed (Flow 0f601dbe).
    # It gets the same looks as an empty box, then Enter alone; nothing is typed over it.
    left = pane_state(raw)[1] if st == "typed" and OUR_LEFT.fullmatch(pane_state(raw)[1]) else None
    if st == "typed" and not left:
        walled.append((name, why + "typed text in its box: not typed into"))
        return
    # an EMPTY or faint box gets keys only when it is positively the composer (#514 round 1): a lone ❯ line framed by
    # two rules, not shaped like a menu option. Anything else stays as it is, and the wall waits for its reset.
    nc = not_a_composer(raw)
    if nc:
        walled.append((name, why + nc + ": not typed into"))
        return
    key = "_seat:" + pane_key(pid)   # W7 r1 #5: the pane's server and incarnation, not its id alone
    last = state.get(key)
    if isinstance(last, (int, float)) and now < last + SEAT_RETRY:
        walled.append((name, why + f"tried {int((now - last) / 60)} min ago, next try in {int((last + SEAT_RETRY - now + 59) / 60)} min"))
        return
    rs_key, recent = allowance(pid)   # the hourly allowance every resume path shares (xreview r1 #1)
    if len(recent) >= RESUMES_PER_HOUR:
        walled.append((name, why + f"{RESUMES_PER_HOUR} resumes already this hour: held"))
        return
    if DRY:
        print(f"match {pid} ({cmd}): seat wall, box={st}, serves={proxy_serves(pid)[0]} model={pane_family(pid)}")
        return
    if not SEAT_TYPE:   # off (above, QUOTA_RESUME_SEAT_TYPE=0): seen and named, never typed into
        walled.append((name, why + "the seat path is off (QUOTA_RESUME_SEAT_TYPE is 0): not typed into"))
        return
    # 1. a seat first (for the pane's model): with none, the pane is not touched at all
    serves, held = proxy_serves(pid)
    if not serves:
        log(f"hold {pid}: seat wall, {held}; no key sent")
        walled.append((name, why + held))
        return
    # 2. the pane again, right before the key: the same wall, the same box, nobody working
    again_raw = capture(pid)
    again = look(again_raw)
    if (again is None or again["kind"] is not None or not again["seat"] or again["working"] or again["dialog"] or again["continuing"]
            or pane_state(again_raw)[3] != st or pane_state(again_raw)[1:3] != pane_state(raw)[1:3] or not_a_composer(again_raw)):
        log(f"skip {pid}: the pane changed between the first look and the key; no key sent")
        walled.append((name, why + "changed while being looked at: left alone, looked at again next run"))
        return
    # 3. the keys, only ever into an EMPTY box or one holding only faint text: the text, SEAT_KEY_GAP seconds, then
    #    Enter. Faint text in a POSITIVELY identified composer (not_a_composer) is Claude Code's placeholder (its
    #    predicted next prompt, or "Resend your message to try again"), and Enter on a placeholder sends nothing
    #    (2026-12-18 19:13:31, morpheus-raven: "bounced", no message reached the transcript), so typing replaces it.
    #    Each key checked; a refused key is reported and is not a try.
    #    THE RESIDUAL WINDOW (#514 round 1, Sen 2026-12-19 00:0x): tmux cannot check and type in one step. The pane is
    #    read right before each key (the look before the text, the gap capture before Enter), so what is left is the
    #    time from that capture to its send-keys, two subprocess calls (usually
    #    milliseconds; scheduling gives no bound). A walled agent runs no turn,
    #    so no prompt of its own can open in it; something else drawing a prompt into a walled pane in that
    #    window is the case this cannot rule out. Wrong keys on an agent's prompt are worse than a stall: any
    #    doubt above leaves the pane alone and the wall waits for its reset.
    did = "continue typed"
    failed = None
    message = SEAT_TEXT + time.strftime(" [%H:%M:%S]", time.localtime(now))
    if left:
        # our text is already in the box, unchanged since the first look (step 2 compared it): Enter alone
        did = "our continue was left in its box, Enter pressed"
        if not keys(pid, "Enter"):
            failed = "Enter was refused: our text still sits in the box"
    elif not keys(pid, "-l", message):
        failed = "the text was refused: nothing sent"
    else:
        time.sleep(SEAT_KEY_GAP)
        # the pane AGAIN before Enter (round 1 X3): the box must hold exactly our text, the notice still in the
        # footer, nobody working, no dialog; else the text is left where it is and nothing is sent
        gap_raw = capture(pid)
        gap = look(gap_raw)
        if (gap is None or gap["kind"] is not None or not gap["seat"] or gap["working"] or gap["dialog"] or gap["continuing"]
                or pane_state(gap_raw)[1] != message or not_a_composer(gap_raw)):
            log(f"changed during the gap {pid}: text left in the box, no Enter")
            walled.append((name, why + did + ", changed during the gap: text left in the box, no Enter"))
            return
        if not keys(pid, "Enter"):
            failed = "the text is typed but Enter was refused: it sits in the box"
    if failed:
        log(f"send failed {pid}: seat wall, {failed}")
        global refused
        refused += 1
        walled.append((name, why + "send failed (" + failed + ")"))
        return
    state[key] = now
    state[rs_key] = recent + [now]   # a key that was sent is a resume, whatever the read-back says
    if FIXTURES:
        log(f"would resume {pid} (seat wall; a fixture is never typed into)")
    # 4. the read-back: the pane after SEAT_READBACK seconds decides what the line says
    time.sleep(SEAT_READBACK)
    after_raw = capture(pid)
    after = look(after_raw)
    if after is not None and after["continuing"]:
        # Claude Code took the key as its own resume and scheduled it (round 2 R2-1): resumed by itself, not bounced
        walled.append((name, why + did + f", Claude Code resumes it at {after['continuing']}"))
        log(f"resumed by itself {pid} ({cmd}): seat wall, {did}, Claude Code continues at {after['continuing']}")
        return
    if left:
        # Enter alone (Oracle r1 on PR 736, medium): the first look held our typed text, so a box that changed says
        # nothing. Still walled is the notice up, nobody working, and the box empty, faint, or still holding our text.
        still = after is not None and not after["working"] and after["seat"]
        if still:
            a = pane_state(after_raw)
            still = a[3] in ("empty", "ghost") or (a[3] == "typed" and a[1] == left)
        gone = not still
    else:
        gone = after is None or after["working"] or not after["seat"] or pane_state(after_raw)[3] != st or pane_state(after_raw)[1:3] != pane_state(raw)[1:3]
    if gone:
        walled.append((name, why + did + ", resumed"))
        log(f"resumed {pid} ({cmd}) from a seat wall: {did}")
    else:
        walled.append((name, why + did + f", bounced: the notice is still up, next try in {SEAT_RETRY // 60} min"))
        log(f"bounced {pid} ({cmd}): seat wall, {did}, the notice is still up after {SEAT_READBACK:g} s")


try:
    state = json.load(open(STATE if os.path.exists(STATE) or STATE == OLD_STATE else OLD_STATE))
except Exception:
    state = {}
if not isinstance(state, dict):
    state = {}
PREV_RUN = state.get("_run") if isinstance(state.get("_run"), str) else None   # the run that wrote this state
now = time.time()
seen_now = set()
read = 0
walled = []          # (name, why it was or was not resumed), in pane order
unmarked = set()     # stalled panes whose transcript could not be read: their turns are told apart by time
refused = 0          # sends that tmux refused: the resume itself could not be typed → the line is FAIL
try:
    all_panes = list(panes())
except RuntimeError as e:
    if DRY:
        print(f"tmux cannot be read ({e})")
    else:
        log(f"tmux cannot be read ({e})")
        check_line("fail", f"tmux cannot be read ({e})")
    sys.exit(0)
for pid, cmd, raw in all_panes:
    read += 1
    name = NAMES.get(pid, pid)
    v = look(raw)
    if v is not None and v["kind"] is None and v["seat"] and not v["working"]:
        seat_wall(pid, cmd, name, raw, v)
        continue
    if v is None or v["kind"] is None:
        if DRY and v and v["dialog"]: print(f"skip {pid}: dialog on screen")
        continue
    failover = v["kind"] == "failover"
    kind = "failover turn, " if failover else ""
    if v["working"]:
        if DRY: print(f"skip {pid}: working again")
        continue   # the agent is already working again
    if v["above"]:
        if DRY: print(f"skip {pid}: a working marker above the input box")
        walled.append((name, kind + "a working marker is on screen above the input box: not typed into"))
        continue
    if v["dialog"]:
        if DRY: print(f"skip {pid}: dialog on screen")
        walled.append((name, kind + "a dialog is open"))
        continue
    if v["typed"]:
        if DRY:
            print(f"skip {pid}: typed input {v['typed'][:40]!r}")
        walled.append((name, kind + "typed text in its box"))
        continue
    if v["continuing"]:   # Claude Code resumes this one itself; a key would cancel that (Oracle round 2 note 1)
        walled.append((name, kind + f"Claude Code resumes it at {v['continuing']}: not typed into"))
        continue
    nc = not_a_composer(raw) if v["faint"] else ""   # faint text is typed over only in the composer (round 2 note 3)
    if nc:
        walled.append((name, kind + nc + ": not typed into"))
        continue
    collapsed = v["collapsed"]
    wait = None if failover else reset_wait(collapsed)
    # a quota notice names its own reset, and gets 30 s of grace on top, held at most LONG_WAIT_CAP before the proxy
    # is asked; a failover turn names none: 120 s, exactly
    due = (FAILOVER_WAIT if failover else min(300 if wait is None else wait, LONG_WAIT_CAP) + 30)
    # THE TURN, not its text and not the screen: the pane, the stall block, and the id of the transcript's last
    # assistant record. Without a transcript (mark ""), the block alone, and time decides below.
    mark = turn_mark(pid)
    key = pane_key(pid) + ":" + hashlib.sha1((collapsed + "\x00" + mark).encode()).hexdigest()[:12]
    seen_now.add(key)
    new_hold = key not in state   # a first sighting of this wall's key: the hold starts now (Flow 3b0933ff); a re-armed
    # key (below) is past its due already and goes straight to the resume path, which logs its own line
    first = state.get(key, {}).get("first", now)
    done = state.get(key, {}).get("done", False)
    done_at = state.get(key, {}).get("done_at")
    serving_since = state.get(key, {}).get("serving_since")
    if (not isinstance(serving_since, (int, float)) or isinstance(serving_since, bool) or serving_since > now
            or PREV_RUN is None or state.get(key, {}).get("serving_run") != PREV_RUN):
        serving_since = None   # only this script's previous run, which asked the proxy, vouches for it (r1 #2)
    if done and not mark and isinstance(done_at, (int, float)) and not isinstance(done_at, bool) and now >= done_at + due:
        # no transcript to tell turns apart: a stall we resumed (a failover turn or a wall, W7 fix 2), still stalled a
        # full wait later, is treated as a new one (the hourly allowance below still applies). Never held for ever on
        # a screen.
        done, first = False, done_at
    state[key] = {"first": first, "done": done, "done_at": done_at, "serving_since": serving_since, "serving_run": None,
                  # for the closing line (Flow 3b0933ff): whose wall this is and when its hold ends
                  "pid": pid, "wall": not failover, "resume_at": first + due}
    if not mark:
        unmarked.add(name)
    if DRY:
        named = FAILOVER_WAIT if failover else (300 if wait is None else wait)
        print(f"match {pid} ({cmd}): wait={named}s hold={due - (0 if failover else 30)}s done={done} due_in={int(first + due - now)}s serves={proxy_serves(pid)[0]} model={pane_family(pid)}")
        continue
    if done:
        walled.append((name, kind + "resumed once already, still on the same turn"))
        continue
    early = False
    if now < first + due:
        if not failover:
            # W7 fix 1: a seat that serves this pane's model ends the hold before the notice's reset, once the proxy
            # has said so on two runs EARLY_SERVING apart with no "no" between them. Asked every run while held: a
            # "no" (or doubt) starts the count again.
            serves_now = proxy_serves(pid)[0]
            if new_hold:   # ONE line when the hold starts, then none until its key changes or it ends (Flow 3b0933ff)
                log(f"wall seen {pid}: {wall_words(collapsed)}; serves={serves_now}; holds {due}s, resume at "
                    + time.strftime("%H:%M:%S", time.localtime(first + due)) + " (sooner once a seat serves)")
            if serves_now:
                if serving_since is None:
                    serving_since = now
                early = now - serving_since >= EARLY_SERVING
            else:
                serving_since = None
            state[key]["serving_since"] = serving_since
            state[key]["serving_run"] = RUN_ID if serving_since is not None else None   # vouched for by this run
        if not early:
            walled.append((name, kind + f"waits {int(first + due - now)} s" + ("" if failover else " for the reset")))
            continue
    # ONE hourly allowance per pane for every resume, walls, failover turns and seat walls alike (W7 fix 1, r1 #1),
    # keyed by the pane's server and incarnation (r1 #5)
    rs_key, recent = allowance(pid)
    if recent:
        state[rs_key] = recent
    if len(recent) >= RESUMES_PER_HOUR:
        walled.append((name, kind + f"{RESUMES_PER_HOUR} resumes already this hour: held"))
        continue
    # 1. Can a seat serve the pane's model? Asked BEFORE any key: with no seat, the pane is not touched at all.
    serves, held = proxy_serves(pid)
    if not serves:
        state[key]["serving_since"] = state[key]["serving_run"] = None   # this "no" is between (xreview r1 #3)
        log(f"hold {pid}: {held}; no key sent")
        walled.append((name, kind + held))
        continue
    # 2. Look at the pane AGAIN, now. The first capture is as old as the walk over every other pane and the quota
    #    call: someone may have typed, a dialog may have opened, the agent may be working. Only a pane that still
    #    shows the SAME stall, an empty box, no dialog and no work gets a key.
    again_raw = capture(pid)
    again = look(again_raw)
    if (again is None or again["kind"] != v["kind"] or again["collapsed"] != collapsed or again["context"] != v["context"]
            or again["working"] or again["above"] or again["dialog"] or again["typed"] or again["continuing"]
            or (again["faint"] and not_a_composer(again_raw)) or turn_mark(pid) != mark):
        log(f"skip {pid}: the pane changed between the first look and the send; no key sent")
        walled.append((name, kind + "changed while being looked at: left alone, looked at again next run"))
        continue
    # 3. The keys, each one checked. Ctrl-U (a prompt that looked empty), the text, Enter. A key tmux refused
    #    stops the sequence, is reported, and is NOT recorded as a resume.
    #    The message ends with the time: it is what makes the NEXT turn's context differ from this one's.
    message = ("continue (auto-resume: your last turn was served by the local failover model and did nothing; a seat serves again)"
               if failover else "continue (jp-ab auto-resume after quota reset)") + time.strftime(" [%H:%M:%S]", time.localtime(now))
    failed = None
    if again["faint"]:   # the Ctrl-U may clear a queued line rendered faint: never silently (W7 fix 3, supplement)
        log(f"cleared dim box text {pid}: {again['faint'][:40]!r}")
    if not keys(pid, "C-u"):
        failed = "the clearing key was refused: nothing typed"
    elif not keys(pid, "-l", message):
        failed = "the text was refused: nothing sent"
    elif not keys(pid, "Enter"):
        failed = "the text is typed but Enter was refused: it sits in the box"
    if failed:
        log(f"send failed {pid}: {failed}")
        refused += 1
        walled.append((name, kind + "send failed (" + failed + ")"))
        continue
    if FIXTURES:
        log(f"would resume {pid} (a fixture is never typed into)")
    state[key]["done"] = True
    state[key]["done_at"] = now
    state[key]["serving_since"] = state[key]["serving_run"] = None
    state[rs_key] = recent + [now]
    walled.append((name, kind + ("resumed: a seat serves before the notice's reset" if early else "resumed")))
    log(f"resumed {pid} ({cmd}) after {'a failover turn' if failover else 'quota error'}, waited {int(now-first)}s"
        + (f" (early: a seat served for {int(now - serving_since)}s)" if early else ""))
if DRY:
    print(f"dry-run: {read} panes read via {TMUX_SOCKET}" + (" (no server on that socket)" if NO_SERVER else ""))
    print(f"dry-run: seat wall gap={SEAT_KEY_GAP:g}s readback={SEAT_READBACK:g}s retry={SEAT_RETRY}s typing={'on' if SEAT_TYPE else 'off'}")
if not DRY:
    # A wall that left the screen and that this script never resumed: one closing line (Flow 3b0933ff). Someone typed
    # into it, the turn went on, or the pane changed; its hold ends here either way.
    for k, v in state.items():
        if (k not in seen_now and isinstance(v, dict) and v.get("wall") is True and v.get("done") is False
                and isinstance(v.get("pid"), str) and isinstance(v.get("resume_at"), (int, float))
                and isinstance(v.get("first"), (int, float))):
            log(f"wall gone {v['pid']}: hold ended {'before' if now < v['resume_at'] else 'after'} its resume at "
                + time.strftime("%H:%M:%S", time.localtime(v["resume_at"])) + f", after {int(now - v['first'])}s, no key sent by"
                " this script (resumed by someone else, the turn went on, or the pane changed)")
    state = {k: v for k, v in state.items() if k in seen_now
             or (k.startswith("_resume:") and "|" in k and isinstance(v, list) and any(isinstance(t, (int, float)) and t > now - 3600 for t in v))
             or (k.startswith("_seat:") and isinstance(v, (int, float)) and v > now - SEAT_RETRY)}
    state_dir()
    state["_run"] = RUN_ID
    json.dump(state, open(STATE, "w"))
    if STATE != OLD_STATE and os.path.exists(OLD_STATE):
        try:
            os.unlink(OLD_STATE)
        except OSError:
            pass
    if walled:
        # EVERY walled pane is named, with its reason: the line exists so that none of them sits unseen
        note = f"; no transcript found for {', '.join(sorted(unmarked))}: turns told apart by time" if unmarked else ""
        # a key tmux REFUSED means this script cannot do its one job on that pane: fail, with every pane still named
        check_line("fail" if refused else "warn", f"{read} panes read, {len(walled)} walled: " + ", ".join(f"{n} ({why})" for n, why in walled) + note)
    elif read == 0 and NO_SERVER and claude_running():
        check_line("warn", f"no tmux server for this user at {TMUX_SOCKET}, yet claude processes run here: this timer runs as the wrong user or on the wrong socket, and sees no lane (quota-resume-ctl.sh install sets the socket)")
    else:
        check_line("ok", f"{read} panes read, 0 walled")
