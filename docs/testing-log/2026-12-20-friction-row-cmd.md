# 2026-12-20: friction-row.sh keeps the command a guard blocked (`cmd:` field)

**The order:** the lead's ruling on 2026-12-20 ("the lesson is a mechanism"): three TOOLING-FRICTION rows about guard
misfires (2026-12-19 00:22, 00:42, 07:30) were closed "not reproducible" because none kept the exact blocked command; the
two that kept enough text (a commit message in git history, a named file pair) reproduced in minutes.

**The rule now:**
- A NEW row whose tool cell matches `/guard|hook/` (any case) is refused (22, nothing sent) unless it carries a `cmd:`
  field. Three ways to give it, with the three-argument form only (each other combination is 22 before any call):
  `--cmd '<command>'`, `--cmd-file <file|->` (a regular file, not a symlink, at most 1 MiB, or stdin; the path for
  heredocs and several lines), `--cmd-lost '<reason>'` (writes `cmd: lost (<reason>)`, so the gap shows on the row;
  the reason has the `--closed` reason's limits: one line, no `|` or `;`, trimmed, not empty, 200 at most).
- In a `--row-file`, each row whose tool cell (the second) names a guard or hook must hold `cmd: <something>` itself;
  the refusal names the line. The rule reads the tool cell only.
- The command is appended to the what-happened cell as `; cmd: <encoded>`, encoded by `scripts/lib/friction_cmd.py`
  (`python3 -I -B`): redaction to `[REDACTED]` (private key blocks, URL user:password, GitHub/GitLab/Slack/sk-/AWS/Google
  token shapes, JWTs, Authorization and Bearer values, `-u name:pass`, `--password/--token/…` values, `KEY=value` and
  `key: value` under secret-like key names, a `$VAR` value kept; e-mail addresses; RFC 1918 and loopback addresses; hex
  runs of 32+ except a 40-hex git id; base64-like runs of 32+ that mix case and digits), `/home/<user>` to `~`, CR LF
  and CR to a line break, a tab to a space, other control characters as `\xNN`, `fixed:`/`due:`/`closed:` written
  `fixed\:` (a command cannot forge a ledger mark), every `|` as `\|`, each line break as `⏎`, then a 600-character cap
  with `…[cut: N more characters]`.
- Every new row that holds a `cmd:` field is scanned by gitleaks when it is on PATH (`gitleaks dir --redact
  --ignore-gitleaks-allow --exit-code 42` on a copy of the row text in the script's scratch dir): exit 42 refuses (22),
  any other failure is 3, nothing sent either way. Without gitleaks a stderr note says the redactor alone checked it.
- Rows of other tools, `--shipped`, `--dated`, `--closed` and `--count` are unchanged (the 120 earlier checks pass).

**Rule trade-off (measured on main's ledger, 792 dated rows):** 278 tool cells match. Not caught: a guard filed under
another name (`mem-gate.sh`, `vault-gate`, one `no-valuables-in-tmp.sh` row, a lead's name as the tool). Caught but
blocking nothing: about a dozen hook rows (SessionStart, hooks.json loading, time-anchor); those use `--cmd-lost` with
the reason. `gate` was left out of the pattern: it would also take `gated-merge`, `npm run gate`, `ask gateway`,
`local-gate-status.sh`.

**Suite: `tests/test-friction-row.sh`, 192 checks** (120 before; section 18 adds 72). A stub `gitleaks` on a PATH prefix
(`XPATH`) records its arguments and the file it scanned and exits as told; when the host has a real gitleaks the suite
also runs it (an unredacted token in a hand-written row refused, the same token through `--cmd` redacted and passed, a
`gitleaks:allow` comment not obeyed), else it prints SKIP. Fake secrets are assembled at run time so the suite file holds
none a scanner flags. Red first: section 18 run against main's script (`SX=`) gave 43 FAIL of 69 checks (before the three
checks added later for the Basic/Bearer/gitleaks:allow paths); the 26 that passed are refusals main also gives as usage
errors, the non-guard row, and rows main writes either way.

**Mutants: `tests/perturb-friction-row-cmd.sh`, 47 red, 0 still green, 0 not applied in a development pass on a lane host (the record pass, under the host's heavy-run, is to come).** The unmutated copy must be green first. One mutant
(`gitleaks:allow` honoured) can only go red where gitleaks is installed. `tests/perturb-friction-row.sh` now copies the
encoder into its tree and checks its unmutated copy first too: not run in the development pass (it awaits the record pass).

**Not covered:** the live PUT of a row with a `cmd:` field (only the stubbed contents API); the encoder's "more than one
line" refusal in the script (defence in depth: the encoder never emits one, so no mutant can turn it red); the
redactor's misses listed in its header (a secret with no known shape or key name, a 40-hex secret, a short token, names
and public addresses); a gitleaks config (`GITLEAKS_CONFIG`, a `.gitleaks.toml`) that weakens the rules is the caller's.

## Second commit: mail message ids and names (the lead, 2026-12-20 12:08)

A row on main carried a mail message id and an outside person's name. `public_check` now also refuses (22, nothing sent):
a mail.google.com link; 16 hex digits on a line that talks about mail (mail, thread, message, inbox); and any hit of the
personal-data pass (`pd-scan --mode block` on the row text, seam `DREAMTEAM_FRICTION_PD_SCAN`), whose output names the
class and a hash, never the value. A host where the pass is missing, or where it cannot run (no contacts set, exit 2),
gets a note and the row goes on: warn first, block where the pass is set up.

Suite: 7 checks (199 total): a mail id, a mail link, 16 hex with no mail word written (negative control), a name hit
refused with the hash shown and the name never echoed, the pass exiting 2 (note, written), no pass (note, written), a
`--closed` reason with a mail id. The id is built at run time, so the suite holds none. Mutants: 7 in
`tests/perturb-friction-row.sh` (the two refusals made true, the mail link unseen, the mail-word filter dropped, the seam
ignored, the warn paths made to refuse).

The gate at 7b00a2f had one red, tests/test-perturb-bytecode.sh: both friction-row mutant runners now carry the exact
bytecode rule line (PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc).

The record pass of `tests/perturb-friction-row.sh` found "closed: a ; in the reason" NOT APPLIED: its anchor
`*';'*) die 22` now also matches the `--cmd-lost` reason check, so it occurred twice. The anchor now carries the
`--closed` message text (`the reason holds a ';'`); all 75 anchors occur exactly once. Red by hand on a copy with that
mutant (199 passed, 1 failed: the reason `x; fixed: …` gave rc 0). The `--cmd-lost` `;` refusal has no mutant of its own.

Not covered: a name the contacts set does not hold; a mail id written in upper case or split by spaces.
