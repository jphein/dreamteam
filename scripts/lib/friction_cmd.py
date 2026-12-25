#!/usr/bin/env python3
"""friction_cmd.py: the exact command a guard blocked, made fit for ONE cell of a public table row.

    friction_cmd.py text <command>      the command as an argument
    friction_cmd.py file <path|->       the command from a file, or stdin for '-' (heredocs, several lines)

Prints the encoded command on one line (UTF-8) and exits 0; exits 22 with one line on stderr for an empty command, an
unreadable file, a file over 1 MiB, or bad arguments. Called by scripts/friction-row.sh (--cmd, --cmd-file) as
`python3 -I -B`.

In order:
  1. redact (this repository is PUBLIC): a private key block; the user:password of a URL; known token shapes (GitHub,
     GitLab, Slack, OpenAI-style sk-, AWS access key ids, Google API keys, JWTs); the value after an Authorization
     header's scheme and after "Bearer"; `-u/--user name:pass`; the value of `--password/--token/--secret/--api-key…`
     flags and of `KEY=value` / `key: value` where the key names a password, secret, token, api key, access key,
     private key, client secret or credential (a `$VAR` or `$(…)` value is kept: it names the secret, it is not it);
     e-mail addresses; RFC 1918 and loopback IPv4 addresses; hex runs of 32 or more (a 40-hex git object id is kept);
     base64-like runs of 32 or more that mix upper case, lower case and digits. Each becomes [REDACTED].
  2. /home/<user> becomes ~ (and /Users/<user> too).
  3. CR LF and a bare CR become LF, a tab a space, any other control character \\xNN; leading and trailing blank lines go.
  4. "fixed:", "due:" and "closed:" (whole words) are written "fixed\\:" and so on, so the command can never read as one of
     the ledger's marks (friction-row.sh --count, --dated, --closed match those shapes anywhere in a row).
  5. every '|' is escaped so GitHub cannot split a cell there (it counts backslash parity: a '|' after an EVEN run of
     backslashes is a cell break): k backslashes and a '|' become 2k+1 backslashes and the '|' ('|' -> '\\|', '\\|' ->
     '\\\\\\|'). Decoding is the reverse: m backslashes before a '|' (always odd) are (m-1)/2 of them and a '|'.
  6. each line break becomes '⏎' (one row is one line).
  7. capped at 600 characters, then '…[cut: N more characters]'. The cut comes after the redaction, never before it.

What it cannot catch: a secret with no recognisable shape or key name (a bare password argument, `sshpass -p x`, a
value under a key name not listed above, a secret split across quotes or variables), a 40-hex secret (kept as a git
id), a short token, and personal data that is not an e-mail or a private address (names, street addresses, a public
IP). friction-row.sh runs gitleaks over the finished row when gitleaks is on PATH and refuses the row when it flags
anything; without gitleaks this redactor is the only check. A literal '⏎' in the command reads back as a line break.
"""
import os
import re
import sys

CAP = 600
MAX_BYTES = 1 << 20
R = "[REDACTED]"

PEM = re.compile(r"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----.*?(?:-----END [A-Z0-9 ]*PRIVATE KEY-----|\Z)", re.S)
URL_USERINFO = re.compile(r"(\b[A-Za-z][A-Za-z0-9+.-]*://)[^/\s@:'\"]+:[^/\s@'\"]+@")
TOKENS = re.compile(
    r"\b(?:gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|glpat-[A-Za-z0-9_-]{20,}"
    r"|xox[abposr]-[A-Za-z0-9-]{10,}|sk-[A-Za-z0-9_-]{20,}|(?:AKIA|ASIA)[A-Z0-9]{16}|AIza[0-9A-Za-z_-]{35}"
    r"|eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{5,})")
AUTH_HEADER = re.compile(r"(?i)(authorization:\s*(?:(?:bearer|basic|token|digest)\s+)?)([^\s'\"]+)")
BEARER = re.compile(r"(?i)\b(bearer\s+)([A-Za-z0-9._~+/=-]{8,})")
USER_FLAG = re.compile(r"(\s(?:-u|--user)(?:\s+|=))(['\"]?)([^\s'\":]+:[^\s'\"]+)")
SECRET_FLAG = re.compile(
    r"(?i)(--(?:password|passwd|pass|token|secret|api-key|apikey|access-key|client-secret|auth-token)(?:\s+|=))"
    r"(['\"]?)([^\s'\"]+)")
