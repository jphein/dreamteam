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
