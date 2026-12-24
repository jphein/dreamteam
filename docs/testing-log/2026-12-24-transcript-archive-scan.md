# transcript-archive.sh asks Syncthing to scan after a move (2026-12-24)

**Order:** Flow row 637922f6. After a `--real` move the other hosts kept the transcript until their next Syncthing rescan. Now,
after the read-back, the copy proof, the marker and the removal, the script asks the local Syncthing to scan the removed file and its
marker (`scripts/lib/st_origin.py --scan`: one `POST /rest/db/scan?folder=<id>&sub=<path>&sub=<path>.archived`, the API key in a
header, loopback only, redirects refused, 30 s bound). A scan that cannot be asked is a line in the output
(`other hosts drop it at their next rescan`), never a failed move. Seams: `TA_SCAN` (on|off), `TA_SCAN_CMD`.

**Suite:** `tests/test-transcript-archive.sh` (51 checks). Every `run` stubs the scan (`TA_SCAN_CMD=$T/bin/st-scan`, which logs its
argv and whether the source and the marker exist at the moment of the call), so no case reaches a real Syncthing. New checks:
- dry run: no scan asked (1).
- `--real`: one scan, `--src <src>`, the source already gone and the marker present at the call, the output says so (2b).
- the scan stub fails: rc 0, moved, marked, `next rescan` in the output (2c); `TA_SCAN=off`: moved, no scan (2d, control).
- a failed move (copy mismatch) asks no scan (12).
- the default `TA_SCAN_CMD` (the real `st_origin.py --scan`) against a loopback stand-in Syncthing (`TRANSCRIPTS_ST_CONFIG` fixture):
  exactly one POST with the folder id, both paths under the folder's prefix, the fixture key in the header (16e); the stand-in answers
  500: moved, rc 0, said (16e); the source in no Syncthing folder: no request (16e); a path with `..` exits non-zero and sends
  nothing (16e).

**Red first:** against main the four checks 2b, 2c, 16e-request and 16e-500 fail (the dry-run, failed-move, `TA_SCAN=off`, nofolder
and `..` checks pass there vacuously: nothing scans).

**Mutants:** five added to `tests/perturb-transcript-archive.sh` (scan removed, `TA_SCAN=off` ignored, marker not scanned, scan before
the removal, a scan failure counted as a failed move): all RED. By hand on `st_origin.py` (the runner mutates only the archive
script): the `..` check removed, the POST sent as GET, the folder prefix dropped from `sub`: all RED.

**NOT covered:** a real Syncthing; whether the remote hosts actually drop the file sooner (that is Syncthing's propagation); TLS GUI
addresses for the scan (same `Api` class as the origin lookup, which has the same gap).
