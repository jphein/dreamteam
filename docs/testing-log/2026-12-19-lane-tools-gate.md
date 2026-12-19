# tests/test-lane-tools-gate.sh (new): scripts/lane-tools-gate, scripts/lane-tools-wrapper, scripts/claude-pin.sh

Source: the lead's brief of 2026-12-19. Lanes on a lane host need gh, gmail-fetch and plan-chat, and those tools'
credentials stay on the lead host. They reach those tools through one forced-command ssh key (docs/LANE-TOOLS.md).
Security code: one cross-model review round follows the hand-back.

**What it pins (151 checks; stub tools record argv NUL-separated, the three who variables and stdin):**
- Allowed calls:
  - one call per tool, and every allowlisted verb;
  - argv arrives byte-identical, including `; id`, `$(id)`, backticks, quotes, a newline, unicode, an empty item, `--as`
    and `-`;
  - stdin passes through (a gmail-fetch body, gh `-F body=@-`, `--input -`), and gh `-f k=@x` (a raw value) passes;
  - the tool's exit code comes back;
  - `--as` sets ASK_WHO, GMAIL_FETCH_WHO and GH_PACED_WHO and is not passed on.
- Refused calls exit 126, print one stderr line, and the tool does not run. Refused:
  - gh: `auth token`, `auth status`, every verb outside the allowlist, and a global flag before the verb;
  - gmail-fetch: label, trash-draft, attachment-save, consent, draft-attach, draft-detach, draft-restore, send, and any
    unknown verb;
  - plan-chat: invite, devices, revoke, delivery, target, bridge, watch, redact, and any unknown verb;
  - an unknown tool, or a tool spelled as a path, and a tool with no verb;
  - every file-argument form, in the space and `=` spellings;
  - a bad `--as`;
  - every bad wire format: none, empty, v2 even with good items, V1, plain shell text, a bad character, an unpadded item,
    a NUL, non-UTF-8, a tab, a leading space;
  - tools.conf with no entry (a stub of the same name on PATH is never found), a relative path, a missing file, or no
    tools.conf at all.
- Log:
  - one JSON line per call, allowed and refused (a bad wire format too);
  - the line holds time, who, client, verdict, reason and argv;
  - dir 0700, file 0600;
  - an item is cut at 2000 characters, while the tool still gets the whole item;
  - the line exists when the tool starts;
  - a log path that is a directory, or a symlink, refuses the call, and nothing is written through the link.
- Wrapper, through an ssh stub that runs the gate:
  - argv arrives byte-identical, stdin passes through, and the exit code comes back;
  - ssh gets `-i KEY`, BatchMode, IdentitiesOnly and the host;
  - ASK_WHO wins over GH_PACED_WHO, and GMAIL_FETCH_WHO alone travels too;
  - gh `-F k=@path` and `--input path`, and gmail-fetch `--attach` and `--body-file=`, are refused locally with no ssh;
  - an unknown name is refused locally.
- claude-pin.sh, against a second directory as the target:
  - a live claude refuses, and nothing changes;
  - `--dry-run` changes nothing and names old and new;
  - the target comes from the argument;
  - the version follows the lead's symlink (9.9.7 after a relink);
  - a run copies, links and reads back, and leaves no temp file;
  - a non-version name, no lead symlink, or no target refuses.

**Red first:** 4ad6bbf with no code: 146 of 150 failed. The 4 that passed are claude-pin refusals, true while the script
is absent. One check, "the tool still got the whole item", passed on a missing file at first and was fixed to require
the file before the red commit. In the fix commit one case was added: v2 with good items. Without it, a mutant accepting
any wire version would survive.

**Mutants (tests/perturb-lane-tools-gate.sh, by hand, on a lane host): 18.** Each removes one rule:
- in the gate: the verb check; gh auth; `-F k=@path`; `--input path`; the gmail-fetch file flags; the log before exec;
  a log failure; the log followed through a symlink; a PATH lookup; the `--as` check; the wire version; a NUL item; a
  shell over the joined argv;
- in the wrapper: the local file-flag refusal; the who order;
- in claude-pin: a live claude; `--dry-run` writing; a literal version.
The run's result is in the PR body.
