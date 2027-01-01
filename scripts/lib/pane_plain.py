#!/usr/bin/env python3
"""dreamteam — read a tmux pane the way a person sees it: a FAINT prompt line is not typed text.

    tmux capture-pane -p -e -t <pane> | pane_plain.py            the pane as plain text, input box cleaned
    tmux capture-pane -p -e -t <pane> | pane_plain.py --typed    what is really typed in the input box (or nothing)
    tmux capture-pane -p -e -t <pane> | pane_plain.py --ghost    the faint suggestion in the input box (or nothing)
    tmux capture-pane -p -e -t <pane> | pane_plain.py --state    typed | queued | ghost | empty | none (one word)
    tmux capture-pane -p -e -t <pane> | pane_plain.py --busy     busy | idle | unknown | none (one word: is a turn running?)
    tmux capture-pane -p -e -t <pane> | pane_plain.py --tasks    "N shells" | "N background tasks" from the status line (or nothing)

Why (measured 2026-11-21 17:38 on a lane pane): Claude Code shows its predicted next prompt in the input box as a
PLACEHOLDER, rendered faint (SGR 2, `ESC[2m`). `capture-pane -p` drops the attribute, so the suggestion reads as
text someone typed and never sent. Four "lines signed by the lead, typed but unsent" on 11-20/21 were this: nobody
typed them, Ctrl-U cleared nothing, no send log could ever show them. `scripts/quota_resume.py` has known since
2026-10-05 (its `typed_text`); this is the same rule in one place for every other reader (poke.sh, pane-peek.sh,
the lead's sweep).

Which line is the input box (2026-12-02, dreamteam ledger L315, L318; J13 row 10; xreview #340 round 1): Claude
Code draws its input between two frame rules (`────`, or `╭─` / `╰─`). A FRAME is two rules with no rule between
them that enclose a prompt line (a line whose text, after any box-drawing border, starts with `❯`); the box is the
last prompt line inside the LAST frame. A lone rule (an output separator, the footer's rule) is not a frame, and a
rule pair that encloses nothing but the queued hint is not one either: an unrelated rule pair cannot steal the
selection from the real input. With NO frame on screen there is NO box: a `❯` line in conversation text (the echo
of a prompt already sent, an example in output) is never the live box, so `--typed` is empty and `--state` is
`none`. A prompt line whose `❯` is drawn on background 48;5;237 is the conversation's echo of a SENT prompt
(measured 2026-12-18) and is never the box, inside a frame or not (Sen 16:0x: such an echo read TYPED-NOT-SENT after
the line had been answered). On the box line every character rendered faint is dropped; faint text on any OTHER line, a prompt-looking
one included, is kept (dim hints, footers and transcript echoes are real output). Attributes are read per line
(tmux re-emits them at each line start): SGR 2 turns faint on; SGR 0, an empty SGR and SGR 22 turn it off; the
operands of an extended colour (38/48/58 with 5;n or 2;r;g;b, colons or semicolons) are operands, never attributes.
Everything else is only stripped. The capture MUST be taken with `-e`: without escape codes nothing here can tell
typed from suggested, and the text passes through unchanged.

--state: `typed` (typed and not sent), `queued` (the queued hint "Press up to edit queued messages", as a WHOLE
line, stands IN ITS PLACE: under the box inside the frame, or on the first line under the frame; or the box holds
nothing but that hint rendered FAINT, its placeholder while a line waits behind a running turn, measured on
2.1.337; input waits behind the turn, and on an idle lane the lane is walled, L318), `ghost` (only a faint suggestion), `empty`, `none`
(no input box on screen). Typed text that contains the hint's words, or starts with them, is typed text.
`empty` is a promise that an Enter there submits nothing (friction 2026-12-27 05:35), so a bare prompt line is not
enough. Every other line between the box's rules must be blank, the echo of a sent prompt aside: written text there is `typed` (a draft whose first line
is blank), faint text alone is `ghost`. And only the footer may follow the box, a footer line being indented by two
spaces (measured 2026-12-30: every line under the box in 28 panes on two hosts). Anything else under it is another
program's prompt below an old frame ("[Y/n]", a password): `none`.

--busy (Flow 3010dc18, Sen 2026-12-18 15:3x: the sweep's /compact went to panes mid-turn, three to one lane in a day):
`busy` when a turn runs, `idle` when none does, `unknown` when the screen cannot tell, `none` with no input box on
screen. A turn runs when (1) the FOOTER, any line below the box's frame, says "esc to interrupt" (Claude Code's live
UI; the phrase is not told apart from output there, so a quote of it below the frame reads busy too: a false busy,
which only holds), or (2) the nearest spinner line just above the frame (at most 8 non-blank lines up, newest first)
is present-progressive: a spinner glyph (· ✢ ✳ ✶ ✻ ✽ * ●), ONE word ending in "…", then nothing or a "(…)" (e.g.
"✻ Thinking… (12s · ↓ 1.2k tokens)"). A past-tense completion, a word ending in "ed" then "for <digit>" ("✻ Worked
for 3m 2s", "✻ Cooked for 1m 58s · done 11:12 AM"), nearer the frame ends the search: idle (the newest wins;
agent-activity.sh's rule). "● Searching for 3 matches" is output, not a completion. `unknown` (xreview 501 r1 #2):
more than 8 non-blank lines above the frame and none of the 8 nearest is a spinner or a completion: a spinner may sit
above the window, so the screen is no evidence of idle. `idle` without a completion means every line above the
frame was read and none is a spinner. A quoted "esc to interrupt" in the transcript above the frame is not the footer
and does not count. Only the exact word `idle` means idle to a caller: a reader that fails prints the pane text,
which is never `idle`.

Never hides typed text by mistake: bytes that are not valid UTF-8 are kept, and if anything in here raises, the
input is printed with its escape codes stripped and nothing removed (exit 0): a reader then sees MORE, not less.
"""
import re
import sys

