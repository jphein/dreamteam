# 2026-12-22 — transcript-archive.sh: the palace key never rides in curl's argv (Flow cbec3d5d)

**Suite:** `tests/test-transcript-archive.sh` (section 18 new). The curl stub now records its argv
(`TA_TEST_CURLARGV`) and any config it reads with `-K -` (`TA_TEST_CURLCFG`).

**Why:** the merged script passed the palace key as `-H "X-API-Key: …"`, and `ps` shows argv to every user on the
host (a LAN-only key, warn grade).

**What it pins:**
- the key is not in curl's argv; it IS in the config curl reads on stdin (`header = "X-API-Key: …"`), and the palace
  answer is still used (the file is listed as would-archive): the positive control;
- a `"` or `\` in the key is escaped in that config line;
- a key with a control character makes no call, and the file is kept with the reason.

**Red first:** at main's script the new cases fail 3 of 31; the argv capture shows the key. With the fix 32/0.
Real curl against a throwaway local HTTP server received the header from the stdin config as sent, for a plain key and
one holding `"` and `\` (no real key used).

**Mutants:** `tests/perturb-transcript-archive.sh`, 30, all red. New: the key back in argv · the key not escaped · a
control character passes. Retired as equivalent: "the list shares stdin" (its only detector was curl reading the loop's
stdin; curl now reads a printf pipe and ssh runs `-n` with `</dev/null`; the note is in the file).

**Not covered:** the key still lives in an unexported shell variable of the script and passes through a pipe to curl;
neither is visible through `ps`. A same-user process can read curl's memory, as before.

## Review round 1 (cross-model, CHANGES): three points fixed, one moved to its own row

1. **The key could reach a child's environment.** An inherited exported `KEY` or `kq` keeps its export flag through an
   assignment, and allexport (`set -a`, or `SHELLOPTS=allexport` in the environment) exports every assignment. The
   script now runs `set +a; unset KEY kq` before it reads the key. Section 19: the curl stub records its environment
   (`TA_TEST_CURLENV`); with `SHELLOPTS=allexport`, and with `KEY` and `kq` exported, the key and those names are absent
   (control: the dump holds `PATH=`).
2. **A NUL in the key passed the control check**, because `$( )` drops a NUL before the value is seen. The raw line is
   now counted for NULs first (`tr -cd '\000' | wc -c`), and a key holding one is refused like any control character:
   no call, the file is kept with the reason.
3. **A real curl, inspected live.** Section 20 starts a throwaway HTTP server on 127.0.0.1 that holds each request
   until a wrapper has read the running curl's `/proc/<pid>/cmdline` and `/proc/<pid>/environ`, then answers. Four
   fixture keys (`a"b\c`, `end\`, `"\\"`, a plain one), with allexport and an inherited `KEY`/`kq` set: the server
   receives each key exact, the run uses its answer, and neither the live argv nor the live environment holds the key
   (control: argv holds `-K`, the environment `PATH=`).
4. **The source can change between the post-copy check and `rm`** (a writer appending in that window loses the
   appended bytes). That is #592's design, not this change; it is Flow row fa909e8d.

**Red first:** at b96a63a0 the suite is 32/7 (the NUL case, both environment cases, and the four real-curl runs through
allexport); with the fixes 39/0.

**Mutants (round 1):** 36, all red, 0 not applied. New: the escape order swapped · a NUL passes · NULs counted after
`$( )` · allexport left on · an inherited export kept · an inherited kq kept.

## Review round 2 (cross-model, CHANGES): three findings, fixed red-first

1. **xtrace printed the key.** `bash -x`, or `SHELLOPTS=xtrace` in the environment, traced the key's assignments and
   the printf that carries it. The script now runs `set +a +x` before it reads the key. New case: with
   `SHELLOPTS=xtrace` the output holds no key (control: trace lines are present and the palace answer is used).
2. **The NUL count and the value came from two reads** of the env file, so a file replaced between them could pass a
   check made on the other. The line is now read once, with `read -r -d ''` from the sed pipe: a NUL stops the read
   (status 0) and the key is refused; a line without one reads to its end. New case: a sed stub counts the reads of
   the env file: exactly one (control: the palace answer is used).
3. **curl read the default curlrc**, whose `trace-ascii` (or an extra URL) would carry the header elsewhere. curl now
   starts with `-q`. Section 20 gains a control (real curl does write a trace from a `.curlrc` in `CURL_HOME`), then
   each real-curl run has such a curlrc and xtrace on: no trace file is written, and the output holds no key.

**Red first:** at 3ee7251e the suite is 36/6 (xtrace, the read count, and the four real-curl runs); with the fixes
42/0. **Mutants:** five repointed at the new lines; new: the key read twice · xtrace left on · the default curlrc is
read; the 13 key mutants all red.
