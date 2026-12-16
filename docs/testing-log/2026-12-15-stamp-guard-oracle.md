- **tests/test-oracle-stamp-guard.sh** + **tests/oracle-stamp-guard.py** (238 commands in `tests/oracle-stamp-guard.cases`; PR #470, Flow eb161bd7, Sen 2026-12-15 15:11; the stampguard enforce flip is gated on it, Sen 19:21, and on Sen's word after xreview r4), and 13 new cases in **tests/test-lead-stamp.sh** (171 in all). The oracle runs each command under REAL bash in its own sandbox and compares what bash did with `scripts/stamp-guard.sh`'s enforce verdict for a non-lead session.
  - The sandbox has a stub signer and key, stub gh/curl/sudo that record bodies, and two innocently named symlinks made before the call (one to the signer, one to the key directory). OLDPWD is the config directory. gh `--jq` reads run the real jq on a canned PR whose title is a stamp.
  - "What bash did" means one of three things:
    - it ran the signer;
    - it opened the key (inotify IN_OPEN/IN_ACCESS watches on the key directory and on each key file's inode; listing the directory is not a read);
    - it posted a stamp-shaped body, including a GraphQL variable from `--input`.
  - Red rows: FAIL-OPEN, and OVER-BLOCK (a case labelled pass that the guard blocks). `tests/oracle-stamp-guard.known` lists the accepted ones (the `STAMP_GUARD_OK=1` bypass).
  - Positive control: a case that reads the key and one that lists the key directory must show as read and not read; a blind instrument fails the run.
  - Red first: at main 092512f the oracle found 31 FAIL-OPEN (ba0a5e6).
  - Mutants: each is applied to a copy by exact-once replacement, then the oracle and lead-stamp run; the restored control must be green. Result: 89 mutants on this head (gpu1); the result is posted on the PR.
  - The over-block replay runs 2 days of real fleet Bash commands through main's and the branch's `decide()`, sampled 1 in 10, on gpu0 under heavy-run. Changed commands by head:

    | Head | Changed | Result |
    |---|---|---|
    | 87a0007 | 229/15k | 1.5% |
    | (next head) | 152/21.6k | 0.7% |
    | a59623f | 76/21,719 | 0.35%: 15 true blocks, 61 over-blocks |
    | e28b3c5 | 43/21,772 | 7 block only on gpu0 (the files and cwd they read are absent there); 15 true blocks and 21 over-blocks (0.096%) |
    | round 3 | 63/21,858 | re-decided on familiar with the final guard: 15 true blocks and 25 over-blocks (0.114%) |
    | round 4 | 91/21,930 | re-decided on familiar: the same 40 plus 7, i.e. 15 true blocks and 32 over-blocks (0.146%); 4 are this lane's own work on the guard, leaving 28 (0.128%) |

    Removing the printf/jq exemptions (Sen 01:40) cost 4 over-blocks, and a narrow `gh --jq <path to a value field>` form was kept back after the replay showed 16 more. Enforce bar (Sen 21:40): at most 0.1% over-block, and every remaining block names the form that passes. Round 3 is at 0.114%; Sen 02:06 accepted it with the safer guard (3 of the 25 were this lane's own scratch path, which matched `-stamp`; the clone was renamed, which puts real traffic at about 0.10%).
  - The replay found four fail-opens, each now an oracle case:
    - a loop variable read as its first value only;
    - `echo X=0` read as an assignment (on main too);
    - `"the X=0 case"` read the same way by the raw-text parser;
    - several values joined into one body, which lost "$2 MERGE …" with $2=xreview:.

    It also found the unbounded glob that ran past the hook's 6 s timeout, fixed by the bounded glob and the wrapper's `timeout`.
  - xreview r2 found 7 more, each now a case:
    - a printf/echo body read as its arguments;
    - a jq expression treated as a value producer;
    - a slice of a literal;
    - the 65th loop value dropped;
    - the wrapper fallback passing an innocently named key symlink;
    - `cd -`;
    - GraphQL `--input` variables unread by the oracle.

    The oracle then found two of its own:
    - a JSON or GraphQL body written in the same call was judged only as plain text;
    - `tools/$f` in a loop ran the signer through a symlink.
  - xreview r3 found 4 more, each now a case:
    - a filter or value producer with its own operand (`head -n 1 FILE`, a file named 5, `sha256sum NAME | cut`): only options and option values now;
    - a `date` format with words in it: a +FORMAT may hold conversions, punctuation, T, Z, UTC and GMT;
    - a command word from a loop past 64 values: each value is now resolved (literal words, globs expanded in each cwd) and checked against the signer, and a loop over a `$( )` fails closed. The first form of this rule blocked every `for t in tests/*.sh; do bash "$t"` (43 replayed commands) and was narrowed before commit;
    - the wrapper fallback missed a `cd` and a quoted path: it now blocks every Bash call when the decision did not run (Sen 04:41), and resolves a Read's one path.
  - Not covered:
    - reads other than open/access (mmap of an already-open fd, io_uring);
    - a key copied in one call and read in another;
    - commands outside the 2 replayed days;
    - more than 16 cd targets in the tree-walk check, and a loop word past 4096 combinations (both fail closed; no case);
    - the 6 loops over a `$( )` that the replay blocks: argument words the parser reads as command words (`echo "pid $p …"` beside a substitution);
    - determined evasion, by design: the key under its own uid (Flow 35ec6197) is the real fix.

    A body file named through a variable stays fail-closed by design (Sen 21:40), with the fix named in the message.