CSI = re.compile(r"(\x1b\[[0-9;:?]*[ -/]*[@-~])")
SGR = re.compile(r"^\x1b\[([0-9;:]*)m$")
OTHER_ESC = re.compile(r"\x1b(?:\][^\x07\x1b]*(?:\x07|\x1b\\)|[@-Z\\-_])")
BORDER = "│┃|╎┆┊ \t"
PAD = BORDER + "\u00a0"                                # the box's padding: Claude Code draws an EMPTY box as ❯ + NBSP
# (one capture, %7 on 2026-12-05: ESC[39m❯ + U+00A0). A limit: a lone NBSP someone typed is the same bytes as that
# padding and reads as empty; U+2007 / U+202F / U+200B are not in PAD until a capture shows them (#345 round 1).
RULE = re.compile(r"^\s*[╭╰]?─{3,}")                  # a frame rule above or below the input box
QUEUED = re.compile(r"^[❯↑]?\s*press up to edit queued messages?\s*$", re.I)   # Claude Code's hint, whole
ECHO_BG = ("5:237", "rgb:58:58:58")                    # the background of a SENT prompt's echo in the conversation
# (palette 237 is #3a3a3a: the same colour written as truecolour 48;2;58;58;58 is the echo too, xreview #502 r2 item 2)
# (measured on familiar %25, 2026-12-18 16:0x: ESC[38;5;246m ESC[48;5;237m ❯ ESC[38;5;231m <text>); the live box line
# has no background. Sen 16:0x: plan-62's echo read TYPED-NOT-SENT at 14:38:59, after the line had been answered.


def num(p):
    """One SGR number by value (xreview dreamteam#502 r1 item 2): 049 is 49, 0237 is 237, 02 is 2. An empty parameter,
    or anything not ASCII digits, stays as it is. No int(): a number longer than Python's int-string limit raised
    there (r2 item 3), so the value is the digits with their leading zeros dropped."""
    return (p.lstrip("0") or "0") if p.isascii() and p.isdigit() else p


def faint_params(params):
    """Walk one SGR's parameters (split on ;): → the faint state changes, in order. A parameter with : sub-parameters
    is one unit (38:2:cs:r:g:b, 38:5:n, 4:3): its head decides and the rest are its operands, never attributes. In
    the ; form an extended colour (38/48/58) takes 5;n or 2;r;g;b as operands. Only a bare 2 sets faint; 0, 22 and
    an empty parameter clear it. Numbers compare by value (num)."""
    out, i = [], 0
    while i < len(params):
        subs = [num(s) for s in params[i].split(":")]
        head = subs[0]
        if len(subs) > 1:                              # a colon group is one parameter, operands included
            i += 1
            continue
        if head in ("38", "48", "58"):
            kind = num(params[i + 1]) if i + 1 < len(params) else ""
            i += 3 if kind == "5" else 5 if kind == "2" else 2
            continue
        if head in ("", "0", "22"):
            out.append(False)
        elif head == "2":
            out.append(True)
        i += 1
    return out