KEYWORDS = r"(?:pass(?:word|wd)?|pwd|secret|token|api[_-]?key|apikey|access[_-]?key|private[_-]?key|credential)"
KEY_VALUE = re.compile(r"(?i)(\b[A-Za-z0-9_.-]*" + KEYWORDS + r"[A-Za-z0-9_.-]*['\"]?\s*[=:]\s*)(['\"]?)([^\s'\"&;|,}]+)")
EMAIL = re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}")
PRIVATE_IP = re.compile(
    r"(?<![0-9.])(?:10\.[0-9]{1,3}|127\.[0-9]{1,3}|192\.168|172\.(?:1[6-9]|2[0-9]|3[01]))\.[0-9]{1,3}\.[0-9]{1,3}(?![0-9])")
HEX = re.compile(r"(?<![0-9A-Za-z])[0-9a-fA-F]{32,}(?![0-9A-Za-z])")
# '=' only as trailing padding: inside the run it would join NAME=value pairs into one "base64" word
B64 = re.compile(r"(?<![A-Za-z0-9+_-])[A-Za-z0-9+_-]{32,}={0,2}(?![A-Za-z0-9+_=-])")
HOME = re.compile(r"(?<![\w./~-])/(?:home|Users)/[^/\s'\";|&)<>]+")
MARKWORD = re.compile(r"\b(fixed|due|closed):")


def keep_or_redact(m, group=3):
    """A value that is a $VAR or $(…) names the secret, it is not it; an already redacted value stays as it is."""
    v = m.group(group)
    if v.startswith("$") or v.startswith(R):
        return m.group(0)
    return m.group(0)[: m.start(group) - m.start(0)] + R + m.group(0)[m.end(group) - m.start(0):]


def b64_sub(m):
    s = m.group(0)
    if re.search(r"[A-Z]", s) and re.search(r"[a-z]", s) and re.search(r"[0-9]", s):
        return R
    return s


def redact(s):
    s = PEM.sub(R, s)
    s = URL_USERINFO.sub(lambda m: m.group(1) + R + "@", s)
    s = TOKENS.sub(R, s)
    s = AUTH_HEADER.sub(lambda m: keep_or_redact(m, 2), s)
    s = BEARER.sub(lambda m: keep_or_redact(m, 2), s)
    s = USER_FLAG.sub(keep_or_redact, s)
    s = SECRET_FLAG.sub(keep_or_redact, s)
    s = KEY_VALUE.sub(keep_or_redact, s)
    s = EMAIL.sub(R, s)
    s = PRIVATE_IP.sub(R, s)
    s = HEX.sub(lambda m: m.group(0) if len(m.group(0)) == 40 else R, s)
    s = B64.sub(b64_sub, s)
    return s


PIPE_RUN = re.compile(r"(\\*)\|")   # a '|' and the run of backslashes before it (rule 5)


def control(ch):
    return ch if ch == "\n" else ("\\x%02x" % ord(ch))


def encode(raw):
    s = raw.replace("\r\n", "\n").replace("\r", "\n")
    s = redact(s)
    s = HOME.sub("~", s)
    s = s.replace("\t", " ")
    s = re.sub(r"[\x00-\x1f\x7f]", lambda m: control(m.group(0)), s)
    s = s.strip(" \n")
    if not s:
        return None
    s = MARKWORD.sub(lambda m: m.group(1) + "\\:", s)
    s = PIPE_RUN.sub(lambda m: "\\" * (2 * len(m.group(1)) + 1) + "|", s)
    s = s.replace("\n", "⏎")
    if len(s) > CAP:
        s = s[:CAP] + "…[cut: %d more characters]" % (len(s) - CAP)
    return s


def die(msg):
    sys.stderr.write("friction-row: %s\n" % msg)
    sys.exit(22)


def main(argv):
    if len(argv) != 3 or argv[1] not in ("text", "file"):
        die("friction_cmd.py text <command> | file <path|->")
    if argv[1] == "text":
        raw = os.fsencode(argv[2])
    elif argv[2] == "-":
        raw = sys.stdin.buffer.read(MAX_BYTES + 1)
    else:
        p = argv[2]
        if os.path.islink(p) or not os.path.isfile(p):
            die("the command file %s is not a regular file" % p)
        try:
            with open(p, "rb") as f:
                raw = f.read(MAX_BYTES + 1)
        except OSError as e:
            die("the command file cannot be read (%s)" % e.strerror)
    if len(raw) > MAX_BYTES:
        die("the command file is over 1 MiB: keep the command that was blocked, not its output")
    out = encode(raw.decode("utf-8", errors="replace"))
    if out is None:
        die("an empty command: give the exact command that was blocked, or --cmd-lost '<reason>'")
    sys.stdout.buffer.write(out.encode("utf-8") + b"\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
