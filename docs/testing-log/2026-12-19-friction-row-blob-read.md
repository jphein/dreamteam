# tests/test-friction-row.sh: the content is read by its blob sha

Source: TOOLING-FRICTION row 2026-12-19 09:11 PST (friction-row.sh --dated). At 09:1x, 4 of 8 marks died with "the
content read does not match its blob sha (a partial read): nothing sent" while other lanes were writing marks.

Cause: read_main made two GETs, the metadata (blob sha) and then the raw content, both by path. A write by another
lane between them gave a content that was newer than the sha. The hash check took that for a partial read, and the
retry loop only covers the PUT's 409.

**Change:** the content is now read with `GET repos/<repo>/git/blobs/<sha>` (raw). That content is pinned to the sha
just read, so the two reads always agree. A row landing in between now shows up as a stale PUT (409), which is read
again, as the loop already does. The hash check stays, for a read that really was cut short. The blobs API serves up
to 100 MB; the contents API with raw would also do it, but not pinned to a sha. The ledger is 571 KB today.

Live check (read-only, 11:3x): the blob read of main's TOOLING-FRICTION.md hashes to its contents sha (570889 bytes).

**What it pins (3 new checks; 123/123):**
- A foreign row lands between the sha read and the content read: exit 0, two PUTs (the first one is stale), and both
  rows are on main. No "partial read".
- The same for `--closed`: the row is marked and the foreign row is kept.
- The content is read by `/git/blobs/<sha>`, never by the path with the raw header.
- The stub now keeps every blob it named by sha, as GitHub does.

**Red first:** main's script under the new suite fails exactly those 3 checks (120/123).

**Mutant:** dropping the hash check turns 2 existing checks red (the truncated read, and --count on it).

**Not verified:** a live race with a second writer; the stub models it.