def background(params, bg):
    """The background after one SGR's parameters (split on ;), from `bg`: "5:n" for a palette colour, "rgb:r:g:b"
    for a truecolour one ("rgb" when its operands are missing), "basic",
    or None for the default. Walked like faint_params: a colon group is one unit, and 38/58 operands are skipped;
    numbers compare by value (num)."""
    i = 0
    while i < len(params):
        subs = [num(s) for s in params[i].split(":")]
        head = subs[0]
        if len(subs) > 1:
            if head == "48":
                rgb = subs[3:6] if len(subs) >= 6 else subs[2:5]     # 48:2:cs:r:g:b (T.416) or 48:2:r:g:b
                bg = ("5:" + subs[2] if len(subs) > 2 and subs[1] == "5"
                      else "rgb:" + ":".join(rgb) if subs[1:2] == ["2"] and len(rgb) == 3 else "rgb")
            i += 1
            continue
        if head in ("38", "48", "58"):
            kind = num(params[i + 1]) if i + 1 < len(params) else ""
            if head == "48":
                if kind == "5" and i + 2 < len(params):
                    bg = "5:" + num(params[i + 2])
                elif kind == "2":
                    bg = "rgb:" + ":".join(num(x) for x in params[i + 2:i + 5]) if i + 4 < len(params) else "rgb"
            i += 3 if kind == "5" else 5 if kind == "2" else 2
            continue
        if head in ("", "0", "49"):
            bg = None
        elif head.isdigit() and len(head) <= 3 and (40 <= int(head) <= 47 or 100 <= int(head) <= 107):
            bg = "basic"
        i += 1
    return bg


def sent_echo(raw):
    """True when the line's ❯ is drawn on the sent-prompt echo background (ECHO_BG): the conversation's echo of a
    prompt already sent, never the input box, whatever frame it stands in."""
    bg = None
    for tok in CSI.split(OTHER_ESC.sub("", raw)):
        if not tok:
            continue
        if tok.startswith("\x1b["):
            m = SGR.match(tok)
            if m:
                bg = background(m.group(1).split(";") if m.group(1) else ["0"], bg)
            continue
        if "❯" in tok:
            return not tok[:tok.index("❯")].strip(BORDER) and bg in ECHO_BG
        if tok.strip(BORDER):
            return False
    return False


def split_line(raw):
    """→ (normal text, faint text) of one captured line, escape codes removed."""
    raw = OTHER_ESC.sub("", raw)
    normal, faint, dim = [], [], False
    for tok in CSI.split(raw):
        if not tok:
            continue
        if tok.startswith("\x1b["):
            m = SGR.match(tok)
            if m:
                params = m.group(1).split(";") if m.group(1) else ["0"]
                for state in faint_params(params):
                    dim = state
            continue                                   # any other control sequence: dropped
        (faint if dim else normal).append(tok)
    return "".join(normal), "".join(faint)


def is_prompt(plain):
    return plain.lstrip(BORDER).startswith("❯")


def is_hint(plain):
    return bool(QUEUED.match(plain.strip(BORDER)))


def box_index(wholes, raws):
    """Index of the input box among the plain lines: the last prompt line inside the last frame, a frame being two
    rules with no rule between them that enclose a prompt line other than the queued hint (a rule pair around only
    the hint is not a frame: #340 round 2) or a sent prompt's echo (sent_echo). None without a frame."""
    rules = [i for i, w in enumerate(wholes) if RULE.match(w)]
    for top, bottom in reversed(list(zip(rules, rules[1:]))):
        inside = [i for i in range(top + 1, bottom)
                  if is_prompt(wholes[i]) and not is_hint(wholes[i]) and not sent_echo(raws[i])]
        if inside:
            return inside[-1]
    return None


def hint_box(raws, wholes):
    """Index of an input box that shows ONLY the queued hint as its FAINT placeholder, or None. Measured on a real
    pane 2026-12-05 (Claude Code 2.1.337, issue 339): while a turn runs and a line waits behind it, the frame holds
    one prompt line, `❯` + a no-break space + the hint rendered faint (SGR 2); the queued line itself stands above
    the frame. Faint is what tells it from text: a hint in NORMAL weight between two rules (typed words, quoted
    output) is still no frame (#340 round 2). Only asked when no frame holds a real prompt line."""
    rules = [i for i, w in enumerate(wholes) if RULE.match(w)]
    for top, bottom in reversed(list(zip(rules, rules[1:]))):
        # an echo is never the box here either (xreview dreamteam#502 r1 item 1)
        inside = [i for i in range(top + 1, bottom) if is_prompt(wholes[i]) and not sent_echo(raws[i])]
        if len(inside) != 1:
            continue
        normal, faint = split_line(raws[inside[0]])
        if QUEUED.match(faint.strip()):                # the hint, faint (the line is nothing but the hint: there is
            return inside[0]                           # no frame with a real prompt line, or this is not asked)
    return None


