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

import importlib.machinery
import importlib.util
import json
import os
import re
import shlex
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


def strip_heredocs(cmd: str) -> str:
    """CMD without its here-document bodies: they are data, not commands (shaped() still reads the whole text)."""
    out, lines, i = [], cmd.split("\n"), 0
    while i < len(lines):
        out.append(lines[i])
        ends = [m.group(2) for m in HEREDOC.finditer(lines[i])]
        i += 1
        for end in ends:
            while i < len(lines) and lines[i].strip() != end:
                i += 1
            i += 1
    return "\n".join(out)


def _tokens(cmd: str) -> list[str] | None:
    # $( and backticks open a nested command: make them separators, so the nested command word is a command word
    flat = cmd.replace("$(", " ( ").replace("`", " ; ")
    try:
        lex = shlex.shlex(flat, posix=True, punctuation_chars=";&|()\n")
        lex.whitespace = " \t\r"
        lex.whitespace_split = True
        lex.commenters = ""
        return list(lex)
    except ValueError:
        return None


def substitutions(cmd: str) -> list[str]:
    """The text of every $( … ) and ` … ` in CMD, nested ones too: inside double quotes they still run."""
    out, i = [], 0
    while i < len(cmd):
        if cmd.startswith("$(", i):
            depth, j = 1, i + 2
            while j < len(cmd) and depth:
                depth += {"(": 1, ")": -1}.get(cmd[j], 0)
                j += 1
            inner = cmd[i + 2:j - 1] if not depth else cmd[i + 2:]
            out.append(inner)
            out.extend(substitutions(inner))
            i = j
        elif cmd[i] == "`":
            j = cmd.find("`", i + 1)
            out.append(cmd[i + 1:j] if j > 0 else cmd[i + 1:])
            i = j + 1 if j > 0 else len(cmd)
        else:
            i += 1
    return out


def segments(cmd: str, depth: int = 0) -> list[list[str]] | None:
    """Simple commands of CMD, wrappers and assignments stripped; bash -c / sh -c / eval bodies and $( ) / backtick
    substitutions split in turn. None when the text cannot be tokenised (unbalanced quotes)."""
    cmd = strip_heredocs(cmd)
    toks = _tokens(cmd)
    if toks is None:
        return None
    extra = []
    if depth < 4:
        for sub in substitutions(cmd):
            inner = segments(sub, depth + 1)
            if inner is None:
                return None
            extra.extend(inner)
    out, cur = [], []
    for t in toks + [";"]:
        if t in SEPARATORS or (t and set(t) <= set(";&|()\n")):
            if cur:
                out.append(cur)
            cur = []
        else:
            cur.append(t)
    done = []
    for seg in out:
        i = 0
        while i < len(seg):
            w = seg[i]
            if re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", w):
                i += 1
            elif os.path.basename(w) in WRAPPERS:
                i += 1
                while i < len(seg) and (seg[i].startswith("-") or re.fullmatch(r"[0-9.]+[smhd]?", seg[i])
                                        or re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", seg[i])):
                    i += 1 + (seg[i] in ("-n", "-c", "-u", "-s", "-k", "-g", "-C"))
            else:
                break
        seg = seg[i:]
        if not seg:
            continue
        base = os.path.basename(seg[0])
        if depth < 4 and (INTERPRETERS.match(base) or base == "eval"):
            if base == "eval":
                inner = segments(" ".join(seg[1:]), depth + 1)
            elif "-c" in seg[1:]:
                j = seg.index("-c", 1)
                inner = segments(seg[j + 1], depth + 1) if j + 1 < len(seg) else []
            else:   # python3 [-I] script …, bash script …: the script is the command word
                rest = [a for a in seg[1:] if not a.startswith("-")]
                inner = [rest] if rest else []
            if inner is None:
                return None
            done.extend(inner)
            done.append(seg)
            continue
        done.append(seg)
    return done + extra


def runs_signer(segs: list[list[str]]) -> bool:
    return any(os.path.basename(s[0]) == "lead-stamp" for s in segs if s)


def gh_post(seg: list[str]) -> tuple[str, list[str]] | None:
    """('api'|'comment', args) when SEG posts a comment with gh, else None."""
    if not seg or os.path.basename(seg[0]) != "gh":
        return None
    a, i = seg[1:], 0
    while i < len(a) and a[i].startswith("-"):   # global flags before the subcommand: -R o/r, --repo o/r, --repo=o/r
        i += 1 if "=" in a[i] else 2
    a = a[i:]
    if a[:1] == ["api"] and any("comments" in x for x in a[1:]):
        return "api", a[1:]
    if a[:2] in (["pr", "comment"], ["issue", "comment"], ["pr", "review"]):
        return "comment", a[2:]
    return None


def bodies(kind: str, args: list[str]) -> tuple[list[str], list[str], bool]:
    """(inline texts, named files, from stdin) of one gh post."""
    texts, files, stdin = [], [], False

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
    for s in segs or []:
        for w in s:
            if "/" in w or w.startswith(("~", ".")) or w.startswith("id_"):
                try:
                    if touches_key(w, cwd):
                        return True
                except (OSError, ValueError):
                    continue
    return False


def decide(payload: dict) -> tuple[str, str, str]:
    """('pass'|'block', message, logged text)."""
    tool = payload.get("tool_name") or ""
    session = payload.get("session_id") or ""
    cwd = payload.get("cwd") or ""
    ti = payload.get("tool_input") or {}

    def lead() -> bool:
        try:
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
    # (B): unparsable text that names the signer counts as running it (fail closed)
    signer = runs_signer(segs) if segs is not None else bool(
        re.search(r"(^|[^\w.-])lead-stamp(\s|$|[\"';|&)])", strip_heredocs(cmd)))
    if (signer or bash_touches_key(cmd, cwd, segs)) and not lead():
        if bypass:
            return "pass", "bypass=STAMP_GUARD_OK=1 (B)", cmd
        return "block", ALLOWED_B, cmd
    # (A): every comment post, whoever runs it, signer or not in the same command
    posts = [p for s in (segs or []) if (p := gh_post(s))]
    if segs is None and re.search(r"\bgh\b.*\bcomment", cmd, re.S):
        posts = [("unparsed", [])]
    if not posts:
        return "pass", "", ""
    hit, unread = "", []
    if shaped(cmd):
        hit = "the command text"
    for kind, args in posts:
        if kind == "unparsed":
            continue
        texts, files, stdin = bodies(kind, args)
        if not hit and any(shaped(t) for t in texts):
            hit = "the inline body"
        for f in files:
            if hit:
                break
            r = _resolve(f, cwd)
            try:
                with open(r, "rb") as fh:
                    data = fh.read(MAX_BODY + 1)
            except OSError:
                unread.append(f)
                continue
            if len(data) > MAX_BODY or shaped(data.decode("utf-8", "replace")):
                hit = r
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
