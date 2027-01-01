#!/usr/bin/env python3
"""dreamteam — STAMP GUARD, the decision half (scripts/stamp-guard.sh is the PreToolUse(Bash|Read) entry).

The speed bump in front of the lead's signed stamp (Sen 2026-12-15 12:03; TOOLING-FRICTION rows 476 and 571). Every
lane posts to GitHub as the same user, and lanes posted the lead's stamp shape "xreview: MERGE · <model> · rounds N ·
<sha>" by accident five times. scripts/lead-stamp now signs the stamp, and the infra-PR gate counts only a signed one;
this hook stops the accident before it is posted.

WHAT IT BLOCKS (exit 2, one line naming the allowed form):
  (A) anyone posting a GitHub comment (gh [-R o/r] api …/comments, gh pr|issue comment, gh pr review; the same through
      scripts/gh-paced.sh, the write pacer, run directly or by a shell: Flow 9358f391) whose body has a line in the stamp
      shape ("xreview: <OUTCOME>" at a line start), starting "Lead ruling (Sen", or starting "sen-stamp:" (the line
      scripts/pr-merge.sh counts, now signed: only lead-stamp --sen-stamp posts it). Lines are read
      through lead-stamp's own Markdown reader (_plain), so "**xreview:** MERGE" and "xreview: **MERGE**" are the
      shape too. The body is read from: inline -f/-F body=…, --body/-b, the command text itself (a heredoc), and every
      file named by body=@…, --body-file/-F (pr/issue comment) or --input (api), quoted names with spaces included,
      relative names against the call's cwd, read whole. A body from stdin (body=@-, --body-file -) cannot be read
      before the post: blocked, with the allowed form. A named file that does not exist yet (written earlier in the
      same command) is not read; the command text, which holds a heredoc, still is, and stderr says the file was not.
      Checked for every comment post, the lead's included, even in a command that also runs the signer.
  (B) a session that is NOT the lead EXECUTING scripts/lead-stamp (the command word of a pipeline element, also inside
      bash -c / sh -c / eval / $( ) / backticks, through env, sudo, nice, ionice, timeout, command, exec and python3),
      or touching the key: ~/.config/lead-stamp/ or the configured $LEAD_STAMP_KEY in a Bash command or a Read, paths
      resolved against the call's cwd and through symlinks. A mention of scripts/lead-stamp in text is not execution.
THE LEAD is decided by its record, never a name: lead-stamp's is_lead(<the payload's session id>); a given session id
that is not the record's is final, whatever the pane.

A SPEED BUMP, NOT A BOUNDARY: it reads command text and named files. Every session runs as the same user with sudo; a
lane that sets out to forge can. Its job is the accidents, and the signature's job is the evidence.
Bypass for a deliberate post: lead the command with STAMP_GUARD_OK=1. One line per bypass in $DREAMTEAM_STAMPGUARD_LOG
(default ~/.claude/state/dreamteam/stamp-guard.log).
FAILS CLOSED where (B) is concerned: a payload that cannot be read, or a lead check that cannot run, is "not the lead"
for any call that names the signer or the key. Otherwise a malformed payload passes.
Mode: config `stampguard.mode` = warn (ships first: logs "WOULD-BLOCK" and lets the call run) | enforce | off (the kill
switch, logged like a bypass). A missing config or any other value enforces.
Exit: 0 pass · 2 block.
"""
from __future__ import annotations

import fnmatch
import importlib.machinery
import importlib.util
import json
import os
import re
import shlex
import shutil
import stat
import sys
import time

ROOT = os.environ.get("CLAUDE_PLUGIN_ROOT") or os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CFG = os.environ.get("DREAMTEAM_CONFIG") or os.path.join(ROOT, "config.json")
LOG = os.environ.get("DREAMTEAM_STAMPGUARD_LOG") or os.path.expanduser("~/.claude/state/dreamteam/stamp-guard.log")
OUTCOMES = r"(?:MERGE|DO-NOT-MERGE|MERGE-AFTER-FIXES|NO-GO|GO|BLOCK|APPROVED?|CLEAN|HOLD)"
STAMP = re.compile(r"^(?i:x-?review)\s*:\s*" + OUTCOMES + r"(?![A-Za-z-])")
RULING = re.compile(r"^Lead ruling \(Sen")
SENSTAMP = re.compile(r"^(?i:sen-?stamp)\s*:")   # the line scripts/pr-merge.sh counts (Flow 9358f391, dt#835 r1 N2)
PACERS = {"gh-paced.sh", "gh-paced"}            # gh with paced writes: the same posts (dt#835 r1 N1)
WRAPPERS = {"env", "sudo", "nice", "ionice", "timeout", "command", "exec", "nohup", "stdbuf", "time"}
INTERPRETERS = re.compile(r"^(?:python[0-9.]*|bash|sh|dash|zsh)$")
SEPARATORS = {";", "&&", "||", "|", "&", "(", ")", "\n", "|&", ";;"}
MAX_BODY = 4 << 20
ALLOWED_A = ("The lead posts it with scripts/lead-stamp <owner/repo#N> (or --ruling <id> --text-file <f>, or --sen-stamp "
             "--mail <lane@host> for the signed sen-stamp); a lane posts "
             "'xreview log (lane <name>) round N (head <sha>)' with the VERDICT line verbatim")
ALLOWED_B = ("scripts/lead-stamp and its key are the lead's (by lead.session); a lane posts its round as "
             "'xreview log (lane <name>) round N (head <sha>)' with the VERDICT line verbatim")


class _LeadStamp:
    """scripts/lead-stamp as a module, loaded on first use (a Read of an ordinary file never needs it)."""
    mod = None

    def __getattr__(self, name):
        if _LeadStamp.mod is None:
            import sys as _nobc; _nobc.dont_write_bytecode = True; loader = importlib.machinery.SourceFileLoader("lead_stamp", os.path.join(ROOT, "scripts", "lead-stamp"))
            spec = importlib.util.spec_from_loader("lead_stamp", loader)
            mod = importlib.util.module_from_spec(spec)
            loader.exec_module(mod)
            _LeadStamp.mod = mod
        return getattr(_LeadStamp.mod, name)


LS = _LeadStamp()


# ── reading a body ──────────────────────────────────────────────────────────────────────────────────────────────────

def shaped(text: str) -> bool:
    for line in text.replace("\\n", "\n").splitlines():
        p = LS._plain(line)
        if STAMP.match(p) or RULING.match(p) or SENSTAMP.match(p):
            return True
    return False


def _resolve(path: str, cwd: str) -> str:
    path = os.path.expanduser(path)
    if not os.path.isabs(path) and cwd:
        path = os.path.join(cwd, path)
    return os.path.realpath(path)


HEREDOC = re.compile(r"<<-?[ \t]*(['\"]?)([A-Za-z_][A-Za-z0-9_]*)\1")
SHELLS = re.compile(r"^(?:bash|sh|dash|zsh|ksh)$")
PYTHON = re.compile(r"^python[0-9.]*$")
SHELL_C = re.compile(r"^-[A-Za-z]*c[A-Za-z]*$")          # -c, -lc, -ec, -xec …: the next operand is a command string
KEYWORDS = {"if", "then", "else", "elif", "do", "while", "until", "!", "{", "}", "time", "fi", "done", "esac"}
# syntax this parser does not model (case arms, loops' word lists, functions) and programs that run another program
# from their arguments: inside these, ANY word that names the signer counts as running it (xreview dt#430 r2 #5)
OPAQUE = {"case", "for", "select", "function", "coproc", "xargs", "find", "parallel", "watch", "flock", "su",
          "runuser", "setsid", "unshare", "chroot", "systemd-run", "script", "busybox"}
FIND_EXEC = {"-exec", "-execdir", "-ok", "-okdir"}


def heredoc_ops(line: str) -> list[tuple[bool, str]]:
    """(quoted, delimiter) of each here-document OPERATOR on LINE: a << outside quotes and comments, not <<<
    (xreview dt#430 r3 #3: a quoted '<<EOF' is text). A delimiter with any quote or backslash in it (<<'EOF', <<"EOF",
    <<\\EOF, <<E"O"F) is quoted, and its body is literal; the delimiter is the word with those removed (r3 #4)."""
    out, i, n, sq, dq = [], 0, len(line), False, False
    while i < n:
        c = line[i]
        if sq:
            sq = c != "'"
        elif c == "\\":
            i += 1
        elif c == "'" and not dq:
            sq = True
        elif c == '"':
            dq = not dq
        elif not dq and c == "#" and (i == 0 or line[i - 1] in " \t;&|()"):
            break
        elif not dq and line.startswith("<<", i) and not line.startswith("<<<", i) and (i == 0 or line[i - 1] != "<"):
            j = i + 2 + (line[i + 2:i + 3] == "-")
            while j < n and line[j] in " \t":
                j += 1
            k, q, wsq, wdq = j, False, False, False
            while k < n and (wsq or wdq or line[k] not in " \t;&|<>()"):
                ch = line[k]
                if wsq:
                    wsq = ch != "'"
                elif ch == "\\":
                    q, k = True, k + 1
                elif ch == "'" and not wdq:
                    q = wsq = True
                elif ch == '"':
                    q, wdq = True, not wdq
                k += 1
            word = line[j:k]
            if word:
                out.append((q, unquote_word(word)))
            i = k
            continue
        i += 1
    return out


def unquote_word(word: str) -> str:
    """WORD with quote removal as bash does it (xreview dt#430 r4 #2): inside '…' every character is literal,
    backslashes included; inside "…" a backslash escapes only $ ` " \\; outside, a backslash escapes the next
    character."""
    out, i, n, sq, dq = [], 0, len(word), False, False
    while i < n:
        c = word[i]
        if sq:
            if c == "'":
                sq = False
            else:
                out.append(c)
        elif c == "'" and not dq:
            sq = True
        elif c == '"':
            dq = not dq
        elif c == "\\" and i + 1 < n:
            nxt = word[i + 1]
            if dq and nxt not in '$`"\\':
                out.append(c)
            else:
                out.append(nxt)
                i += 1
        else:
            out.append(c)
        i += 1
    return "".join(out)


def split_heredocs(cmd: str) -> tuple[str, list[str]]:
    """(CMD without here-document bodies, the bodies of the UNQUOTED ones). A quoted delimiter (<<'EOF') makes the
    body literal data; an unquoted one still expands $( ) and backticks, so its body is scanned for those
    (xreview dt#430 r2 #4). shaped() reads the whole text either way."""
    out, expanding, lines, i = [], [], cmd.split("\n"), 0
    while i < len(lines):
        out.append(lines[i])
        docs = heredoc_ops(lines[i])
        i += 1
        for quote, end in docs:
            body = []
            while i < len(lines) and lines[i].strip() != end:
                body.append(lines[i])
                i += 1
            i += 1
            if not quote:
                expanding.append("\n".join(body))
    return "\n".join(out), expanding


def heredoc_spans(cmd: str) -> list[tuple[int, int]]:
    """(start, end) character offsets of every here-document body in CMD, quoted or not."""
    spans, lines, i, pos = [], cmd.split("\n"), 0, 0
    offs = []
    for line in lines:
        offs.append(pos)
        pos += len(line) + 1
    while i < len(lines):
        docs = heredoc_ops(lines[i])
        i += 1
        for _quote, end in docs:
            start = offs[i] if i < len(offs) else pos
            while i < len(lines) and lines[i].strip() != end:
                i += 1
            spans.append((start, offs[i] if i < len(offs) else pos))
            i += 1
    return spans


def strip_comments(cmd: str) -> str:
    """CMD without shell comments: a # that starts a word, outside quotes, to the end of its line. shlex's own
    commenters would cut 'o/r#7' mid-word, which bash never does."""
    out, i, n, sq, dq = [], 0, len(cmd), False, False
    while i < n:
        c = cmd[i]
        if sq:
            sq = c != "'"
        elif c == "\\":
            out.append(cmd[i:i + 2])
            i += 2
            continue
        elif c == "'" and not dq:
            sq = True
        elif c == '"':
            dq = not dq
        elif c == "#" and not dq and (i == 0 or cmd[i - 1] in " \t\n;&|()"):
            j = cmd.find("\n", i)
            i = n if j < 0 else j
            continue
        out.append(c)
        i += 1
    return "".join(out)


def _tokens(cmd: str) -> list[str] | None:
    try:
        lex = shlex.shlex(strip_comments(cmd), posix=True, punctuation_chars=";&|\n<>")
        lex.whitespace = " \t\r"
        lex.whitespace_split = True
        lex.commenters = ""
        return list(lex)
    except ValueError:
        return None


