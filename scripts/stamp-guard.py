#!/usr/bin/env python3
"""dreamteam — STAMP GUARD, the decision half (scripts/stamp-guard.sh is the PreToolUse(Bash|Read) entry).

The speed bump in front of the lead's signed stamp (Sen 2026-12-15 12:03; TOOLING-FRICTION rows 476 and 571). Every
lane posts to GitHub as the same user, and lanes posted the lead's stamp shape "xreview: MERGE · <model> · rounds N ·
<sha>" by accident five times. scripts/lead-stamp now signs the stamp, and the infra-PR gate counts only a signed one;
this hook stops the accident before it is posted.

WHAT IT BLOCKS (exit 2, one line naming the allowed form):
  (A) anyone posting a GitHub comment (gh [-R o/r] api …/comments, gh pr|issue comment, gh pr review) whose body has a
      line in the stamp shape ("xreview: <OUTCOME>" at a line start) or starting "Lead ruling (Sen". Lines are read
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
WRAPPERS = {"env", "sudo", "nice", "ionice", "timeout", "command", "exec", "nohup", "stdbuf", "time"}
INTERPRETERS = re.compile(r"^(?:python[0-9.]*|bash|sh|dash|zsh)$")
SEPARATORS = {";", "&&", "||", "|", "&", "(", ")", "\n", "|&", ";;"}
MAX_BODY = 4 << 20
ALLOWED_A = ("The lead posts it with scripts/lead-stamp <owner/repo#N> (or --ruling <id> --text-file <f>); a lane posts "
             "'xreview log (lane <name>) round N (head <sha>)' with the VERDICT line verbatim")
ALLOWED_B = ("scripts/lead-stamp and its key are the lead's (by lead.session); a lane posts its round as "
             "'xreview log (lane <name>) round N (head <sha>)' with the VERDICT line verbatim")


class _LeadStamp:
    """scripts/lead-stamp as a module, loaded on first use (a Read of an ordinary file never needs it)."""
    mod = None

    def __getattr__(self, name):
        if _LeadStamp.mod is None:
            loader = importlib.machinery.SourceFileLoader("lead_stamp", os.path.join(ROOT, "scripts", "lead-stamp"))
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
        if STAMP.match(p) or RULING.match(p):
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


def runs_signer(segs: list[list[str]], cwds: list[str] | None = None) -> bool:
    """A segment's command word is the signer by name, or resolves to it: a path (./x, bin/x) or a PATH lookup whose
    realpath is a lead-stamp (a symlink made earlier: xreview #470 r1 #1)."""
    for s in segs:
        if not s:
            continue
        w = s[0]
        if os.path.basename(w) == "lead-stamp":
            return True
        if not w or w in KEYWORDS or re.search(r"[$`*?\[]", w):
            continue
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
            continue
        e = expand(os.path.expanduser(t) if t.startswith("~") else t, assigned)
        if e is None or re.search(r"[*?\[]", e):
            unknown = True
            continue
        e = os.path.expanduser(e)
        dirs += [_resolve(e, d) for d in list(dirs)][:8]
        dirs = list(dict.fromkeys(dirs))[:16]
    return dirs, unknown


# ── where the text alone cannot say what bash runs (the bash oracle, Flow eb161bd7; Sen 15:11: fail CLOSED) ────────
# Each finding below came from tests/oracle-stamp-guard.py: bash ran the signer, opened the key or posted a stamp while
# the guard passed. The guard does not model these constructs; it blocks them when the same text also names what is
# guarded (the signer, the key, a comment post), and stays out of the way otherwise.
SIGNERISH = re.compile(r"lead\W{0,3}st|[-_/$'\"]stamp\b|lead-stamp", re.I)
POSTISH = re.compile(r"comment|review|graphql", re.I)
# a PATH toward the key: the config dir, the key's name, or a lead-stamp-like DIRECTORY (a / follows), never the bare
# word: '$(scripts/lead-stamp …)' in single quotes or a quoted here-document is text (suite r2#3, r2#4, r3#4)
KEYISH = re.compile(r"\.config|lead\W{0,3}st[^\s/]*/|id_ed25519")
EXPANDS = re.compile(r"[$`*?\[\]{}\\]")
FUNCDEF = re.compile(r"(?:^|[\s;&|({])(?:function\s+[\w.-]+|[\w.-]+\s*\(\s*\)\s*[{(])")
# programs that read a directory tree: given an ancestor of the key directory, they open the key
RECURSIVE = {"cp", "scp", "rsync", "tar", "zip", "7z", "grep", "egrep", "fgrep", "rg", "ag", "find", "fd", "du",
             "tree", "rm", "mv", "chmod", "chown", "chgrp", "setfacl", "restic", "borg", "rclone", "duplicity"}


def unsure(cmd: str, segs: list[list[str]] | None, stdin_shell_only: bool = False) -> str:
    """Why bash's choice of what runs cannot be read from CMD, or ''. STDIN_SHELL_ONLY: the subset that can hide a
    command anywhere (used for posts, where loops and xargs over file names are common and harmless)."""
    if segs is None:
        return "text the guard cannot tokenise"
    if "<(" in cmd or ">(" in cmd:
        return "a process substitution"
    if FUNCDEF.search(cmd):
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
    for t in _tokens(cmd) or []:
        m = re.match(r"^([A-Za-z_][A-Za-z0-9_]*)=(.*)$", t, re.S)
        if m:
            v = m.group(2)
            out[m.group(1)] = None if re.search(r"[$`]", v) else (os.path.expanduser(v) if v.startswith("~") else v)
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


def key_by_expansion(cmd: str, cwd: str, segs: list[list[str]] | None) -> str:
    """Why CMD reaches the key in a way the literal check misses, or ''."""
    assigned = _assignments(cmd)
    words = [w for s in list(segs or []) + [_tokens(cmd) or []] for w in s]
    for w in words:
        for cand in (w, w.partition("=")[2]):
            if not cand or len(cand) > 4096:
                continue
            e = expand(os.path.expanduser(cand) if cand.startswith("~") else cand, assigned)
            if e is None:
                if KEYISH.search(cand):
                    return f"a key-like path through an expansion the guard cannot resolve ({cand[:60]!r})"
                continue
            e = os.path.expanduser(e)
            if e != cand and touches_key(e, cwd):
                return f"{cand[:60]!r} expands to the key"
            if re.search(r"[*?\[{]", e):
                if "{" in e and KEYISH.search(e):
                    return f"a brace expansion near the key ({cand[:60]!r})"
                g = glob_names_key(e, cwd)
                if g == "matches":
                    return f"the glob {cand[:60]!r} matches the key"
                if g == "wide":
                    return (f"the glob {cand[:60]!r} is too wide to check inside the hook (over {GLOB_ENTRY_BUDGET} "
                            f"entries or {GLOB_SECONDS:g} s); narrow it")
    for s in segs or []:
        if not s:
            continue
        base = os.path.basename(s[0])
        rec = base in RECURSIVE or (base == "ls" and any(re.match(r"^-[A-Za-z]*R", a) for a in s[1:]))
        if not rec:
            continue
        for a in s[1:]:
            e = expand(os.path.expanduser(a), assigned) if not a.startswith("-") else None
            if e and _ancestor(_resolve(e, cwd)):
                return f"{base} over {a[:60]!r}, which holds the key directory"
    return ""


def gh_post(seg: list[str]) -> tuple[str, list[str]] | None:
    """('api'|'comment', args) when SEG posts a comment with gh, else None."""
    if not seg or os.path.basename(seg[0]) != "gh":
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
            if e is None:
                return [], f"{base} writes an expansion the guard cannot read to the body file"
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


def written_here(segs: list[list[str]], target: str, cwd: str | list[str], assigned: dict, cmd: str = "") -> str:
    """Why TARGET, a body file, cannot be checked as it is on disk: something in the same command writes it first
    (xreview #470 r1 #2: an existing innocent file overwritten before gh reads it). '' when nothing writes it, or only
    printf/echo (whose output the guard rebuilds and finds unshaped) or a here-document (read with the command text)."""
    for s in segs:
        if not s:
            continue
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
        dirs = cwd if isinstance(cwd, list) else [cwd]
        if not any((e := expand(d, assigned)) is None or any(_resolve(e, c) == target for c in dirs) for d in dests):
            continue
        if base in ("printf", "echo"):
            args = s[1:first_redirect] if first_redirect is not None else s[1:]
            texts, why = _printed(base, args, assigned, cmd)
            if why:
                return why
            if any(shaped(t) or shaped(_ansi_c(t)) for t in texts):
                return f"{base} writes the stamp shape to the body file"
            continue
        if base == "cat" and first_redirect is not None and not [
                a for a in s[1:first_redirect] if not a.startswith("-") and not a.startswith("<")]:
            continue   # cat > f <<EOF: the here-document is in the command text, which is read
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
    # every directory the command may run in: the call's cwd and each cd target (xreview #470 r1 #1)
    cwds, cd_unknown = cd_dirs(segs or [], cwd, assigned)
    # (B): unparsable text that names the signer counts as running it (fail closed)
    signer = runs_signer(segs, cwds) if segs is not None else bool(
        re.search(r"(^|[^\w.-])lead-stamp(\s|$|[\"';|&)])", cmd))
    why_b = ""
    if not signer and SIGNERISH.search(cmd):   # a construct bash resolves and this parser does not (oracle eb161bd7)
        u = unsure(cmd, segs) or copies_signer(segs or [], assigned)
        if u:
            why_b = f"{u} in a command that names the signer: the guard cannot tell whether it runs (fail closed)"
    touches = any(bash_touches_key(cmd, c, segs) for c in cwds)
    if not signer and not why_b and not touches and cd_unknown and KEYISH.search(cmd):
        why_b = "a cd the guard cannot resolve, in a command that names a key-like path (fail closed)"
    if not signer and not why_b and not touches:
        for c in cwds:
            k = key_by_expansion(cmd, c, segs)
            if k:
                why_b = f"{k} (fail closed)"
                break
    if (signer or why_b or touches) and not lead():
        if bypass:
            return "pass", "bypass=STAMP_GUARD_OK=1 (B)", cmd
        return "block", (f"{why_b}. " if why_b else "") + ALLOWED_B, cmd
    # (A): every comment post, whoever runs it, signer or not in the same command
    posts = [p for s in (segs or []) if (p := gh_post(s) or curl_post(s))]
    if segs is None and re.search(r"\b(?:gh|curl)\b.*(?:comment|review|graphql)", cmd, re.S):
        posts = [("unparsed", [])]
    if not posts and POSTISH.search(cmd):
        u = unsure(cmd, segs, stdin_shell_only=True)
        if u:   # gh from a variable, an alias, a function, a shell reading stdin: the post cannot be read
            posts = [("unsure", [u])]
    if not posts:
        return "pass", "", ""
    hit, unread, why_a = "", [], ""
    live = live_text(cmd)
    if shaped(cmd):
        hit = "the command text"
    elif any(shaped(v) or shaped(_ansi_c(v)) for v in assigned_values(cmd)):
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
                    why_a = why_a or "the body comes from an expansion the guard cannot read"
                elif (shaped(e) or shaped(_ansi_c(e)) or any(shaped(b) for b in gql_bodies(e))
                      or shaped(_json_body(e))):
                    hit = "the inline body, expanded"   # a known value is read, not trusted (xreview #470 r1 #2)
        for f in files:
            if hit:
                break
            e = expand(f, assigned)
            if e is None:
                why_a = why_a or f"the body file {f[:60]!r} is named through an expansion the guard cannot resolve"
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