def queued_here(wholes, box):
    """The hint in its place: a line under the box inside the frame, or the first line under the frame's bottom
    rule (the box itself is never the hint: a rule pair around only the hint is no frame)."""
    for i in range(box + 1, len(wholes)):
        if RULE.match(wholes[i]):
            nxt = i + 1
            return nxt < len(wholes) and is_hint(wholes[nxt])
        if is_hint(wholes[i]):
            return True
    return False


def rest_of_box(raws, wholes, box):
    """→ (written text, faint text, anything written) of the box's other lines, for a prompt line that holds nothing: a
    draft can start on its second line. A prompt-looking line above the box line gives no text to --typed (it never did), but it is not
    blank, so the caller must not call the box empty: `written` is then True with no text."""
    top = max(i for i in range(box) if RULE.match(wholes[i]))
    bottom = min(i for i in range(box + 1, len(wholes)) if RULE.match(wholes[i]))
    text, dim, written = [], [], False
    for i in range(top + 1, bottom):
        if i == box:
            continue
        if sent_echo(raws[i]):                             # a prompt already sent is not a draft
            continue
        normal, faint = (part.strip(PAD) for part in split_line(raws[i]))
        written = written or bool(normal)
        if normal and not is_prompt(wholes[i]):
            text.append(normal)
        if faint:
            dim.append(faint)
    return " ".join(text), " ".join(dim), written


def foreign_below(wholes, box):
    """True when a line that is not the footer's stands under the box's frame (a footer line is indented by two)."""
    bottom = min(i for i in range(box + 1, len(wholes)) if RULE.match(wholes[i]))
    return any(w.strip() and not w.startswith("  ") for w in wholes[bottom + 1:])


def process(text):
    """→ (lines as plain text with the box's faint text dropped, typed text of the input box, its faint text, state)."""
    raws = text.split("\n")
    wholes = [split_line_plain(r) for r in raws]
    box = box_index(wholes, raws)
    out, typed, ghost = list(wholes), "", ""
    if box is not None:
        normal, faint = split_line(raws[box])
        out[box] = normal.rstrip()
        body = normal.lstrip(BORDER)
        typed = body[1:].strip(PAD) if body.startswith("❯") else body.strip(PAD)   # Flow row 82e40dd7: an NBSP
        ghost = faint.strip()                              # alone is no text; str.strip() already drops NBSP, and a
    hint = hint_box(raws, wholes) if box is None else None
    if hint is not None:                               # the box shows only the faint hint: input waits behind the turn
        out[hint] = split_line(raws[hint])[0].rstrip()
        state = "queued"
    elif box is None:
        state = "none"
    elif queued_here(wholes, box):                     # input waits behind the turn (L318); the hint is not typed
        state = "queued"
    else:
        written = bool(typed)
        if not typed and not ghost:
            typed, ghost, written = rest_of_box(raws, wholes, box)
        state = "typed" if written else "ghost" if ghost else "none" if foreign_below(wholes, box) else "empty"
    return out, typed, ghost, state


INTERRUPT = re.compile(r"esc to interrupt", re.I)
# The footer's permission-mode line, on screen under the frame in every pane: "⏵⏵ bypass permissions on …",
# "⏵⏵ accept edits on …", "⏸ plan mode on …". While a turn runs it carries "esc to interrupt" (measured 12-26 on
# familiar: every busy lane); without any "esc to" it is a sign of idle that no spinner above the window can hide
# (JP 12-26 "why unread?", realmwatch e059705e). The default footer ("? for shortcuts") was not measured: not a sign.
MODE_LINE = re.compile(r"^\s*(?:⏵⏵ .*\bon\b|⏸ plan mode on\b)")
ESC_TO = re.compile(r"\besc to\b", re.I)
# a usage wall under the frame (hearth_collect's FOOT_WALL phrases): its text need not say "esc to" ("⚠ Usage limit
# reached · limit resets 8:30pm", or the older "Claude usage limit reached. Your limit will reset at 8pm"), and a walled
# pane is never idle for sweep-remote-compact (oracle dt766 r1 #1)
FOOT_WALL = re.compile(r"usage limit|limit reached|Continuing automatically", re.I)
SPIN_ACTIVE = re.compile(r"^\s*[·✢✳✶✻✽*●]\s+[A-Za-z][A-Za-z'’-]*…(\s*\(.*)?\s*$")
# a completion is a PAST-TENSE word, then "for <digit>": "✻ Worked for 3m 2s", "✻ Sautéed for 1m" (xreview 501 r1 #3:
# "● Searching for 3 matches" is transcript text, and reading it as done hid the live spinner above it)
SPIN_DONE = re.compile(r"^\s*[·✢✳✶✻✽*●]\s+[^\W\d_][^\W\d_'’-]*ed for \d")