def _close(text: str, i: int) -> int:
    """Index of the ) that closes a $( whose body starts at I (quote- and escape-aware), or len(text)."""
    depth, sq, dq, n = 1, False, False, len(text)
    while i < n:
        c = text[i]
        if sq:
            sq = c != "'"
        elif c == "\\":
            i += 1
        elif c == "'" and not dq:
            sq = True
        elif c == '"':
            dq = not dq
        elif not dq and c == "(":
            depth += 1
        elif not dq and c == ")":
            depth -= 1
            if not depth:
                return i
        i += 1
    return n


def substitutions(text: str, doc: bool = False) -> list[str]:
    """The text of every $( … ) and ` … ` the shell would EXPAND in TEXT: not inside single quotes, not escaped, not in
    a comment (xreview dt#430 r2 #3). Inside double quotes they expand. DOC: an unquoted here-document body, where
    quotes are literal and only escapes stop an expansion. Nested ones are found by the caller's recursion."""
    out, i, n, sq, dq = [], 0, len(text), False, False
    while i < n:
        c = text[i]
        if sq:
            sq = c != "'"
            i += 1
        elif c == "\\":
            i += 2
        elif not doc and c == "'" and not dq:
            sq, i = True, i + 1
        elif not doc and c == '"':
            dq, i = not dq, i + 1
        elif not doc and not dq and c == "#" and (i == 0 or text[i - 1] in " \t\n;&|()"):
            j = text.find("\n", i)
            i = n if j < 0 else j
        elif text.startswith("$((", i):
            i += 3                                   # arithmetic, not a command
        elif text.startswith("$(", i):
            j = _close(text, i + 2)
            out.append(text[i + 2:j])
            i = j + 1
        elif c == "`":
            j = i + 1
            while j < n and text[j] != "`":
                j += 2 if text[j] == "\\" else 1
            out.append(text[i + 1:j])
            i = j + 1
        else:
            i += 1
    return out


def live_text(cmd: str) -> str:
    """CMD with single-quoted text, escaped characters and quoted here-document bodies removed: where a $ or a backtick
    in CMD is still live (xreview #470 r1 #5: shlex drops the quotes, so '$5' and "$5" look alike in a token)."""
    body, docs = split_heredocs(cmd)
    out, i, n, sq, dq = [], 0, len(body), False, False
    while i < n:
        c = body[i]
        if sq:
            sq = c != "'"
        elif c == "\\":
            i += 2
            continue
        elif c == "'" and not dq:
            sq = True
        elif c == '"':
            dq = not dq
        else:
            out.append(c)
        i += 1
    return "".join(out) + "\n" + "\n".join(docs)


def qwords(cmd: str) -> dict[str, tuple[bool, bool]]:
    """Each shell word of CMD (quotes removed) → (a glob/brace character in it is live, a $ or backtick in it is live).
    bash never globs or brace-expands inside quotes, and expands nothing inside single quotes, so a quoted prose
    argument with {…}, * or $ is text (replay 2026-12-15: an xreview question naming '.config' and a '{' was blocked as
    a brace expansion near the key; an ssh argument in single quotes as an expansion). $( … ) is split out as words of
    its own. A word seen twice with different quoting is live if either is."""
    body, _ = split_heredocs(strip_comments(cmd))
    out: dict[str, tuple[bool, bool]] = {}
    cur: list[str] = []
    g = d = False
    i, n, sq, dq = 0, len(body), False, False

    def flush():
        nonlocal g, d
        if cur:
            w = "".join(cur)
            og, od = out.get(w, (False, False))
            out[w] = (og or g, od or d)
        cur.clear()
        g = d = False
    while i < n:
        c = body[i]
        if sq:
            if c == "'":
                sq = False
            else:
                cur.append(c)
        elif c == "\\" and i + 1 < n and (not dq or body[i + 1] in '$`"\\\n'):
            cur.append(body[i + 1])
            i += 1
        elif dq and c == '"':
            dq = False
        elif c in "$`":
            cur.append(c)
            d = True
        elif dq:
            cur.append(c)
        elif c == "'":
            sq = True
        elif c == '"':
            dq = True
        elif c in " \t\n;&|()<>":
            flush()
        else:
            cur.append(c)
            g = g or c in "*?[{"
        i += 1
    flush()
    for sub in substitutions(body):
        for w, (sg, sd) in qwords(sub).items():
            og, od = out.get(w, (False, False))
            out[w] = (og or sg, od or sd)
    return out


_CTX: dict = {"src": {}, "cwds": []}   # per-decision: assignment sources and run directories (set by decide)


def code_text(cmd: str) -> str:
    """The text bash runs as code: bare_text(CMD), plus every string a shell -c or eval runs (bare in turn), plus the
    whole text when a shell reads its script from a here-document. Prose, quoted arguments and data here-documents are
    left out (replay 2026-12-15: a later `bash tests/x.sh` must not turn a Python here-document into code)."""
    toks = _tokens(cmd) or []
    out = [bare_text(cmd)]
    for i, t in enumerate(toks):
        base = os.path.basename(t)
        if SHELLS.match(base):
            j = next((k for k in range(i + 1, len(toks)) if SHELL_C.match(toks[k])), None)
            if j is not None and j + 1 < len(toks) and not set(toks[j + 1]) <= set(";&|\n"):
                out.append(code_text(toks[j + 1]) if len(toks[j + 1]) < 65536 else toks[j + 1])
            elif any(toks[k] in ("<<", "<<-") or toks[k].startswith("<<") for k in range(i + 1, min(i + 4, len(toks)))):
                out.append(cmd)
        elif t == "eval":
            rest = []
            for u in toks[i + 1:]:
                if u and set(u) <= set(";&|\n"):
                    break
                rest.append(u)
            out.append(" ".join(rest))
    return "\n".join(out)


def bare_text(cmd: str) -> str:
    """CMD as structure only: no comments, no here-document bodies, no quoted text at all. A function definition, a
    process substitution or a post-shaped word inside quotes or a here-document is data (replay 2026-12-15: Python in a
    quoted here-document and a grep pattern naming 'function getCurrency' were read as shell functions)."""
    body, _ = split_heredocs(strip_comments(cmd))
    out, i, n, sq, dq = [], 0, len(body), False, False
    while i < n:
        c = body[i]
        if sq:
            sq = c != "'"
        elif c == "\\":
            i += 2
            continue
        elif c == "'" and not dq:
            sq = True
            out.append(" ")
        elif c == '"':
            dq = not dq
            out.append(" ")
        elif not dq:
            out.append(c)
        i += 1
    return "".join(out)


REFS = re.compile(r"\$\{[^}]*\}?|\$[A-Za-z_][A-Za-z0-9_]*|\$[0-9@*#?$!-]|\$\(|`")


def live_refs(t: str, live: str) -> list[str]:
    """The expansions in token T that are live somewhere in the command (LIVE from live_text): [] means every $ and
    backtick in T is literal text. Conservative: a reference live anywhere counts as live here."""
    return [r for r in REFS.findall(t) if r in live]


def _word(w: str) -> str:
    """A command word as the shell would run it: a subshell's or a group's brackets are not part of the name."""
    return w.lstrip("({").rstrip(")}")


