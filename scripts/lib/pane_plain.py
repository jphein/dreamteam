#!/usr/bin/env python3
"""dreamteam — read a tmux pane the way a person sees it: a FAINT prompt line is not typed text.

    tmux capture-pane -p -e -t <pane> | pane_plain.py            the pane as plain text, input box cleaned
    tmux capture-pane -p -e -t <pane> | pane_plain.py --typed    what is really typed in the input box (or nothing)
    tmux capture-pane -p -e -t <pane> | pane_plain.py --ghost    the faint suggestion in the input box (or nothing)
    tmux capture-pane -p -e -t <pane> | pane_plain.py --state    typed | queued | ghost | empty | none (one word)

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
`none`. On the box line every character rendered faint is dropped; faint text on any OTHER line, a prompt-looking
one included, is kept (dim hints, footers and transcript echoes are real output). Attributes are read per line
(tmux re-emits them at each line start): SGR 2 turns faint on; SGR 0, an empty SGR and SGR 22 turn it off; the
operands of an extended colour (38/48/58 with 5;n or 2;r;g;b, colons or semicolons) are operands, never attributes.
Everything else is only stripped. The capture MUST be taken with `-e`: without escape codes nothing here can tell
typed from suggested, and the text passes through unchanged.

--state: `typed` (typed and not sent), `queued` (the queued hint "Press up to edit queued messages" stands IN ITS
PLACE: as the box's own text, under the box inside the frame, or on the first line under the frame; input waits
behind the turn, and on an idle lane the lane is walled, L318), `ghost` (only a faint suggestion), `empty`, `none`
(no input box on screen). Typed text that merely contains the hint's words is typed text.

Never hides typed text by mistake: bytes that are not valid UTF-8 are kept, and if anything in here raises, the
input is printed with its escape codes stripped and nothing removed (exit 0): a reader then sees MORE, not less.
"""
import re
import sys

CSI = re.compile(r"(\x1b\[[0-9;:?]*[ -/]*[@-~])")
SGR = re.compile(r"^\x1b\[([0-9;:]*)m$")
OTHER_ESC = re.compile(r"\x1b(?:\][^\x07\x1b]*(?:\x07|\x1b\\)|[@-Z\\-_])")
BORDER = "│┃|╎┆┊ \t"
RULE = re.compile(r"^\s*[╭╰]?─{3,}")                  # a frame rule above or below the input box
QUEUED = re.compile(r"^[❯↑]?\s*press up to edit queued messages?\b", re.I)   # Claude Code's hint: input waits


def faint_params(params):
    """Walk one SGR's parameters: → the faint state changes, in order, with the operands of an extended colour
    (38/48/58 followed by 5;n or 2;r;g;b, a colour-space id allowed before r) consumed as operands."""
    out, i = [], 0
    while i < len(params):
        p = params[i]
        if p in ("38", "48", "58"):
            kind = params[i + 1] if i + 1 < len(params) else ""
            if kind == "5":
                i += 3
            elif kind == "2":                          # 2;r;g;b, or 2::r:g:b with an empty colour-space id
                i += 6 if i + 2 < len(params) and params[i + 2] == "" else 5
            else:
                i += 2
            continue
        if p in ("", "0", "22"):
            out.append(False)
        elif p == "2":
            out.append(True)
        i += 1
    return out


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
                params = re.split("[;:]", m.group(1)) if m.group(1) else ["0"]
                for state in faint_params(params):
                    dim = state
            continue                                   # any other control sequence: dropped
        (faint if dim else normal).append(tok)
    return "".join(normal), "".join(faint)


def is_prompt(plain):
    return plain.lstrip(BORDER).startswith("❯")


def is_hint(plain):
    return bool(QUEUED.match(plain.strip(BORDER)))


def box_index(wholes):
    """Index of the input box among the plain lines: the last prompt line inside the last frame, a frame being two
    rules with no rule between them that enclose a prompt line other than the queued hint. None without a frame."""
    rules = [i for i, w in enumerate(wholes) if RULE.match(w)]
    for top, bottom in reversed(list(zip(rules, rules[1:]))):
        inside = [i for i in range(top + 1, bottom) if is_prompt(wholes[i]) and not is_hint(wholes[i])]
        if inside:
            return inside[-1]
    for top, bottom in reversed(list(zip(rules, rules[1:]))):   # a frame holding only the hint: the box is the hint
        inside = [i for i in range(top + 1, bottom) if is_prompt(wholes[i])]
        if inside:
            return inside[-1]
    return None


def queued_here(wholes, box):
    """The hint in its place: the box's own text, a line under the box inside the frame, or the first line under
    the frame's bottom rule."""
    if is_hint(wholes[box]):
        return True
    for i in range(box + 1, len(wholes)):
        if RULE.match(wholes[i]):
            nxt = i + 1
            return nxt < len(wholes) and is_hint(wholes[nxt])
        if is_hint(wholes[i]):
            return True
    return False


def process(text):
    """→ (lines as plain text with the box's faint text dropped, typed text of the input box, its faint text, state)."""
    raws = text.split("\n")
    wholes = [split_line_plain(r) for r in raws]
    box = box_index(wholes)
    out, typed, ghost = list(wholes), "", ""
    if box is not None:
        normal, faint = split_line(raws[box])
        out[box] = normal.rstrip()
        body = normal.lstrip(BORDER)
        typed = body[1:].strip(BORDER) if body.startswith("❯") else body.strip()
        ghost = faint.strip()
    if box is None:
        state = "none"
    elif queued_here(wholes, box):                     # input waits behind the turn (L318); the hint is not typed
        state, typed = "queued", ("" if is_hint(wholes[box]) else typed)
    else:
        state = "typed" if typed else "ghost" if ghost else "empty"
    return out, typed, ghost, state


def split_line_plain(raw):
    return CSI.sub("", OTHER_ESC.sub("", raw))


def main(argv):
    mode = argv[1] if len(argv) > 1 else ""
    if mode not in ("", "--typed", "--ghost", "--state"):
        print("usage: pane_plain.py [--typed | --ghost | --state] < capture-pane -p -e output", file=sys.stderr)
        return 22
    data = sys.stdin.buffer.read().decode("utf-8", "surrogateescape")
    try:
        lines, typed, ghost, state = process(data)
    except Exception:                                  # show more, never less
        sys.stdout.buffer.write(split_line_plain(data).encode("utf-8", "surrogateescape"))
        return 0
    if mode == "--typed":
        text = typed
    elif mode == "--ghost":
        text = ghost
    elif mode == "--state":
        text = state
    else:
        text = "\n".join(lines)
    sys.stdout.buffer.write(text.encode("utf-8", "surrogateescape"))
    if text and mode:
        sys.stdout.buffer.write(b"\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