def busy(text):
    """→ busy | idle | unknown | none: is a turn running in this pane (see --busy above)."""
    raws = text.split("\n")
    wholes = [split_line_plain(r) for r in raws]
    box = box_index(wholes, raws)          # raws too: a sent echo is never the box (dreamteam#502)
    if box is None:
        box = hint_box(raws, wholes)
    if box is None:
        return "none"
    rules = [i for i, w in enumerate(wholes) if RULE.match(w)]
    top = max((r for r in rules if r < box), default=box)
    bottom = min((r for r in rules if r > box), default=box)
    if any(INTERRUPT.search(w) for w in wholes[bottom + 1:]):
        return "busy"
    foot = wholes[bottom + 1:]           # a wall's "esc to cancel" under the frame is no idle either
    if any(FOOT_WALL.search(w) for w in foot):
        return "unknown"                 # a walled pane is never idle, on any path below (oracle dt766 r2 #1: a
                                         # completion above the frame, or a short screen, returned idle first)
    mode_idle = any(MODE_LINE.match(w) for w in foot) and not any(ESC_TO.search(w) for w in foot)
    seen = 0
    for w in reversed(wholes[:top]):
        if not w.strip():
            continue
        seen += 1
        if seen > 8:                     # a spinner may sit above the window, and nothing in it shows the pane idle
            return "idle" if mode_idle else "unknown"   # (xreview 501 r1 #2): never idle without a sign; the
                                                        # mode line without "esc to" is one (e059705e)
        if SPIN_DONE.match(w):
            return "idle"
        if SPIN_ACTIVE.match(w):
            return "busy"
    return "idle"                        # every line above the frame was read: no spinner on screen


BG_TASKS = re.compile(r"\b(\d+) (shells?|background (?:tasks?|shells?|agents?))\b", re.I)


def tasks(text):
    """→ "3 shells" | "2 background tasks" | "": the background work the status line under the input frame reports (Sen 12-23 20:0x:
    a lane waiting on its own shells is not stalled). Only the lines BELOW the last frame count, so conversation text, the typed
    box and a pane with no frame never match."""
    raws = text.split("\n")
    wholes = [split_line_plain(r) for r in raws]
    box = box_index(wholes, raws)          # raws too: a sent echo is never the box (dreamteam#502)
    if box is None:
        box = hint_box(raws, wholes)
    if box is None:
        return ""
    bottom = min((i for i, w in enumerate(wholes) if RULE.match(w) and i > box), default=None)
    if bottom is None:
        return ""
    for w in wholes[bottom + 1:]:
        m = BG_TASKS.search(w)
        if m:
            return f"{m.group(1)} {m.group(2).lower()}"
    return ""


def split_line_plain(raw):
    return CSI.sub("", OTHER_ESC.sub("", raw))


def main(argv):
    mode = argv[1] if len(argv) > 1 else ""
    if mode not in ("", "--typed", "--ghost", "--state", "--busy", "--tasks"):
        print("usage: pane_plain.py [--typed | --ghost | --state | --busy | --tasks] < capture-pane -p -e output", file=sys.stderr)
        return 22
    data = sys.stdin.buffer.read().decode("utf-8", "surrogateescape")
    try:
        lines, typed, ghost, state = process(data)
        if mode == "--busy":
            state = busy(data)
        elif mode == "--tasks":
            state = tasks(data)
    except Exception:                                  # show more, never less
        sys.stdout.buffer.write(split_line_plain(data).encode("utf-8", "surrogateescape"))
        return 0
    if mode == "--typed":
        text = typed
    elif mode == "--ghost":
        text = ghost
    elif mode in ("--state", "--busy", "--tasks"):
        text = state
    else:
        text = "\n".join(lines)
    sys.stdout.buffer.write(text.encode("utf-8", "surrogateescape"))
    if text and mode:
        sys.stdout.buffer.write(b"\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
