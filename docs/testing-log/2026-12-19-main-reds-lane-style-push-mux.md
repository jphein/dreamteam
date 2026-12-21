# 2026-12-19: two reds on main (test-lane-style, test-transcripts-push-mux)

The full suite at main 8955a52 had two failures. They were reproduced from `git archive` on a second host, and they turned every PR gate red.

## test-lane-style: "the style is small (under 3500 bytes)"
- **Cause:** `output-styles/lane.md` had grown to 3686 bytes in #537. The cap limits the tokens injected at every lane start, so it stays as it is.
- **Fix:** trimmed the wording to 3402 bytes. No rule is dropped, and every pinned phrase is still present. The test's embedded copy has the same edits.
- **Result:** 99 passed, 0 failed.
- **Control:** the old 3686-byte text fails the byte-for-byte compare.

## test-transcripts-push-mux: "no XDG_RUNTIME_DIR: the base is $HOME/.cache, one master" (and "a private base under our own 0700 dir")
- **Cause:** the test's temp path, not the script.
  - `scripts/lib/ssh-mux.sh` refuses a master when its run dir is longer than 80 characters. That is deliberate: rsync re-parses `-e`, and Unix sockets have a path limit. The case "a socket path over 80 chars" pins it.
  - The no-XDG case puts the run dir at `$T/home/.cache/dreamteam-transcripts-push-mux/run.XXXXXX`, which is `$T` plus 54 characters.
  - `T` came from plain `mktemp -d` (`tmp.XXXXXXXXXX`). Under `TMPDIR=$HOME/.cache`, which gate hosts set because nothing valuable goes in /tmp, `T` is 30 characters and the run dir is 84.
- **Measured, same code, TMPDIR at mode 0700:**

  | run-dir length | result |
  |---|---|
  | 80 | 46/0 |
  | 84 | 45/1 |
  | 86 | 44/2 |

- **Fix:** the template is now `pm.XXXXXX`, so the run dir under `~/.cache` is 79. A precondition fails at once, naming the reason, when `T` is longer than 26 characters (checked with a 33-character `T`), instead of leaving two unexplained reds.
- **Result:** 46 passed, 0 failed under `TMPDIR=$HOME/.cache`.

owner: maintainers