def segments(cmd: str, depth: int = 0) -> list[list[str]] | None:
    """The simple commands of CMD, each starting at its command word: assignments, keywords (if/then/do/!/{ …) and
    wrappers (env, sudo, nice, timeout, xargs …) stripped; shell -c strings (any -…c… flag), eval, $( ), backticks and
    unquoted here-documents split in turn. None when the text cannot be tokenised (unbalanced quotes)."""
    cmd, docs = split_heredocs(cmd)
    toks = _tokens(cmd)
    if toks is None:
        return None
    extra = []
    if depth < 4:
        subs = substitutions(cmd) + [s for d in docs for s in substitutions(d, doc=True)]
        for sub in subs:
            inner = segments(sub, depth + 1)
            if inner is None:
                return None
            extra.extend(inner)
    out, cur = [], []
    for t in toks + [";"]:
        if t and set(t) <= set(";&|\n"):
            if cur:
                out.append(cur)
            cur = []
        else:
            cur.append(t)
    done = []
    for seg in out:
        i = 0
        while i < len(seg):
            w = _word(seg[i])
            if re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", w) or w in KEYWORDS or w == "":
                i += 1
            elif w and set(w) <= set("<>&"):          # a leading redirection and its target (dt#430 r4 #3)
                i += 2
            elif w.isdigit() and i + 1 < len(seg) and seg[i + 1] and set(seg[i + 1]) <= set("<>&"):
                i += 3                                  # 2> file
            elif os.path.basename(w) in WRAPPERS:
                i += 1
                while i < len(seg) and (seg[i].startswith("-") or re.fullmatch(r"[0-9.]+[smhd]?", seg[i])
                                        or re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", seg[i])):
                    i += 1 + (seg[i] in ("-n", "-c", "-u", "-s", "-k", "-g", "-C", "-I", "-L", "-P", "-d"))
            else:
                break
        seg = [_word(seg[i])] + seg[i + 1:] if i < len(seg) else []
        if not seg:
            continue
        base = os.path.basename(seg[0])
        if base in ("source", ".") and len(seg) > 1:   # source FILE runs FILE (oracle eb161bd7)
            done.append([_word(seg[1])] + seg[2:])
        if depth < 4 and (SHELLS.match(base) or base == "eval"):
            if base == "eval":
                inner = segments(" ".join(seg[1:]), depth + 1)
            else:
                j = next((k for k, a in enumerate(seg[1:], 1) if SHELL_C.match(a)), None)
                if j is not None:   # bash -lc 'cmd': the first operand after the flag is the command string
                    k = next((m for m in range(j + 1, len(seg)) if not seg[m].startswith("-")), None)
                    inner = segments(seg[k], depth + 1) if k is not None else []
                else:               # bash script …: the script is the command word
                    rest = [a for a in seg[1:] if not a.startswith("-")]
                    inner = [rest] if rest else []
            if inner is None:
                return None
            done.extend(inner)
        elif PYTHON.match(base):
            if "-c" in seg[1:]:     # Python source: a word naming the signer in it is taken as running it
                if any("lead-stamp" in a for a in seg[1:]):
                    done.append(["lead-stamp"])
            else:
                rest = [a for a in seg[1:] if not a.startswith("-")]
                if rest:
                    done.append(rest)
        elif base == "find":
            # find runs a command only after -exec/-execdir/-ok/-okdir, up to ; or + (xreview #470 r1 #5: `find -name
            # lead-stamp` only searches); that command is a segment of its own
            k = next((j for j, a in enumerate(seg) if a in FIND_EXEC), None)
            while k is not None:
                end = next((j for j in range(k + 1, len(seg)) if seg[j] in (";", "\\;", "+")), len(seg))
                if k + 1 < end:
                    done.append([_word(seg[k + 1])] + seg[k + 2:end])
                k = next((j for j in range(end, len(seg)) if seg[j] in FIND_EXEC), None)
        elif base in OPAQUE and any(os.path.basename(_word(a)) == "lead-stamp" for a in seg[1:]):
            done.append(["lead-stamp"])
        done.append(seg)
    return done + extra


def _dir_links_signer(d: str) -> bool:
    """Directory D holds an entry that resolves to a lead-stamp (looked at up to 512 entries; more fails closed)."""
    try:
        with os.scandir(d) as it:
            for n, e in enumerate(it):
                if n >= 512:
                    return True
                if os.path.basename(os.path.realpath(e.path)) == "lead-stamp":
                    return True
    except OSError:
        return False
    return False


def _loop_words(cmd: str, assigned: dict) -> dict[str, list[str] | None]:
    """for NAME in w1 w2 …: NAME's words with literal assignments expanded and globs kept as globs, or None when a
    word stays unknown (a substitution, an unset expansion). Unlike _loops, no cap and globs allowed."""
    out: dict[str, list[str] | None] = {}
    toks = _tokens(split_heredocs(cmd)[0]) or []
    for i, t in enumerate(toks):
        if t != "for" or i + 2 >= len(toks) or toks[i + 2] != "in":
            continue
        name, vals = toks[i + 1], []
        if not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", name):
            continue
        for w in toks[i + 3:]:
            if w in ("do", ";", "\n") or (w and set(w) <= set(";&|\n")):
                break
            e = expand(w, assigned) if "$" in w or "`" in w else w
            if e is None or "{" in e:
                vals = None
                break
            vals.append(os.path.expanduser(e) if e.startswith("~") else e)
        # a name reused by two loops may take any value of either
        out[name] = None if vals is None or (name in out and out[name] is None) else out.get(name, []) + vals
    return out


def loop_cmd_word(segs: list[list[str]], assigned: dict, loops: dict, cmd: str = "", cwds: list[str] | None = None) -> str:
    """Why a segment's command word, built from a for-loop variable, may be the signer (`for f in a1 … a64 ./tools/sa;
    do "$f"; done`, xreview #470 r3 #3), or ''. Each value is resolved: literal words, and globs expanded in each cwd
    (`for t in tests/*.sh; do bash "$t"` is a lane's commonest loop: replay r5); a value that is the signer blocks, and
    so does a value the guard cannot know (a substitution, an unset expansion, a glob too wide, over 4096 words)."""
    words = None
    for s in segs:
        w = s[0] if s else ""
        if "$" not in w:
            continue
        names = list(dict.fromkeys(n for n in re.findall(r"\$\{?([A-Za-z_][A-Za-z0-9_]*)", w) if n in loops))
        if not names or expand_all(os.path.expanduser(w) if w.startswith("~") else w, assigned, loops) is not None:
            continue   # not from a loop, or a short literal loop that runs_signer already resolved
        rest = re.sub(r"\$\{(?:" + "|".join(names) + r")\}|\$(?:" + "|".join(names) + r")(?![A-Za-z0-9_])", "x", w)
        if "$" in rest and expand(rest, assigned) is None:
            continue   # another part is unknown without any loop ($T from mktemp): not this rule's question
        if words is None:
            words = _loop_words(cmd, assigned)
        unknown = f"a command word built from a loop variable the guard cannot resolve ({w[:40]!r})"
        vals: dict[str, list[str]] = {}
        for n in names:
            if words.get(n) is None:
                return unknown
            got: list[str] = []
            for v in words[n]:
                if not WILD.search(v):
                    got.append(v)
                    continue
                for c in (cwds or [os.getcwd()]):
                    hits = _bounded_glob(v if os.path.isabs(v) else os.path.join(c, v))
                    if hits is None:
                        return unknown
                    got += hits
                if len(got) > 4096:
                    return unknown
            vals[n] = got
        outs = [w]
        for n in names:
            outs = [re.sub(r"\$\{" + n + r"\}|\$" + n + r"(?![A-Za-z0-9_])", lambda _m, v=v: v, o)
                    for o in outs for v in vals[n]]
            if len(outs) > 4096:
                return unknown
        for o in outs:
            e = expand(o, assigned) if "$" in o else o
            if e is None:
                return unknown
            if runs_signer([[e]], cwds, assigned):
                return f"a command word built from a loop variable ({w[:40]!r}) takes a value that is the signer"
    return ""


def runs_signer(segs: list[list[str]], cwds: list[str] | None = None, assigned: dict | None = None) -> bool:
    """A segment's command word is the signer by name, or resolves to it: a path (./x, bin/x) or a PATH lookup whose
    realpath is a lead-stamp (a symlink made earlier: xreview #470 r1 #1)."""
    for s in segs:
        if not s:
            continue
        w = s[0]
        if os.path.basename(w) == "lead-stamp":
            return True
        if not w or w in KEYWORDS or re.search(r"[`*?\[]", w):
            continue
        words = [w]
        if "$" in w:   # tools/$f in a loop: each value (xreview #470 r2 #4)
            es = expand_all(os.path.expanduser(w) if w.startswith("~") else w, assigned or {}, _CTX.get("loops") or {})
            if es is None:
                # unknown: fail closed only when the literal directory before the $ holds a link to the signer
                head = w.split("$", 1)[0]
                if "/" in head:
                    d = os.path.expanduser(head.rsplit("/", 1)[0] or "/")
                    if any(_dir_links_signer(os.path.join(c, d)) for c in (cwds or [""])):
                        return True
                continue
            words = es
        for w in words:
            if os.path.basename(w) == "lead-stamp":
                return True
            cands = ([os.path.join(c, w) for c in (cwds or [""])] if "/" in w and not os.path.isabs(os.path.expanduser(w))
                     else [os.path.expanduser(w)] if "/" in w else [shutil.which(w) or ""])
            for p in cands:
                if p and os.path.basename(os.path.realpath(p)) == "lead-stamp":
                    return True
    return False


LINKERS = {"ln", "cp", "install", "mv", "rsync", "scp", "tee", "dd", "cat", "link", "ditto"}


def copies_signer(segs: list[list[str]], assigned: dict) -> str:
    """Why a segment links or copies the signer (then runs the copy in the same command, under another name: xreview
    #470 r1 #1), or ''."""
    for s in segs:
        if s and os.path.basename(s[0]) in LINKERS:
            outs = [s[i + 1] for i in range(len(s) - 1) if s[i] in REDIRECTS]
            if os.path.basename(s[0]) == "cat" and all(o == "/dev/null" for o in outs):
                continue   # cat-ing the signer to read its source (or to /dev/null) copies nothing
            for a in s[1:]:
                e = expand(a, assigned) if "$" in a else a
                src = (e or a).partition("=")[2] if (e or a).startswith("if=") else (e or a)
                if os.path.basename(src.rstrip("/")) == "lead-stamp" or os.path.basename(os.path.realpath(
                        os.path.expanduser(src))) == "lead-stamp" and os.path.exists(os.path.expanduser(src)):
                    return f"{os.path.basename(s[0])} copies or links the signer"
    return ""


def cd_dirs(segs: list[list[str]], cwd: str, assigned: dict) -> tuple[list[str], bool]:
    """(every directory the command may run in: the call's cwd and each cd/pushd target, chained), and whether a cd
    target could not be resolved (xreview #470 r1 #1: `cd ~/.config; cat lead-stamp/id_ed25519`)."""
    dirs, unknown = [cwd], False
    for s in segs:
        if not s or os.path.basename(s[0]) not in ("cd", "pushd"):
            continue
        ops = [a for a in s[1:] if not a.startswith("-") or a == "-"]
        t = ops[0] if ops else "~"
        if t == "-":
            unknown = True   # $OLDPWD: not known from the text (xreview #470 r2 #6)
            continue
        es = expand_all(os.path.expanduser(t) if t.startswith("~") else t, assigned, _CTX.get("loops") or {})
        if es is None or any(re.search(r"[*?\[]", e) for e in es):
            unknown = True
            continue
        more = list(dict.fromkeys(dirs + [_resolve(os.path.expanduser(e), d) for d in list(dirs) for e in es]))
        if len(more) > 16:
            unknown = True   # more directories than the guard tracks: unknown, not truncated (xreview #470 r2 #4)
        dirs = more[:16]
    return dirs, unknown


# ── where the text alone cannot say what bash runs (the bash oracle, Flow eb161bd7; Sen 15:11: fail CLOSED) ────────
# Each finding below came from tests/oracle-stamp-guard.py: bash ran the signer, opened the key or posted a stamp while
# the guard passed. The guard does not model these constructs; it blocks them when the same text also names what is
# guarded (the signer, the key, a comment post), and stays out of the way otherwise.
# No whitespace inside 'lead…st' (python's 'lead: str' is not the signer) and 'stamp' lowercase after a joint a name
# is built from (bash is case-sensitive: '$STAMP', '"STAMP FAILED"' and a dict key "stamp" are not): replay r2.
SIGNERISH = re.compile(r"(?i:lead[^\w\s]{0,3}st)|(?:[-_*?}\]/]['\"]?|\$\{?\w*\}?['\"]?)stamp\b|lead-stamp")
# a post's own vocabulary: an endpoint path, gh's comment/review verbs, a body flag. Not the bare words, which every
# xreview call, code comment and prose message carries (replay 2026-12-15: 'comment|review' held 100 of 229 changes)
POSTISH = re.compile(r"/(?:comments|reviews)\b|\bgraphql\b|\b(?:pr|issue)\s+(?:comment|review)\b|api\.github\.com",
                     re.I)
# a PATH toward the key: the config dir as a path component, the key's name, or a lead-stamp-like DIRECTORY (a /
# follows), never the bare word: '$(scripts/lead-stamp …)' in single quotes or a quoted here-document is text (suite
# r2#3, r2#4, r3#4); 'next.config.js' is not ~/.config (replay 2026-12-15)
KEYISH = re.compile(r"(?:^|[/~\s=:'\"])\.config(?:/|$|[\s'\"])|lead\W{0,3}st[^\s/]*/|id_ed25519")
EXPANDS = re.compile(r"[$`*?\[\]{}\\]")
FUNCDEF = re.compile(r"(?:^|[\s;&|({])(?:function\s+[\w.-]+|[\w.-]+\s*\(\s*\)\s*[{(])")
# programs that read (or change) a directory tree's files: given an ancestor of the key directory, they open the key.
# Listing names (find without -exec, fd, du, tree, ls -R) opens no file, so it is not here (replay 2026-12-15).
RECURSIVE = {"cp", "scp", "rsync", "tar", "zip", "7z", "grep", "egrep", "fgrep", "rg", "ag", "find", "fd",
             "rm", "mv", "chmod", "chown", "chgrp", "setfacl", "restic", "borg", "rclone", "duplicity"}
GREPS = {"grep", "egrep", "fgrep"}


def reads_tree(s: list[str]) -> bool:
    """Whether segment S reads the files under a directory operand: grep only with -r/-R/--recursive/-d recurse
    (plain grep on a directory reads nothing), find/fd only with an exec or delete action, cp/scp/zip only recursive."""
    base, args = os.path.basename(s[0]), s[1:]
    flags = [a for a in args if a.startswith("-") and not a.startswith("--")]
    longs = [a for a in args if a.startswith("--")]
    if base in GREPS:
        return (any(re.search(r"[rR]", a.lstrip("-")) for a in flags) or "--recursive" in longs
                or "--dereference-recursive" in longs or "recurse" in args or "--directories=recurse" in longs)
    if base == "find":
        return any(a in FIND_EXEC or a in ("-delete", "-fprint", "-fls") for a in args)
    if base == "fd":
        return any(a in ("-x", "-X", "--exec", "--exec-batch") for a in args)
    if base in ("cp", "scp", "zip", "chmod", "chown", "chgrp", "setfacl"):
        return any(re.search(r"[rRa]", a.lstrip("-")) for a in flags) or "--recursive" in longs or "--archive" in longs
    if base == "rm":
        return any(re.search(r"[rR]", a.lstrip("-")) for a in flags) or "--recursive" in longs
    return base in RECURSIVE


def unsure(cmd: str, segs: list[list[str]] | None, stdin_shell_only: bool = False) -> str:
    """Why bash's choice of what runs cannot be read from CMD, or ''. STDIN_SHELL_ONLY: the subset that can hide a
    command anywhere (used for posts, where loops and xargs over file names are common and harmless)."""
    if segs is None:
        return "text the guard cannot tokenise"
    bare = code_text(cmd)
    if "<(" in bare or ">(" in bare:
        return "a process substitution"
    if FUNCDEF.search(bare):
        return "a function definition"
    for s in segs:
        if not s:
            continue
        w, base = s[0], os.path.basename(s[0])
        if w not in ("[", "[[", "]", "]]") and EXPANDS.search(w):
            return f"an expansion, glob or escape in the command word {w[:40]!r}"
        if base == "alias":
            return "an alias"
        if SHELLS.match(base) and not any(SHELL_C.match(a) for a in s[1:]):
            ops = [a for a in s[1:] if not a.startswith("-")]
            if not ops or ops[0][:1] in "<>":
                return f"{base} reading its script from stdin"
        if not stdin_shell_only and base in OPAQUE and (base != "find" or any(a in FIND_EXEC for a in s[1:])):
            return f"{base}, which runs commands this guard does not read"
    return ""


def ansi_c_word(t: str, cmd: str) -> bool:
    """T (a token, quotes removed) came from a $'…' word in CMD: shlex keeps its $ and drops the quotes."""
    if not t.startswith("$") or "$'" not in cmd:
        return False
    head = t[1:21]
    return any(cmd[i + 2:].startswith(head) for i in [m.start() for m in re.finditer(r"\$'", cmd)])


def _assignments(cmd: str) -> dict[str, str | None]:
    """NAME=value words in CMD: what $NAME will be later in the command when the value is literal, None when it is not
    (a substitution: the name is then unknown, never the environment's value of the same name)."""
    out: dict[str, str | None] = {}
    toks = _tokens(split_heredocs(cmd)[0]) or []   # a here-document's text is data: "Sen's" must not end the parse
    for k in assign_positions(toks):
        m = re.match(r"^\(?([A-Za-z_][A-Za-z0-9_]*)=(.*)$", toks[k], re.S)
        v = m.group(2)
        out[m.group(1)] = (None if re.search(r"[$`]", v) or toks[k].startswith("(") else
                           (os.path.expanduser(v) if v.startswith("~") else v))
    for inner in shell_c_strings(toks):   # bash -c 'S=/x; gh … -F body=@$S/f.md': the string's own assignments
        for name, v in _assignments(inner).items():
            out[name] = v if out.get(name, v) == v else None
    return out


ASSIGN_LEADS = {"export", "local", "declare", "readonly", "typeset"}


def assign_positions(toks: list[str]) -> list[int]:
    """Indices of the NAME=value tokens bash runs as assignments: at the start of a simple command (after ; & | or a
    newline, a keyword such as do/then, or another assignment) or after export/local/declare. `echo X=0` and
    `gh api -f sha=$sha` pass NAME=value to a program; X and sha keep their values (2026-12-15)."""
    out, pos, lead = [], True, False
    for k, t in enumerate(toks):
        if t and set(t) <= set(";&|\n"):
            pos, lead = True, False
            continue
        if t and set(t) <= set("<>&|"):
            continue   # a redirection operator; its target word follows
        if re.match(r"^\(?[A-Za-z_][A-Za-z0-9_]*=", t) and (pos or lead):
            out.append(k)
            continue
        if lead and t.startswith("-"):
            continue   # declare -x NAME=…
        lead = t in ASSIGN_LEADS
        pos = t in KEYWORDS or t == "(" or lead
    return out


def shell_c_strings(toks: list[str]) -> list[str]:
    """The command strings of every `bash -c STRING` (sh, dash, zsh, ksh; -lc, -ec …) among TOKS."""
    out = []
    for i, t in enumerate(toks):
        if SHELLS.match(os.path.basename(t)):
            j = next((k for k in range(i + 1, min(i + 6, len(toks))) if SHELL_C.match(toks[k])), None)
            if j is not None and j + 1 < len(toks) and not set(toks[j + 1]) <= set(";&|\n"):
                out.append(toks[j + 1])
    return out


def assigned_values(cmd: str) -> list[str]:
    """Every NAME=value value in CMD, literal or not, in order (a stamp parked in a variable: xreview #470 r1 #2)."""
    return [m.group(1) for t in _tokens(cmd) or [] if (m := re.match(r"^[A-Za-z_][A-Za-z0-9_]*=(.*)$", t, re.S))]


def expand(word: str, assigned: dict[str, str]) -> str | None:
    """WORD with $NAME / ${NAME} from literal assignments in the same command, then the environment; None while a
    substitution, or a name neither defines, is left (the guard cannot know the value)."""
    if "`" in word or "$(" in word:
        return None

    def sub(m):
        name = m.group(1) or m.group(2)
        v = assigned[name] if name in assigned else os.environ.get(name, "\0")
        return "\0" if v is None else v
    out = re.sub(r"\$\{([A-Za-z_][A-Za-z0-9_]*)\}|\$([A-Za-z_][A-Za-z0-9_]*)", sub, word)
    return None if "\0" in out or "$" in out else out


def _loops(cmd: str, assigned: dict) -> dict[str, list[str] | None]:
    """for NAME in w1 w2 …: NAME's values when every word is literal (or a literal assignment), else None. A loop over
    named scripts or hosts is the commonest $NAME in a lane's command (replay 2026-12-15)."""
    out: dict[str, list[str] | None] = {}
    toks = _tokens(split_heredocs(cmd)[0]) or []
    for i, t in enumerate(toks):
        if t != "for" or i + 2 >= len(toks) or toks[i + 2] != "in":
            continue
        name, vals = toks[i + 1], []
        if not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", name):
            continue
        for w in toks[i + 3:]:
            if w in ("do", ";", "\n") or (w and set(w) <= set(";&|\n")):
                break
            e = expand(w, assigned) if "$" in w or "`" in w else w
            if e is None or re.search(r"[*?\[{]", e):
                vals = None
                break
            vals.append(os.path.expanduser(e) if e.startswith("~") else e)
        out[name] = None if name in out and out[name] != vals else vals
    return out


def expand_all(word: str, assigned: dict, loops: dict) -> list[str] | None:
    """WORD expanded with literal assignments, the environment and each value of a literal for-loop (at most 64
    combinations), or None when any part stays unknown."""
    src = _CTX.get("src") or {}
    names = [n for n in dict.fromkeys(re.findall(r"\$\{?([A-Za-z_][A-Za-z0-9_]*)\}?", word))
             if n not in assigned and loops.get(n)]
    # d=~/Projects/$r inside `for r in a b`: a name assigned from other known names takes their values
    derived = {n: v for n in dict.fromkeys(re.findall(r"\$\{?([A-Za-z_][A-Za-z0-9_]*)\}?", word))
               if assigned.get(n, "") is None and n in src and not re.search(r"\$\(|`", src[n])
               and _CTX.get("depth", 0) < 3
               and (v := _derived(src[n], assigned, loops)) is not None}
    if derived:
        loops = dict(loops, **derived)
        assigned = {k: v for k, v in assigned.items() if k not in derived}
        names = [n for n in dict.fromkeys(re.findall(r"\$\{?([A-Za-z_][A-Za-z0-9_]*)\}?", word))
                 if n not in assigned and loops.get(n)]
    if not names:
        e = expand(word, assigned)
        return None if e is None else [e]
    outs = [word]
    for n in names:
        outs = [re.sub(r"\$\{" + n + r"\}|\$" + n + r"(?![A-Za-z0-9_])", lambda _m, v=v: v, o)
                for o in outs for v in loops[n]]
        if len(outs) > 64:
            return None   # more values than the guard checks: unknown, never the first 64 (xreview #470 r2 #4)
    res = [expand(o, assigned) for o in outs]
    return None if any(r is None for r in res) else res


def _derived(value: str, assigned: dict, loops: dict) -> list[str] | None:
    """The values of an assignment VALUE built from other names (no substitution), or None."""
    _CTX["depth"] = _CTX.get("depth", 0) + 1
    try:
        v = os.path.expanduser(value) if value.startswith("~") else value
        return expand_all(v, assigned, loops)
    finally:
        _CTX["depth"] -= 1


def reaches_key_dir(prefix: str, cwd: str) -> bool:
    """Whether a path whose literal start is PREFIX (the text before an unknown expansion) can name the key: PREFIX's
    directory is the key directory, inside it, or one of its ancestors. '~/.config/systemd/user/x-$n' cannot without
    a '..' in $n, which is a deliberate act, not an accident (the threat model on #662)."""
    d, k = key_paths()
    p = os.path.expanduser(prefix)
    base = p if p.endswith("/") or not p else os.path.dirname(p)
    r = _resolve(base or ".", cwd).rstrip(os.sep) or os.sep
    return (r == d or r.startswith(d + os.sep) or (d + os.sep).startswith(r + os.sep)
            or (k is not None and (k + os.sep).startswith(r + os.sep)))


def _assign_src(cmd: str) -> dict[str, str]:
    """NAME=value in CMD → the value's text as written, substitutions intact, the last one winning. Read from the raw
    text: shlex splits an unquoted d=$(date +%H:%M) at its space."""
    text, out = strip_comments(cmd), {}
    spans = heredoc_spans(text)
    i, n, pos, lead = 0, len(text), True, False
    while i < n:
        span = next((b for a, b in spans if a <= i < b), None)
        if span is not None:   # a here-document's text is data, not assignments
            i, pos, lead = span, True, False
            continue
        c = text[i]
        if c in " \t":
            i += 1
            continue
        if c in ";&|\n(":
            i, pos, lead = i + 1, True, False
            continue
        if c == ")":
            i += 1
            continue
        m = re.match(r"([A-Za-z_][A-Za-z0-9_]*)=", text[i:i + 256])
        if m and (pos or lead):   # echo X=0, "the X=0 case" and gh's -f sha=$sha are arguments, not assignments
            out[m.group(1)], i = _raw_value(text, i + m.end())
            continue
        j = _word_end(text, i)
        w, i = text[i:j], j
        if lead and w.startswith("-"):
            continue
        lead = w in ASSIGN_LEADS
        pos = w in KEYWORDS or lead
    for inner in shell_c_strings(_tokens(split_heredocs(cmd)[0]) or []):
        for name, v in _assign_src(inner).items():
            out[name] = v if out.get(name, v) == v else "`\0`"   # two shells disagree: unknown
    return out


def _word_end(text: str, i: int) -> int:
    """The end of the shell word starting at I: quotes, $( ), backticks and escapes are inside it."""
    n, start = len(text), i
    while i < n and text[i] not in " \t\n;&|()":
        if text.startswith("$(", i):
            i = _close(text, i + 2) + 1
        elif text[i] == "`":
            j = text.find("`", i + 1)
            i = n if j < 0 else j + 1
        elif text[i] == "\\":
            i += 2
        elif text[i] in "\"'":
            q, j = text[i], i + 1
            while j < n and text[j] != q:
                if q == '"' and text[j] == "\\":
                    j += 1
                elif q == '"' and text.startswith("$(", j):
                    j = _close(text, j + 2)
                j += 1
            i = j + 1
        else:
            i += 1
    return max(i, start + 1)


def _raw_value(text: str, i: int) -> tuple[str, int]:
    """The value text of an assignment whose value starts at I (quotes removed, $( ) kept whole), and where it ends."""
    v = ""
    while i < len(text) and text[i] not in " \t\n;&|)":
        if text.startswith("$(", i):
            j = _close(text, i + 2)
            v, i = v + text[i:j + 1], j + 1
        elif text[i] in "\"'":
            q, j = text[i], i + 1
            while j < len(text) and text[j] != q:
                if q == '"' and text[j] == "\\":
                    j += 1
                elif q == '"' and text.startswith("$(", j):
                    j = _close(text, j + 2)
                j += 1
            v, i = v + text[i + 1:j], j + 1
        else:
            v, i = v + text[i], i + 1
    return v, i


# value producers whose output is a date, a name, a number or a hash: never a comment someone wrote, so a body built
# from them cannot carry the stamp unless its own literal text does (replay 2026-12-15: 51 of 229 changes were
# merged-by notes posting $SHA or $(date …))
# Not basename/dirname/realpath/readlink/expr/seq: they print their own arguments (xreview #470 r2 #1/#2, Sen 01:40)
BENIGN_PRODUCERS = {"date", "hostname", "whoami", "id", "uname", "pwd", "nproc", "wc", "sha256sum",
                    "md5sum", "true", "false"}
GIT_BENIGN = {"rev-parse", "rev-list", "merge-base", "describe", "symbolic-ref", "hash-object", "ls-remote"}
# git log/show printing only hashes (--format=%h): a value, like rev-parse; not with a patch, a stat or file names
GIT_HASH_FMT = re.compile(r"--(?:format|pretty)=(?:t?format:)?(?:%[hHtTpP]|[ ,:|/-])+")
GIT_TEXT_FLAGS = {"-p", "--patch", "--stat", "--numstat", "--shortstat", "--summary", "-u", "--raw"}
# not tr/paste/column/tee: tr maps characters to any text, paste/column insert their own delimiters, tee writes
FILTERS = {"cut", "head", "tail", "sort", "uniq", "wc", "fold", "rev"}


# the options of the filters and producers above that take a separate value (head/tail -n -c, cut -d -f -c -b, sort -k -t,
# fold -w, uniq -f -s -w, wc none): any other option is a flag, and an operand after it is a file
VALUE_OPTS = {"-n", "-c", "-b", "-d", "-f", "-k", "-t", "-w", "-s", "--lines", "--bytes", "--characters",
              "--delimiter", "--fields", "--key", "--field-separator", "--width", "--skip-fields", "--skip-chars",
              "--check-chars"}


def _value_args(args: list[str]) -> bool:
    """ARGS (after the command word) are options and option values (`-n 1`, `-c1-7`, `-d ' '`, `-f 3`), output
    redirections skipped: no operand of its own, which is a file whose content would be the output
    (`true | head -n 1 /tmp/msg`, `< f`, a file named 5: xreview #470 r3 #1)."""
    i, prev = 0, ""
    while i < len(args):
        a = args[i]
        if a in REDIRECTS:
            i, prev = i + 2, ""
            continue
        if re.fullmatch(r"\d", a) and i + 1 < len(args) and args[i + 1] in REDIRECTS:
            i += 1
            continue
        # a value only right after an option that takes one (-n, --lines; not -q: `head -q 5` reads a file named 5,
        # xreview #470 r4 #1), and only a number or one character
        if not a.startswith("-") and not (prev in VALUE_OPTS and re.fullmatch(r"[+-]?[0-9][0-9,.:+-]*|.", a, re.S)):
            return False
        prev = a
        i += 1
    return True


def _date_args(args: list[str]) -> bool:
    """date's ARGS print a date and nothing a lane wrote: options (-u, -I, --iso-8601=…, -d WHEN) and a +FORMAT
    whose literal text has no word (`+%Y-%m-%dT%H:%M`, `+%H:%M UTC`; not '+xreview: MERGE … %d': xreview #470 r3 #2)."""
    i = 0
    while i < len(args):
        a = args[i]
        if a in REDIRECTS:
            i += 2
            continue
        if re.fullmatch(r"\d", a) and i + 1 < len(args) and args[i + 1] in REDIRECTS:
            i += 1
            continue
        if a in ("-d", "--date", "-r", "--reference"):
            i += 2
            continue
        if a.startswith("+"):
            lit = re.sub(r"%[-_0^#]?[0-9]*:{0,3}[A-Za-z%]", " ", a[1:])
            if re.search(r"[A-Za-z]{2,}", re.sub(r"\b(?:UTC|GMT)\b", " ", lit)):   # a T or Z is fine; a word is not
                return False
        elif not a.startswith("-"):
            return False
        i += 1
    return True


# fields GitHub generates whose values are hashes, numbers, times, booleans or a fixed lowercase vocabulary: never
# text a lane chose (not title/body/login/ref/name, not `state`, which can be MERGED)
GH_VALUE_LEAF = re.compile(r"(?:\w*_)?(?:sha|oid|id|number|count|at)|\w*(?:Oid|At|Id)|mergeable(?:_state)?|merged|"
                           r"draft|additions|deletions|changed_files|commits|conclusion|status|run_(?:number|attempt)")


def gh_value_expr(x: str) -> bool:
    """X, a gh --jq expression, only selects a value field: `.head.sha`, `.[] | .id`, `.check_runs | length`.
    No quotes, functions (but length), operators or commas, so it cannot build text (xreview #470 r2 #2)."""
    # select(…) only filters: it cannot change the text that comes out (no nested ( ) or | inside: replay r4)
    x = re.sub(r"\|?\s*select\([^()|]*\)\s*", " ", x).strip().strip("|").strip() or "."
    if not re.fullmatch(r"[\w.\[\]| ]+", x):
        return False
    parts = [q.strip() for q in x.split("|")]
    for q in parts:
        if q != "length" and not re.fullmatch(r"\.|(?:\.\w+|\.?\[\d*\])+", q):
            return False
    last = parts[-1]
    if last == "length":
        return True
    names = re.findall(r"\.(\w+)", last)
    return bool(names) and bool(GH_VALUE_LEAF.fullmatch(names[-1]))


def benign_sub(text: str) -> bool:
    """Whether $( TEXT ) prints only a value: its first command is a value producer (git's hash verbs, date,
    hostname …, gh with a --jq path to a value field) and the rest are filters over that output. jq is not, and
    gh with any other expression is not: a jq expression can build any text (xreview #470 r2 #2)."""
    segs = segments(text)
    if not segs or not segs[0]:
        return False
    first, rest = segs[0], segs[1:]
    base = os.path.basename(first[0])
    if base == "git":
        args = first[1:]
        while args and args[0] in ("-C", "-c"):
            args = args[2:]
        ok = bool(args) and (args[0] in GIT_BENIGN or (args[0] == "branch" and "--show-current" in args)
                             or (args[0] in ("log", "show") and any(GIT_HASH_FMT.fullmatch(a) for a in args)
                                 and not any(a in GIT_TEXT_FLAGS or a.startswith("--name") for a in args)))
    elif base == "gh":   # gh … --jq .head.sha: a value field, read by a path (replay r4: 16 of 20 new blocks)
        exprs = [first[i + 1] for i in range(1, len(first) - 1) if first[i] in ("--jq", "-q")]
        ok = bool(exprs) and all(gh_value_expr(x) for x in exprs)
    elif base == "date":
        ok = _date_args(first[1:])
    else:
        ok = base in BENIGN_PRODUCERS and _value_args(first[1:])
    return ok and all(s and os.path.basename(s[0]) in FILTERS and _value_args(s[1:]) for s in rest)


def blank_subs(v: str) -> str:
    """V with each $( … ) and ` … ` replaced by '0': what an assignment holds is the output, not the command text (a jq
    filter naming 'xreview: MERGE' in a $( ) is not a stamp: replay 2026-12-15)."""
    for s in substitutions(v):
        v = v.replace("$(" + s + ")", "0").replace("`" + s + "`", "0")
    return v


def file_text(word: str, cmd: str, assigned: dict, loops: dict, depth: int = 0) -> str | None:
    """The text a file named by WORD will hold when the command reads it: a cat > FILE here-document in the same
    command, else the file on disk (regular, at most MAX_BODY). None when that cannot be known."""
    vals = expand_all(os.path.expanduser(word) if word.startswith("~") else word, assigned, loops)
    if not vals or len(vals) != 1:
        return None
    for m in re.finditer(r"(?:cat|tee)\s+>\s*(['\"]?)(\S+?)\1\s*<<-?\s*(['\"]?)([A-Za-z_][A-Za-z0-9_]*)\3[^\n]*\n",
                         cmd):
        tgt = expand(m.group(2), assigned)
        dirs = _CTX.get("cwds") or [""]
        if tgt is not None and any(_resolve(os.path.expanduser(tgt), c) == _resolve(os.path.expanduser(vals[0]), c)
                                   for c in dirs):
            body, rest = [], cmd[m.end():].split("\n")
            for line in rest:
                if line.strip() == m.group(4):
                    # an unquoted delimiter expands the text: judge what it will hold, not its $names
                    if m.group(3):
                        return "\n".join(body)
                    vs = _skel_variants("\n".join(body), assigned, loops, cmd, depth + 1)
                    return vs[0] if vs is not None and len(vs) == 1 else None
                body.append(line)
            return None
    for c in _CTX.get("cwds") or [""]:
        r = _resolve(os.path.expanduser(vals[0]), c)
        if any(_writes(s, r, assigned) for s in _CTX.get("segs") or []):
            w = written_here(_CTX.get("segs") or [], r, _CTX.get("cwds") or [c], assigned, cmd)
            return None if w else "0"   # printf/echo rebuilt and unshaped: its text is not the stamp; else unknown
        try:
            st = os.stat(r)
            if not stat.S_ISREG(st.st_mode) or st.st_size > MAX_BODY:
                return None
            fd = os.open(r, os.O_RDONLY | os.O_NONBLOCK)
            with os.fdopen(fd, "rb") as fh:
                return fh.read(MAX_BODY).decode("utf-8", "replace")
        except OSError:
            continue
    return None


HEREDOC_SUB = r"\s*cat\s*<<-?\s*(['\"]?)([A-Za-z_][A-Za-z0-9_]*)\1[^\n]*\n(.*)\n\s*\2\s*"


def benign_skeleton(t: str, assigned: dict, loops: dict, cmd: str, depth: int = 0) -> str | None:
    """T with every expansion replaced by what it yields when the guard can know it: '0' for a value (a benign
    substitution, a $NAME assigned from one in the same command, $? $# $$ $!), a literal loop word, and the file's
    text for $(cat FILE) or $(< FILE). None when any expansion stays unknown. A name with several values (a loop
    word, $N after set --, ${N:-word}) gives one body per combination, each complete, one per line group: shaped()
    reads line by line, so a stamp in any one body shows."""
    v = _skel_variants(t, assigned, loops, cmd, depth)
    return None if v is None else "\n".join(v)


def _skel_variants(t: str, assigned: dict, loops: dict, cmd: str, depth: int = 0) -> list[str] | None:
    """The bodies T can be (at most 64), or None when one expansion is unknown: see benign_skeleton."""
    if depth > 3:
        return None
    lits = ["`", "$"]
    # \` and \$ in a double-quoted body are text (bash passes ` and $; shlex keeps the backslash): replay r2
    t = t.replace("\\`", "\x010\x02").replace("\\$", "\x011\x02")
    subs = substitutions(t)
    outer = t
    for s in subs:
        m = re.fullmatch(r"\s*(?:cat\s+(?:--\s+)?|<\s*)(\S+)\s*", s)
        h = re.fullmatch(HEREDOC_SUB, s, re.S)
        cut = False
        if not h and re.match(r"\s*cat\s*<<", s) and outer.startswith("$(" + s) and "$(" + s + ")" not in outer:
            # --body "$(cat <<'EOF' … "quoted" … EOF\n)": shlex ended the "…" word at the inner ", so S is cut and
            # dequoted. Take the whole $( ) from the raw text: the one here-document whose dequoted text starts with
            # S, and only when its ) closes the word ()" then a space or the end), so no text after it goes unread.
            raw = [r for r in substitutions(cmd) if re.fullmatch(HEREDOC_SUB, r, re.S)
                   and r.replace('"', "").startswith(s)
                   and re.search(re.escape("$(" + r + ')"') + r"(?:[\s;&|]|$)", cmd)]
            h = re.fullmatch(HEREDOC_SUB, raw[0], re.S) if len(raw) == 1 else None
            cut = h is not None
        if h:   # $(cat <<'EOF' … EOF): a quoted here-document is literal text (replay 2026-12-15 r2)
            vs = [h.group(3)] if h.group(1) else _skel_variants(h.group(3), assigned, loops, cmd, depth + 1)
            if vs is None or len(vs) != 1:
                return None   # several bodies spliced into one text: not modelled, fail closed
            rep = vs[0]
        elif m:
            ft = file_text(m.group(1).strip("'\""), cmd, assigned, loops, depth + 1)
            if ft is None:
                return None
            rep = ft
        elif benign_sub(s):
            rep = "0"
        else:
            return None
        # file or here-document text is spliced in after the expansions are resolved: a backtick or a $ in it is
        # text, not an expansion of this command (a markdown body with `code` in it: replay 2026-12-15 r2)
        lits.append(rep)
        ph = f"\x01{len(lits) - 1}\x02"
        if cut:
            outer = outer.replace("$(" + s, ph)
        outer = outer.replace("$(" + s + ")", ph).replace("`" + s + "`", ph)
    if "$(" in outer or "`" in outer:
        return None
    src = _assign_src(cmd)
    alts: list[list[str]] = []   # \x03K\x04 in the text stands for one of alts[K]; one marker per name, so every
    names: dict[str, str] = {}   # use of $b in one body takes the same value

    def choice(options: list[str]) -> str:
        alts.append(options)
        return f"\x03{len(alts) - 1}\x04"

    def val(name):
        if name not in names:
            r = "\0"
            if name in assigned and assigned[name] is not None:
                r = choice([assigned[name]])
            elif loops.get(name):
                r = choice(list(loops[name]))
            elif name in src:
                vs = _skel_variants(src[name], assigned, loops, cmd, depth + 1)
                r = "\0" if vs is None else choice(vs)
            elif name not in assigned and name in os.environ:
                r = choice([os.environ[name]])
            names[name] = r
        return names[name]

    def sub(m):
        if m.group(4):
            return "0"
        name = m.group(1) or m.group(3)
        if m.group(2):   # a slice or trim: only of a value producer's output, e.g. ${sha:0:8} (xreview #470 r2 #3)
            if re.fullmatch(r"[0-9a-fA-F]{4,64}", assigned.get(name) or ""):
                return val(name)   # a slice of a literal hash is hex: it cannot spell the stamp (replay r4)
            v = src.get(name, "") if assigned.get(name, "") is None else ""
            inner = re.fullmatch(r"\s*\$\((.*)\)\s*|\s*`(.*)`\s*", v, re.S)
            if not inner or not benign_sub(inner.group(1) or inner.group(2) or ""):
                return "\0"
        return val(name)

    def alt(m):   # ${NAME:-word} / ${NAME:+word}: NAME's value or the literal word, so each is a body of its own
        word, v = m.group(2), val(m.group(1))
        return "\0" if re.search(r"[$`]", word) or v == "\0" else choice([v, word])

    def pos(m):   # $1…$9 after `set -- $V` in a loop over literal words: the Nth word of one of V's values
        for v in re.findall(r"\bset\s+--\s+\$\{?([A-Za-z_][A-Za-z0-9_]*)\}?(?=[\s;]|$)", cmd):
            if loops.get(v):
                n = int(m.group(1))
                return choice([w.split()[n - 1] if len(w.split()) >= n else "" for w in loops[v]])
        return "\0"
    outer = re.sub(r"\$\{([A-Za-z_][A-Za-z0-9_]*):?[-+]([^}]*)\}", alt, outer)
    outer = re.sub(r"\$\{?([1-9])\b\}?", pos, outer)
    # ${NAME:0:7}, ${NAME%…}, ${NAME#…}, ${NAME^^}: a slice or trim is known only of a value producer's output
    # (sha=$(git rev-parse HEAD)); of literal text it can expose a stamp (${b:1}), so it is unknown there.
    # ${NAME/pat/text} writes its own text from a pattern, so it stays unknown.
    out = re.sub(r"\$\{([A-Za-z_][A-Za-z0-9_]*)((?::[0-9][^}]*|[%#^,][^}]*)?)\}|\$([A-Za-z_][A-Za-z0-9_]*)|\$([?#$!])",
                 sub, outer)
    if "\0" in out or re.search(r"\$[{0-9@*-]", out):
        return None
    bodies, done = [out], []
    while bodies:
        b = bodies.pop()
        m = re.search(r"\x03(\d+)\x04", b)
        if not m:
            done.append(re.sub(r"\x01(\d+)\x02", lambda k: lits[int(k.group(1))], b))
        else:
            bodies.extend(b.replace(m.group(0), o) for o in alts[int(m.group(1))])
        if len(bodies) + len(done) > 64:
            return None   # too many combinations to judge: unknown
    return done


def fix_hint(why: str) -> str:
    """The form that passes, for a fail-closed key reason (Sen 21:40: every block names its allowed form)."""
    if "too wide" in why:
        return "To proceed, narrow the glob to the directory you mean"
    if "matches the key" in why or "expands to the key" in why:
        return "To proceed, leave ~/.config/lead-stamp out of the path or pattern"
    if "brace expansion" in why:
        return "To proceed, write the paths out without {…}"
    if "holds the key directory" in why:
        return ("To proceed, point it at the directory you mean (the repo, not ~ or ~/.config), or cd there "
                "first with a literal path")
    if "expansion the guard cannot resolve" in why:
        return "To proceed, write the path literally, or assign the variable a literal value in this command"
    return "To proceed, write the path literally"


def _ancestor(path: str) -> bool:
    d, _ = key_paths()
    return path not in ("/", "") and (d + os.sep).startswith(path.rstrip(os.sep) + os.sep) and path != d


GLOB_ENTRY_BUDGET = 50000   # directory entries read per pattern, all components together
GLOB_HIT_CAP = 8192
GLOB_SECONDS = 1.0          # and at most this long: past either, the pattern is too wide to check and fails closed
WILD = re.compile(r"[*?\[]")


def _bounded_glob(pat: str) -> list[str] | None:
    """The paths the absolute glob PAT names, expanded one component at a time; None once more than
    GLOB_ENTRY_BUDGET entries were read or GLOB_HIT_CAP paths are pending (too wide to expand inside the hook)."""
    budget, cur, until = GLOB_ENTRY_BUDGET, [os.sep], time.monotonic() + GLOB_SECONDS
    for comp in pat.split(os.sep)[1:]:
        nxt = []
        for base in cur:
            if not WILD.search(comp):
                nxt.append(os.path.join(base, comp))
                continue
            try:   # entry by entry, so one huge directory spends the budget instead of stalling a listdir (r1 #3)
                with os.scandir(base) as it:
                    for ent in it:
                        budget -= 1
                        if budget < 0 or (budget % 1024 == 0 and time.monotonic() > until):
                            return None
                        if fnmatch.fnmatchcase(ent.name, comp):
                            nxt.append(os.path.join(base, ent.name))
            except OSError:
                continue
        if len(nxt) > GLOB_HIT_CAP:
            return None
        cur = nxt
    return cur


def glob_names_key(pattern: str, cwd: str) -> str:
    """Whether the shell glob PATTERN can name the key, its directory or a file in it. glob.glob() here once ran for
    minutes on `/*/*/*`-like words in real lane commands, past the hook's 6 s timeout, and a hook that times out lets
    the call through (replay 2026-12-15). So: (1) component by component against the key's literal and resolved paths,
    leading dots included (fails closed under dotglob); (2) a bounded expansion, which follows symlinks on the way;
    (3) a pattern too wide to expand (GLOB_ENTRY_BUDGET entries, GLOB_SECONDS) fails closed (xreview #470 r1 #4: a
    20000-entry directory holding a symlink to the key beat a name-based fallback). Returns '', 'matches' or 'wide'."""
    try:
        pat = os.path.normpath(pattern if os.path.isabs(pattern) else os.path.join(cwd or os.sep, pattern))
        d, k = key_paths()
        targets = {d, os.path.expanduser("~/.config/lead-stamp")}
        for base in list(targets):
            try:
                targets.update(os.path.join(base, n) for n in os.listdir(base))
            except OSError:
                pass
        if k:
            targets.update({k, os.path.normpath(os.path.expanduser(os.environ.get("LEAD_STAMP_KEY", "")))})
        pc = pat.split(os.sep)
        for t in targets:
            tc = t.split(os.sep)
            if len(tc) == len(pc) and all(fnmatch.fnmatchcase(a, b) for a, b in zip(tc, pc)):
                return "matches"
        hits = _bounded_glob(pat)
        if hits is None:   # too wide to expand inside the hook: uncertain, so closed (xreview #470 r1 #4)
            return "wide"
        return "matches" if any(touches_key(h, cwd) for h in hits) else ""
    except (ValueError, re.error):
        return ""


def key_by_expansion(cmd: str, cwd: str, segs: list[list[str]] | None, qw: dict | None = None,
                     loops: dict | None = None) -> str:
    """Why CMD reaches the key in a way the literal check misses, or ''. Only what bash expands counts: a $ or a glob
    inside single quotes (and a glob inside double quotes) is text, prose is read word by word, a for-loop's literal
    words are its variable's values, and an unknown expansion matters only where its literal start can still name
    the key (replay 2026-12-15: 53 of 229 changes were '.config' in prose, ssh arguments and loop paths)."""
    assigned = _assignments(cmd)
    qw = qwords(cmd) if qw is None else qw
    loops = _loops(cmd, assigned) if loops is None else loops
    words = [w for s in list(segs or []) + [_tokens(cmd) or []] for w in s]
    seen: set[str] = set()
    for w in words:
        if not w or len(w) > 4096 or w in seen:
            continue
        seen.add(w)
        g_live, d_live = qw.get(w, (True, True))   # a word the table does not know (inside bash -c) counts as live
        for piece in (w.split() if re.search(r"\s", w) else [w]):
            for cand in dict.fromkeys((piece, piece.partition("=")[2])):
                if not cand:
                    continue
                c0 = os.path.expanduser(cand) if cand.startswith("~") else cand
                if d_live and re.search(r"[$`]", c0):
                    es = expand_all(c0, assigned, loops)
                    if es is None:
                        prefix = c0[:re.search(r"[$`]", c0).start()]
                        if KEYISH.search(cand) and reaches_key_dir(prefix, cwd):
                            return f"a key-like path through an expansion the guard cannot resolve ({cand[:60]!r})"
                        continue
                else:
                    es = [c0]
                for e in es:
                    e = os.path.expanduser(e)
                    if e != cand and touches_key(e, cwd):
                        return f"{cand[:60]!r} expands to the key"
                    if g_live and re.search(r"[*?\[{]", e):
                        if "{" in e and KEYISH.search(e):
                            return f"a brace expansion near the key ({cand[:60]!r})"
                        g = glob_names_key(e, cwd)
                        if g == "matches":
                            return f"the glob {cand[:60]!r} matches the key"
                        if g == "wide":
                            return (f"the glob {cand[:60]!r} is too wide to check inside the hook (over "
                                    f"{GLOB_ENTRY_BUDGET} entries or {GLOB_SECONDS:g} s); narrow it")
    return ""


def tar_operands(args: list[str]) -> list[str]:
    """The paths tar reads, each joined to the -C/--directory in force where it appears: `tar -C ~/.config -cf out.tar
    claude-code` reads ~/.config/claude-code, not ~/.config (replay 2026-12-15 r2). The -f archive is not an operand.
    A name list (-T FILE) cannot be read here, so it counts as the whole directory; an operand from an expansion is
    kept both as written and joined to the -C directory, since its value may be absolute."""
    out, cdir, i, n = [], None, 0, len(args)
    while i < n:
        a = args[i]
        nxt = args[i + 1] if i + 1 < n else None
        if a in ("-C", "--directory"):
            cdir, i = (nxt if cdir is None or nxt is None or nxt.startswith(("/", "~", "$")) else
                       os.path.join(cdir, nxt)), i + 2
            continue
        if a.startswith("--directory="):
            cdir, i = a.split("=", 1)[1], i + 1
            continue
        if a.startswith(("-T", "--files-from")):
            out.append(cdir or ".")
        if a in ("-f", "--file") or a.startswith(("-T", "--files-from", "-X", "--exclude-from")):
            i += 1 if "=" in a or (a[:2] in ("-T", "-X") and len(a) > 2) else 2
            continue
        if a.startswith("--"):
            i += 1
            continue
        if re.fullmatch(r"-?[A-Za-z]+", a) and (a.startswith("-") or i == 0):   # -czf, or old-style czf first
            letters = a.lstrip("-")
            i += 1
            for ch in letters:   # each of f, C, T, X in the bundle takes the next word, in order
                if ch in "fCTX" and i < n:
                    if ch == "C":
                        cdir = args[i]
                    elif ch == "T":
                        out.append(cdir or ".")
                    i += 1
            continue
        if cdir is not None and a.startswith("$"):
            out.append(a)
        out.append(a if cdir is None or a.startswith(("/", "~")) else os.path.join(cdir, a))
        i += 1
    return out


def tree_reads_key(segs: list[list[str]] | None, cwd: str, assigned: dict, loops: dict) -> str:
    """Why a segment reads the files of a tree that holds the key directory, or ''. The directory each segment runs
    in follows the cd/pushd before it (a cd to a directory that exists moves the shell; one that does not leaves it
    where it was): `cd repo && grep -r x .` searches the repo, not the call's cwd (replay 2026-12-15)."""
    run = [cwd]
    for s in segs or []:
        if not s:
            continue
        base = os.path.basename(s[0])
        if base in ("cd", "pushd"):
            ops = [a for a in s[1:] if not a.startswith("-") or a == "-"]
            t = ops[0] if ops else "~"
            es = None if t == "-" else expand_all(os.path.expanduser(t) if t.startswith("~") else t, assigned,
                                                    loops)
            if es is None or any(re.search(r"[*?\[]", e) for e in es):
                continue   # unknown: the cd check in decide() fails closed beside a key-like path
            new = [_resolve(os.path.expanduser(e), d) for d in run for e in es]
            stay = run if any(not os.path.isdir(n) for n in new) else []
            run = list(dict.fromkeys([n for n in new if os.path.isdir(n)] + stay)) or run
            if len(run) > 16:
                return "cd into more directories than the guard tracks"   # xreview #470 r2 #4
            continue
        if not reads_tree(s):
            continue
        ops = [a for a in s[1:] if a and not a.startswith("-")]
        if base == "tar":
            ops = tar_operands(s[1:])
        if base in GREPS:
            if not any(a in ("-e", "-f") or a.startswith(("--regexp", "--file")) for a in s[1:]) and ops:
                ops = ops[1:]          # the first operand is the pattern, not a path
            ops = ops or ["."]         # grep -r with no path searches the cwd
        for a in ops:
            es = expand_all(os.path.expanduser(a) if a.startswith("~") else a, assigned, loops)
            for e in es or []:
                for d in run:
                    if _ancestor(_resolve(os.path.expanduser(e), d)):
                        return f"{base} over {a[:60]!r}, which holds the key directory"
    return ""


def gh_post(seg: list[str]) -> tuple[str, list[str]] | None:
    """('api'|'comment', args) when SEG posts a comment with gh (or scripts/gh-paced.sh, run directly or by a shell),
    else None."""
    if seg and SHELLS.match(os.path.basename(seg[0])):   # bash [-flags] scripts/gh-paced.sh …: the pacer is the program
        j = 1
        while j < len(seg) and seg[j].startswith("-") and not SHELL_C.match(seg[j]):
            j += 1
        if j < len(seg) and os.path.basename(seg[j]) in PACERS:
            seg = seg[j:]
    if not seg or (os.path.basename(seg[0]) != "gh" and os.path.basename(seg[0]) not in PACERS):
        return None
    a, i = seg[1:], 0
    while i < len(a) and a[i].startswith("-"):   # global flags before the subcommand: -R o/r, --repo o/r, --repo=o/r
        i += 1 if "=" in a[i] else 2
    a = a[i:]
    # comments, review bodies (pulls/N/reviews, oracle eb161bd7) and graphql (addComment & co.)
    if a[:1] == ["api"] and any("comments" in x or "reviews" in x or x == "graphql" for x in a[1:]):
        return "api", a[1:]
    if a[:2] in (["pr", "comment"], ["issue", "comment"], ["pr", "review"]):
        return "comment", a[2:]
    return None


def curl_post(seg: list[str]) -> tuple[str, list[str]] | None:
    """('curl', args) when SEG sends data to a GitHub comment, review or graphql endpoint with curl (oracle)."""
    if not seg or os.path.basename(seg[0]) != "curl":
        return None
    if any("api.github.com" in x and re.search(r"comments|reviews|graphql", x) for x in seg[1:]):
        return "curl", seg[1:]
    return None


GQL_BODY = re.compile(r'body\s*:\s*\\?"((?:[^"\\]|\\.)*)\\?"')


def gql_bodies(text: str) -> list[str]:
    """The body:"…" string literals of a graphql query, unescaped."""
    out = []
    for m in GQL_BODY.findall(text):
        try:
            out.append(json.loads('"' + m + '"'))
        except ValueError:
            out.append(m)
    return out


def bodies(kind: str, args: list[str]) -> tuple[list[str], list[str], bool]:
    """(inline texts, named files, from stdin) of one gh post."""
    texts, files, stdin = [], [], False
    norm = []   # an attached short operand (-Fstamp.md, -Fbody=@f, -bTEXT) is the flag and its operand (dt#430 r3 #1)
    for x in args:   # curl's -d@file and -dTEXT likewise (xreview #470 r1 #6)
        if len(x) > 2 and x[0] == "-" and x[1] != "-" and x[1] in ("fFb" if kind != "curl" else "d"):
            norm += [x[:2], x[2:]]
        else:
            norm.append(x)
    args = norm

    def take(i):
        return args[i + 1] if i + 1 < len(args) else ""
    for i, x in enumerate(args):
        flag, _, val = x.partition("=") if x.startswith("--") else (x, "", "")
        has_eq = x.startswith("--") and "=" in x
        if kind == "api" and x in ("-f", "-F", "--field", "--raw-field") or (kind == "api" and has_eq and
                                                                            flag in ("--field", "--raw-field")):
            v = val if has_eq else take(i)
            if v.startswith("body="):
                v = v[5:]
                if v.startswith("@") and x != "-f" and flag != "--raw-field":
                    if v == "@-":
                        stdin = True
                    else:
                        files.append(v[1:])
                else:
                    texts.append(v)
            elif v.startswith("body@"):
                files.append(v[5:])
            elif v.startswith("query="):   # graphql: the body:"…" literals are read from the query (oracle)
                q = v[6:]
                if q.startswith("@") and x != "-f" and flag != "--raw-field":
                    stdin = stdin or q == "@-"
                    if q != "@-":
                        files.append(q[1:])
                else:
                    texts.append(q)
            elif "=" in v:   # any other field: a graphql variable carries the body (-F b=@f: xreview #470 r1 #6)
                fv = v.partition("=")[2]
                if fv.startswith("@") and x != "-f" and flag != "--raw-field":
                    stdin = stdin or fv == "@-"
                    if fv != "@-":
                        files.append(fv[1:])
                else:
                    texts.append(fv)
        elif kind == "curl" and flag in ("-d", "--data", "--data-raw", "--data-binary", "--json",
                                         "--data-urlencode") or (kind == "curl" and x in ("-d",)):
            v = val if has_eq else take(i)
            if v.startswith("@") and flag != "--data-raw":
                stdin = stdin or v == "@-"
                if v != "@-":
                    files.append(v[1:])
            else:
                texts.append(v)
        elif kind == "api" and flag == "--input":
            v = val if has_eq else take(i)
            stdin = stdin or v == "-"
            if v != "-":
                files.append(v)
        elif kind == "comment" and (x in ("-b", "--body") or flag == "--body"):
            texts.append(val if has_eq else take(i))
        elif kind == "comment" and (x in ("-F", "--body-file") or flag == "--body-file"):
            v = val if has_eq else take(i)
            stdin = stdin or v == "-"
            if v != "-":
                files.append(v)
    return texts, files, stdin


def _ansi_c(t: str) -> str:
    """A $'…' word as bash expands it: shlex leaves the $ on and the escapes in (xreview dt#430 r3 #2). "" if T is
    not one."""
    if not t.startswith("$"):
        return ""
    return bash_ansi_c(t[1:])


SIMPLE_ESC = {"a": "\a", "b": "\b", "e": "\x1b", "E": "\x1b", "f": "\f", "n": "\n", "r": "\r", "t": "\t",
              "v": "\v", "\\": "\\", "'": "'", '"': '"', "?": "?"}


def bash_ansi_c(s: str) -> str:
    """The body of a $'…' word decoded as bash does: \\a…\\v, \\nnn (1-3 octal), \\xHH (1-2 hex), \\uHHHH (1-4),
    \\UHHHHHHHH (1-8), \\cX; an unknown escape keeps its backslash (xreview dt#430 r4 #1: Python's codec needs four
    digits for \\u, so $'\\u78review' was missed). A trailing quote, if shlex left one, is dropped."""
    out, i, n = [], 0, len(s)
    while i < n:
        c = s[i]
        if c != "\\" or i + 1 >= n:
            out.append(c)
            i += 1
            continue
        e = s[i + 1]
        i += 2
        if e in SIMPLE_ESC:
            out.append(SIMPLE_ESC[e])
        elif e in "01234567":
            j = i
            while j < n and j < i + 2 and s[j] in "01234567":
                j += 1
            out.append(chr(int(e + s[i:j], 8) & 0xFF))
            i = j
        elif e in "xuU":
            width = {"x": 2, "u": 4, "U": 8}[e]
            j = i
            while j < n and j < i + width and s[j] in "0123456789abcdefABCDEF":
                j += 1
            if j == i:
                out.append("\\" + e)
            else:
                try:
                    out.append(chr(int(s[i:j], 16)))
                except (ValueError, OverflowError):
                    out.append("?")
                i = j
        elif e == "c" and i < n:
            out.append(chr(ord(s[i]) & 0x1F))
            i += 1
        else:
            out.append("\\" + e)
    return "".join(out)


def _json_body(text: str) -> str:
    """Every string value of a JSON document, one per line: the "body" of gh api --input (xreview dt#430 r2 #6) and
    the graphql "variables" a body can travel in (xreview #470 r1 #6). shaped() reads it line by line. "" if not JSON."""
    try:
        obj = json.loads(text)
    except ValueError:
        return ""
    out, stack = [], [obj]
    while stack and len(out) < 10000:
        o = stack.pop()
        if isinstance(o, str):
            out.append(o)
        elif isinstance(o, dict):
            stack += list(o.values())
        elif isinstance(o, list):
            stack += o
    return "\n".join(out)


# ── the decision ────────────────────────────────────────────────────────────────────────────────────────────────────

def key_paths() -> tuple[str, str | None]:
    """(the default key directory, the configured key file or None), both resolved."""
    default_dir = os.path.realpath(os.path.expanduser("~/.config/lead-stamp"))
    k = os.environ.get("LEAD_STAMP_KEY")
    return default_dir, (os.path.realpath(os.path.expanduser(k)) if k else None)


def touches_key(path: str, cwd: str) -> bool:
    d, k = key_paths()
    r = _resolve(path, cwd)
    return r == d or r.startswith(d + os.sep) or (k is not None and r == k)


def bash_touches_key(cmd: str, cwd: str, segs: list[list[str]] | None) -> bool:
    d, k = key_paths()
    if ".config/lead-stamp" in cmd or d in cmd or (k and (k in cmd or os.environ.get("LEAD_STAMP_KEY", "") in cmd)):
        return True
    # every word, from the segments AND the raw text (stripping env/assignments drops KEY=innocent: dt#430 r3 #5)
    raw = [_tokens(cmd) or []] + [_tokens(x) or [] for x in substitutions(cmd)]
    for s in list(segs or []) + raw:
        for w in s:   # a bare name resolves against the call's cwd (xreview dt#430 r2 #2)
            for cand in (w, w.partition("=")[2]):
                if not cand or len(cand) > 4096:
                    continue
                try:
                    if touches_key(cand, cwd):
                        return True
                except (OSError, ValueError):
                    continue
    return False



REDIRECTS = (">", ">>", ">|")


def _printed(base: str, args: list[str], assigned: dict, cmd: str) -> tuple[list[str], str]:
    """(the texts printf/echo ARGS can write, each arg and the whole output as bash builds it; why not, or '')."""
    vals, live = [], live_text(cmd)
    for a in args:
        if ansi_c_word(a, cmd):
            vals.append(bash_ansi_c(a[1:]))
        elif live_refs(a, live):
            e = expand(a, assigned)
            if e is None:   # a value expansion ($(date), $SHA from git rev-parse): judge the text around it
                e = benign_skeleton(a, assigned, _CTX.get("loops") or {}, cmd)
            if e is None:
                return [], (f"{base} writes an expansion the guard cannot read to the body file; write the text "
                            "with values only ($(date …), a hash) or literally")
            vals.append(e)
        else:
            vals.append(a)
    if base == "echo":
        while vals and re.fullmatch(r"-[neE]+", vals[0]):
            vals = vals[1:]
        whole = " ".join(vals)
        return vals + [whole, bash_ansi_c(whole)], ""
    fmt, rest = (bash_ansi_c(vals[0]), vals[1:]) if vals else ("", [])
    it = iter(rest)
    out = re.sub(r"%[-+ #0-9.]*[sbdqiuxXc]", lambda m: bash_ansi_c(next(it, "")) if m.group(0).endswith("b")
                 else next(it, ""), fmt)
    tail = list(it)
    return vals + [bash_ansi_c(v) for v in vals] + [out + "".join(tail), out + "\n".join(tail)], ""


def _dests(s: list[str]) -> tuple[list[str], int | None]:
    """(the files segment S writes: redirect targets, cp/mv/… destinations, tee and dd outputs; its first redirect)."""
    base = os.path.basename(s[0])
    dests, first_redirect = [], None
    for i, a in enumerate(s):
        if a in REDIRECTS and i + 1 < len(s):
            dests.append(s[i + 1])
            first_redirect = i if first_redirect is None else first_redirect
    if base in ("cp", "mv", "install", "ln", "rsync", "scp") and len(s) > 2:
        dests.append(s[-1])
    if base == "tee":
        dests += [a for a in s[1:] if not a.startswith("-")]
    if base == "dd":
        dests += [a[3:] for a in s[1:] if a.startswith("of=")]
    return dests, first_redirect


def _writes(s: list[str], target: str, assigned: dict) -> bool:
    """Whether segment S writes TARGET (resolved) in any of the run directories; an unknown destination counts."""
    if not s:
        return False
    dirs = _CTX.get("cwds") or [""]
    return any((e := expand(d, assigned)) is None or any(_resolve(e, c) == target for c in dirs)
               for d in _dests(s)[0])


def jq_inputs_why(args: list[str], segs: list[list[str]], assigned: dict, cmd: str) -> str:
    """Why jq's output (a JSON body) cannot be checked, '' when everything it is built from is read and unshaped: its
    literal arguments (--arg values, the filter), --rawfile/--slurpfile files and file operands, and, with no file
    operand, every printf/echo in the command (its stdin from a pipe; replay 2026-12-15: 8 merged-by JSON bodies)."""
    texts, i, operands, filt = [], 0, [], None
    loops = _CTX.get("loops") or {}
    while i < len(args):
        a = args[i]
        if a in ("--arg", "--argjson") and i + 2 < len(args):
            texts.append(args[i + 2])
            i += 3
            continue
        if a in ("--rawfile", "--slurpfile") and i + 2 < len(args):
            ft = file_text(args[i + 2], cmd, assigned, loops)
            if ft is None:
                return f"the body file is built by jq from {args[i + 2][:60]!r}, which the guard cannot read"
            texts.append(ft)
            i += 3
            continue
        if a == "<" and i + 1 < len(args):
            operands.append(args[i + 1])
            i += 2
            continue
        if a.startswith("-"):
            i += 1
            continue
        if filt is None:
            filt = a
            texts.append(a)
        else:
            operands.append(a)
        i += 1
    for f in operands:
        ft = file_text(f, cmd, assigned, loops)
        if ft is None:
            return f"the body file is built by jq from {f[:60]!r}, which the guard cannot read"
        texts.append(ft)
    if not operands and "-n" not in args and "--null-input" not in args:
        bare = bare_text(cmd)
        piped = len(re.findall(r"\|\s*(?:\S*/)?jq\b", bare))
        if not piped or piped != len(re.findall(r"\b(?:printf|echo)\b[^|;&\n]*\|\s*(?:\S*/)?jq\b", bare)):
            return ("the body file is built by jq from stdin the guard cannot read; pipe printf/echo straight into "
                    "jq, or use jq -n --arg/--rawfile")
        for s in segs:
            if s and os.path.basename(s[0]) in ("printf", "echo"):
                fr = _dests(s)[1]
                pt, why = _printed(os.path.basename(s[0]), s[1:fr] if fr is not None else s[1:], assigned, cmd)
                if why:
                    return why
                texts += pt
    live = live_text(cmd)
    for t in texts:
        if live_refs(t, live) and expand(t, assigned) is None:
            sk = benign_skeleton(t, assigned, loops, cmd)
            if sk is None:
                return "the body file is built by jq from an expansion the guard cannot read"
            t = sk
        if shaped(t) or shaped(_ansi_c(t)) or shaped(_json_body(t)):
            return "jq writes the stamp shape to the body file"
    return ""


def _body_shaped(t: str) -> bool:
    """T, as gh posts it, carries the stamp: as text, as $'…', in a JSON document's strings (--input, graphql
    variables) or in a graphql body:"…" literal (xreview #470 r2 #7)."""
    return (shaped(t) or shaped(_ansi_c(t)) or shaped(_json_body(t)) or any(shaped(b) for b in gql_bodies(t)))


def written_here(segs: list[list[str]], target: str, cwd: str | list[str], assigned: dict, cmd: str = "") -> str:
    """Why TARGET, a body file, cannot be checked as it is on disk: something in the same command writes it first
    (xreview #470 r1 #2: an existing innocent file overwritten before gh reads it). '' when nothing writes it, or only
    printf/echo (whose output the guard rebuilds and finds unshaped) or a here-document (read with the command text)."""
    for s in segs:
        if not s:
            continue
        base = os.path.basename(s[0])
        dests, first_redirect = _dests(s)
        dirs = cwd if isinstance(cwd, list) else [cwd]
        if not any((e := expand(d, assigned)) is None or any(_resolve(e, c) == target for c in dirs) for d in dests):
            continue
        if base in ("printf", "echo"):
            args = s[1:first_redirect] if first_redirect is not None else s[1:]
            texts, why = _printed(base, args, assigned, cmd)
            if why:
                return why
            if any(_body_shaped(t) for t in texts):
                return f"{base} writes the stamp shape to the body file"
            continue
        if base == "cat" and first_redirect is not None and not [
                a for a in s[1:first_redirect] if not a.startswith("-") and not a.startswith("<")]:
            # cat > f <<EOF: judge the here-document as gh will read the file, JSON and graphql included
            if _CTX.get("in_cat"):
                return "the body file is written by cat from its input"   # no here-document: re-entered
            _CTX["in_cat"] = True
            try:
                t = file_text(target, cmd, assigned, _CTX.get("loops") or {})
            finally:
                _CTX["in_cat"] = False
            if t is None:
                return "the body file is written by a here-document the guard cannot read"
            if _body_shaped(t):
                return "cat writes the stamp shape to the body file"
            continue
        if base == "jq":   # jq -n --arg b TEXT '{body:$b}' > f, or printf … | jq -Rs …: read what it is built from
            why = jq_inputs_why(s[1:first_redirect] if first_redirect is not None else s[1:], segs, assigned, cmd)
            if why:
                return why
            continue
        return f"the body file is written by {base} in the same command"
    return ""

def decide(payload: dict) -> tuple[str, str, str]:
    """('pass'|'block', message, logged text)."""
    tool = payload.get("tool_name") or ""
    session = payload.get("session_id") or ""
    cwd = payload.get("cwd") or ""
    ti = payload.get("tool_input") or {}

    def lead() -> bool:
        # the guard never takes the pane alone: a payload without a valid session id is not the lead (dt#430 r3 #6)
        try:
            if not session or not LS.SID.match(session):
                return False
            return LS.is_lead(session)
        except Exception:   # noqa: BLE001 — a check that cannot run is "not the lead"
            return False

    if tool == "Read":
        fp = str(ti.get("file_path") or "")
        if fp and touches_key(fp, cwd) and not lead():
            return "block", "the lead-stamp key is the lead's (by lead.session); only the lead reads it", fp
        return "pass", "", ""
    if tool != "Bash":
        return "pass", "", ""
    cmd = str(ti.get("command") or "")
    if not cmd:
        return "pass", "", ""
    bypass = bool(re.match(r"^\s*STAMP_GUARD_OK=1\s", cmd))
    segs = segments(cmd)
    assigned = _assignments(cmd)
    _CTX.clear()
    _CTX.update(src=_assign_src(cmd), cwds=[cwd], segs=segs or [], depth=0)
    _CTX["loops"] = _loops(cmd, assigned)
    # every directory the command may run in: the call's cwd and each cd target (xreview #470 r1 #1)
    cwds, cd_unknown = cd_dirs(segs or [], cwd, assigned)
    _CTX["cwds"] = cwds
    # (B): unparsable text that names the signer counts as running it (fail closed)
    signer = runs_signer(segs, cwds, assigned) if segs is not None else bool(
        re.search(r"(^|[^\w.-])lead-stamp(\s|$|[\"';|&)])", cmd))
    why_b = ""
    hit = SIGNERISH.search(cmd)
    if not signer and hit:   # a construct bash resolves and this parser does not (oracle eb161bd7)
        u = unsure(cmd, segs) or copies_signer(segs or [], assigned)
        if u:
            # name the text that matched: a path such as dt-stamp-oracle matches the *-stamp* pattern (Sen 23:57)
            why_b = (f"{u} in a command whose text matches the signer pattern ({hit.group(0)[:24]!r}: lead-stamp, "
                     "lead…st, or a *-stamp*/*_stamp*/$VARstamp word, paths included): the guard cannot tell whether "
                     "it runs the signer (fail closed). To proceed, run that construct in a separate call whose text "
                     "has no such word (for a path, cd into it in an earlier call and use relative paths)")
    touches = any(bash_touches_key(cmd, c, segs) for c in cwds)
    # after a cd the guard cannot resolve, only a RELATIVE key-like path can land in the key directory
    rel_keyish = any(KEYISH.search(w) and not re.match(r"^(?:[A-Za-z_][A-Za-z0-9_]*=)?(?:/|~|\$HOME\b|\$\{HOME\})", w)
                     for w in qwords(cmd) if not re.search(r"\s", w))   # K=~/.config/… is absolute too (replay r2)
    if not signer and not why_b and not touches and cd_unknown and rel_keyish:
        why_b = ("a cd the guard cannot resolve, in a command that names a key-like path (fail closed). "
                 "To proceed, cd to a literal path (no $VAR, no glob)")
    qw, loops = qwords(cmd), _loops(cmd, assigned)
    if not signer and not why_b and not touches:
        for c in cwds:
            k = key_by_expansion(cmd, c, segs, qw, loops)
            if k:
                why_b = f"{k} (fail closed). {fix_hint(k)}"
                break
    if not signer and not why_b and not touches:
        k = tree_reads_key(segs, cwd, assigned, loops)
        if k:
            why_b = f"{k} (fail closed). {fix_hint(k)}"
    if not signer and not why_b and not touches:
        k = loop_cmd_word(segs or [], assigned, loops, cmd, cwds)
        if k:
            why_b = (f"{k}: it may run the signer (fail closed). To proceed, write the command name literally, or "
                     "loop over at most 64 literal words")
    if (signer or why_b or touches) and not lead():
        if bypass:
            return "pass", "bypass=STAMP_GUARD_OK=1 (B)", cmd
        return "block", (f"{why_b}. " if why_b else "") + ALLOWED_B, cmd
    # (A): every comment post, whoever runs it, signer or not in the same command
    posts = [p for s in (segs or []) if (p := gh_post(s) or curl_post(s))]
    if segs is None and re.search(r"\b(?:gh|curl)\b.*(?:comment|review|graphql)", cmd, re.S):
        posts = [("unparsed", [])]
    if not posts and POSTISH.search(code_text(cmd)):
        u = unsure(cmd, segs, stdin_shell_only=True)
        if u:   # gh from a variable, an alias, a function, a shell reading stdin: the post cannot be read
            posts = [("unsure", [u])]
    if not posts:
        return "pass", "", ""
    hit, unread, why_a = "", [], ""
    live = live_text(cmd)
    if shaped(cmd):
        hit = "the command text"
    elif any(shaped(v) or shaped(_ansi_c(v)) for v in map(blank_subs, assigned_values(cmd))):
        hit = "a variable assigned in the command"   # parked in $b, posted as --body "$b" (xreview #470 r1 #2)
    for kind, args in posts:
        if kind == "unparsed":
            continue
        if kind == "unsure":
            why_a = why_a or f"{args[0]} in a command that posts a comment"
            continue
        texts, files, stdin = bodies(kind, args)
        for t in texts:
            if hit:
                break
            if shaped(t) or shaped(_ansi_c(t)) or any(shaped(b) for b in gql_bodies(t)) or shaped(_json_body(t)):
                hit = "the inline body"
            elif ansi_c_word(t, cmd):
                continue   # $'…': shlex leaves the $ and drops the quotes; the text is read above (suite r4#1)
            else:
                refs = live_refs(t, live)
                if not refs:
                    continue   # every $ in it is literal ('The fee is $5.': xreview #470 r1 #5)
                e = None if any(r in ("$(", "`") for r in refs) else expand(t, assigned)
                if e is None:
                    skel = benign_skeleton(t, assigned, loops, cmd)
                    if skel is None:
                        why_a = why_a or "the body comes from an expansion the guard cannot read"
                    elif (shaped(skel) or shaped(_ansi_c(skel)) or any(shaped(b) for b in gql_bodies(skel))
                          or shaped(_json_body(skel))):
                        hit = "the inline body, around its expansions"
                elif (shaped(e) or shaped(_ansi_c(e)) or any(shaped(b) for b in gql_bodies(e))
                      or shaped(_json_body(e))):
                    hit = "the inline body, expanded"   # a known value is read, not trusted (xreview #470 r1 #2)
        for f in files:
            if hit:
                break
            e = expand(f, assigned)
            if e is None:
                why_a = why_a or (f"the body file {f[:60]!r} is named through an expansion the guard cannot "
                                  "resolve; name its path literally (-F body=@/full/path.md or --body-file "
                                  "/full/path.md, no $VAR in it), or assign the variable a literal value in "
                                  "this same command")
                continue
            found = False
            for r in dict.fromkeys(_resolve(e, c) for c in cwds):   # after a cd, gh reads it from the new directory
                # written in this command first, existing or not (xreview #470 r1 #2): the disk copy would be stale
                w = written_here(segs or [], r, cwds, assigned, cmd)
                if w:
                    why_a, found = why_a or w, True
                    continue
                try:   # a FIFO or a device would hang the guard into its timeout fallback (xreview #470 r1 #3)
                    st = os.stat(r)
                except OSError:
                    continue
                found = True
                if not stat.S_ISREG(st.st_mode):
                    why_a = why_a or f"the body file {f[:60]!r} is not a regular file"
                    continue
                try:
                    fd = os.open(r, os.O_RDONLY | os.O_NONBLOCK)
                    with os.fdopen(fd, "rb") as fh:
                        data = fh.read(MAX_BODY + 1)
                except OSError:
                    why_a = why_a or f"the body file {f[:60]!r} cannot be read"
                    continue
                text = data.decode("utf-8", "replace")
                if (len(data) > MAX_BODY or shaped(text) or shaped(_json_body(text))
                        or any(shaped(b) for b in gql_bodies(text))):
                    hit = r
                    break
            if not found:
                unread.append(f)
        if not hit and stdin:
            if bypass:
                return "pass", "bypass=STAMP_GUARD_OK=1 (A, stdin)", cmd
            return "block", ("a comment body from stdin cannot be read before it is posted; write the body to a file "
                             "and post it with -F body=@<file> (or --body-file <file>)"), cmd
    if hit:
        if bypass:
            return "pass", "bypass=STAMP_GUARD_OK=1 (A)", cmd
        return "block", (f"this comment ({hit}) carries the lead's stamp or ruling shape, and a hand-typed one is "
                         f"unsigned. {ALLOWED_A}"), cmd
    if why_a:
        if bypass:
            return "pass", "bypass=STAMP_GUARD_OK=1 (A, unsure)", cmd
        return "block", (f"{why_a}, so it cannot be checked for the stamp shape (fail closed). Write the body to a "
                         "file first and post it with -F body=@<file> (or --body-file <file>) in a later call"), cmd
    if unread:
        return "pass", f"note: body file(s) not read (not there yet?): {', '.join(unread)[:200]}", ""
    return "pass", "", ""


def mode() -> str:
    try:
        with open(CFG) as fh:
            m = (json.load(fh).get("stampguard") or {}).get("mode")
    except (OSError, ValueError, AttributeError):
        m = None
    return m if m in ("warn", "off") else "enforce"


def note(why: str, text: str) -> None:
    flat = re.sub(r"[\n\r\t]", " ", text)[:300]
    line = f"{time.strftime('%F %T')} stamp-guard ALLOWED {why} cmd={flat}\n"
    try:
        os.makedirs(os.path.dirname(LOG), exist_ok=True)
        with open(LOG, "a") as fh:
            fh.write(line)
    except OSError:
        sys.stderr.write(line)


def main() -> int:
    try:
        payload = json.loads(sys.stdin.read() or "{}")
        if not isinstance(payload, dict):
            raise ValueError("not an object")
    except ValueError:
        return 9   # the shell half decides: fail closed when the raw text names the signer or the key
    verdict, msg, text = decide(payload)
    if verdict == "pass":
        if msg.startswith("bypass="):
            note(msg, text)
        elif msg.startswith("note:"):
            print(f"⚠ DREAMTEAM STAMP GUARD — {msg[6:]}; the command text was checked", file=sys.stderr)
        return 0
    m = mode()
    if m == "off":
        note("bypass=stampguard.mode=off", text)
        return 0
    if m == "warn":
        note("WOULD-BLOCK mode=warn", text)
        print(f"⚠ DREAMTEAM STAMP GUARD (warn mode, not blocking) — {msg}", file=sys.stderr)
        return 0
    print(f"🛑 DREAMTEAM STAMP GUARD — {msg}", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
