#!/usr/bin/env python3
"""dreamteam — the measuring half of scripts/open-work.sh: ONE instrument for all open work (Phase 0, STRATEGY.md).

    open_work.py [--only a,b,c]            JSON on stdout

Sources (each is read by its own reader; a reader that cannot read says so, it never answers zero):
  flow              `flow list --open --json`
  asks              `ask list --status open|snoozed|handback` (text), JP's queue
  gh_prs, gh_issues GitHub REST search, `user:jphein` and `org:techempower-org`, open, not archived
  tooling_friction  docs/TOOLING-FRICTION.md rows whose Fix is not closed
  plan_friction     the plan's docs/FRICTION.md rows whose Status is not shipped/declined
  deferrals         the newest DEFERRALS-*.md, minus rows the triage file closed
  branches          scripts/lib/unpushed_commits.py findings (ahead, no-remote) under the roots
  handoffs          HANDOFF*.md under the roots, not modified for HANDOFF_DAYS (7)

Output: {"schema":1,"ts","sources":{name:{"status":"ok"|"error","count","error"?,"note"?,"items":[item]}}}
item: {"source","id","title","owner","age_days","last_touch","state"}   age_days / last_touch are null when the
source cannot say (the asks list carries no timestamps).

POSITIVE CONTROL: every source must prove its reader can see items before a count is believed. An open list that has
items proves it by its schema (every item must carry the fields, else error). An EMPTY open list is believed only when
a second read of the same source, one that must be non-empty when the reader works (all states, any age), returns
something; otherwise the source is an error ("reader sees nothing"), never a zero. A source that cannot be read
(command missing or failing, bad JSON, a line that does not parse, truncated search, a missing file) is an error.
Settings come from the environment (OPEN_WORK_*), so the tests run hermetic.
"""
import datetime as dt
import hashlib
import json
import os
import re
import subprocess
import sys
import time

NOW = int(os.environ.get("OPEN_WORK_NOW") or time.time())
HOME = os.path.expanduser("~")
HANDOFF_DEPTH = os.environ.get("OPEN_WORK_HANDOFF_DEPTH", "8")   # the measured scope: find -maxdepth, plus the pruned names below
TIMEOUT = int(os.environ.get("OPEN_WORK_TIMEOUT", "120"))
# The two tree walks (branches: every repo under the roots; handoffs: find over them) have their own budget, not 3 x the
# per-call TIMEOUT: on 12-29 both were cut at 360 s walking the worktree root (3926 entries) at idle I/O class under disk
# pressure, inside a unit given 40 min the same morning (#831). Two walks at 900 s plus the other readers (~3 min) fit in 40.
WALK_TIMEOUT = int(os.environ.get("OPEN_WORK_WALK_TIMEOUT", "900"))
HERE = os.path.dirname(os.path.abspath(__file__))


class SourceError(Exception):
    pass


SPLIT = {}   # per source: a facet of the count (asks: jp / household / other), published in the JSON and the snapshot
SCOPE = {}   # per source: what was measured, when that is narrower than the name says (published in the JSON)
INFO = {}    # per source: something worth knowing that does not make the count a lower bound (published in the JSON)
NOTES = {}   # per source: something the reader could not see. The count is then a LOWER BOUND: said in the JSON, and the line cannot be ok


def need_test_mode(var, source):
    """An override path skips the freshness controls, so outside tests it is refused (an error, never an ok on a stale file)."""
    if os.environ.get("OPEN_WORK_ALLOW_OVERRIDE") != "1":
        raise SourceError(f"{source}: {var} bypasses the freshness controls and is for tests only (set OPEN_WORK_ALLOW_OVERRIDE=1 to use it)")


def add(d, key, msg):
    d[key] = f"{d[key]}; {msg}" if d.get(key) else msg


def run(argv, timeout=TIMEOUT):
    try:
        p = subprocess.run(argv, capture_output=True, text=True, timeout=timeout, stdin=subprocess.DEVNULL)
    except FileNotFoundError:
        raise SourceError(f"{argv[0]}: command not found")
    except subprocess.TimeoutExpired:
        raise SourceError(f"{argv[0]}: timed out after {timeout}s")
    if p.returncode != 0:
        raise SourceError(f"{' '.join(argv[:3])}: exit {p.returncode}: {p.stderr.strip()[:160]}")
    return p.stdout


def run_json(argv):
    out = run(argv)
    try:
        return json.loads(out)
    except ValueError as e:
        raise SourceError(f"{argv[0]}: not JSON ({e})")


LEDGER_MAX_AGE_H = int(os.environ.get("OPEN_WORK_LEDGER_MAX_AGE_H", "24"))


def git_bytes(repo, *args):
    """Run git in repo and return stdout bytes; any failure (no git, timeout, non-zero exit) is a SourceError."""
    try:
        p = subprocess.run(["git", "-C", repo, *args], capture_output=True, timeout=TIMEOUT, stdin=subprocess.DEVNULL)
    except FileNotFoundError:
        raise SourceError("git: command not found")
    except subprocess.TimeoutExpired:
        raise SourceError(f"git {args[0]}: timed out after {TIMEOUT}s")
    if p.returncode != 0:
        raise SourceError(f"git {' '.join(args[:3])}: exit {p.returncode}: {p.stderr.decode('utf-8', 'replace').strip()[:160]}")
    return p.stdout


def blob_id(data):
    return hashlib.sha1(b"blob %d\0" % len(data) + data).hexdigest()


def fresh_repo_text(repo, rel, source, ref):
    """The text of `rel` as it is on `ref` (remote/branch) of the repo AFTER a fetch, never the working copy: a working
    copy can lag its remote (familiar's dreamteam sat behind #428 on 2026-12-15 and the count moved the wrong way).
    Controls: a failed fetch is an error, not a stale read; the bytes read must hash to the blob the ref names; a tip
    older than OPEN_WORK_LEDGER_MAX_AGE_H makes the count a lower bound (a quiet repo or a fetch that sees nothing new)."""
    if not os.path.exists(os.path.join(repo, ".git")):
        raise SourceError(f"{source}: {repo} is not a git checkout")
    remote, _, branch = ref.partition("/")
    if not remote or not branch:
        raise SourceError(f"{source}: ref '{ref}' is not remote/branch")
    git_bytes(repo, "fetch", "--quiet", remote, f"+refs/heads/{branch}:refs/remotes/{remote}/{branch}")
    tip = git_bytes(repo, "rev-parse", "--verify", ref).decode().strip()
    want = git_bytes(repo, "rev-parse", "--verify", f"{ref}:{rel}").decode().strip()
    data = git_bytes(repo, "show", f"{ref}:{rel}")
    if blob_id(data) != want:
        raise SourceError(f"{source}: the bytes read do not hash to the blob {want[:12]} that {ref} names")
    tip_t = int(git_bytes(repo, "log", "-1", "--format=%ct", ref).decode().strip())
    age_h = (NOW - tip_t) / 3600
    SCOPE[source] = f"{rel} as of {ref} {tip[:9]} ({iso(tip_t)}), fetched this run"
    if age_h > LEDGER_MAX_AGE_H:
        NOTES[source] = f"{ref} tip is {age_h:.0f} h old (limit {LEDGER_MAX_AGE_H} h): a quiet repo or a fetch that sees nothing new (a lower bound)"
    wc = os.path.join(repo, rel)
    try:
        if os.path.isfile(wc) and blob_id(open(wc, "rb").read()) != want:
            INFO[source] = f"the working copy of {rel} differs from {ref} (it lags or leads); the fetched {ref} was read"
    except OSError:
        pass
    try:
        return data.decode("utf-8")
    except UnicodeDecodeError as e:
        raise SourceError(f"{source}: {rel} is not UTF-8 ({e})")


def local_repo_text(repo, rel, source):
    """A ledger in a local-only repo (no remote, so no fetch). Its HEAD is the gated state: the text is read from
    `git show HEAD:rel`, never from the working file, because a working file can be a restored older version or a
    stale checkout whose mtime and bytes no freshness check can fully vouch for (xreview round 3 found the
    "restore an old version, add a blank line, touch it" path). The bytes must hash to HEAD's blob. When the working
    file differs from HEAD the count is a lower bound (uncommitted rows are not counted) and the note says so."""
    if not os.path.exists(os.path.join(repo, ".git")):
        raise SourceError(f"{source}: {repo} is not a git checkout")
    remotes = git_bytes(repo, "remote").decode().split()
    if remotes:   # HEAD is the truth only where nothing else can have newer commits
        raise SourceError(f"{source}: {repo} has a remote ({', '.join(remotes)}), so it is not local-only: HEAD can lag it; this reader does not apply")
    want = git_bytes(repo, "rev-parse", "--verify", f"HEAD:{rel}").decode().strip()
    data = git_bytes(repo, "show", f"HEAD:{rel}")
    if blob_id(data) != want:
        raise SourceError(f"{source}: the bytes read do not hash to the blob {want[:12]} that HEAD names")
    last = git_bytes(repo, "log", "-1", "--format=%ct", "--", rel).decode().strip()
    if not last:
        raise SourceError(f"{source}: {rel} has no commit in {repo}")
    SCOPE[source] = f"{rel} as of HEAD {git_bytes(repo, 'rev-parse', '--short=9', 'HEAD').decode().strip()}, last gated change {iso(int(last))}"
    wc = os.path.join(repo, rel)
    try:
        differs = (not os.path.isfile(wc)) or blob_id(open(wc, "rb").read()) != want
    except OSError:
        differs = True
    if differs:
        add(NOTES, source, f"the working file of {rel} differs from HEAD (uncommitted edits or a lagging file): the gated HEAD was read, so rows only in the working file are not counted (a lower bound)")
    try:
        return data.decode("utf-8")
    except UnicodeDecodeError as e:
        raise SourceError(f"{source}: {rel} is not UTF-8 ({e})")


def days(epoch):
    return None if epoch is None else round((NOW - epoch) / 86400, 1)


def iso(epoch):
    return None if epoch is None else dt.datetime.fromtimestamp(epoch, dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def parse_iso(s):
    return int(dt.datetime.strptime(s, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=dt.timezone.utc).timestamp())


def item(source, id_, title, owner, born, touch, state):
    return {"source": source, "id": str(id_), "title": " ".join(str(title).split())[:160], "owner": owner or "",
            "age_days": days(born), "last_touch": iso(touch), "state": state}


def need(row, keys, what):
    for k in keys:
        if k not in row:
            raise SourceError(f"{what}: row lacks '{k}' (the reader's schema changed?)")


def control_empty(proof_items, what, key="id"):
    """An empty open list is believed only if the all-states read found real items: a non-empty list of objects that
    each carry <key>. An error object, a string or [null] is no evidence."""
    ok = isinstance(proof_items, list) and proof_items and all(isinstance(i, dict) and key in i for i in proof_items)
    if not ok:
        raise SourceError(f"{what}: the open list is empty and the control read shows no valid items: the reader cannot see, so no zero")


# ---------------------------------------------------------------- flow
FLOW_OPEN = ("ordered", "in-progress", "blocked", "needs-jp")
FLOW_CAP = int(os.environ.get("OPEN_WORK_FLOW_CAP", "2000"))   # flow list --limit 2000, the API's clamp (Sen 12-19 08:1x: 558 open)
def read_flow():
    rows = run_json(["flow", "list", "--open", "--json", "--limit", str(FLOW_CAP)])
    if not isinstance(rows, list):
        raise SourceError("flow: not a list")
    if len(rows) >= FLOW_CAP:   # a list as long as its limit may be cut off (the API clamps at 2000)
        raise SourceError(f"flow: --open returned {len(rows)} rows, the CLI's cap; the list may be truncated, so the count is unknown")
    out = []
    for r in rows:
        need(r, ["id", "lane", "what", "state", "ordered_at"], "flow")
        touch = max(x for x in (r.get("last_checkpoint_at"), r.get("state_at"), r.get("ordered_at")) if x is not None)
        out.append(item("flow", r["id"], r["what"], r["lane"], r["ordered_at"], touch, r["state"]))
    # the all-states read is the control: it must show real rows (when the open list is empty), and every row it lists
    # in an open state must be in the open list (a filtered read that lost an open item is an error, not a count)
    allrows = run_json(["flow", "list", "--json", "--limit", str(FLOW_CAP)])
    if not out:
        control_empty(allrows, "flow")
    have = {o["id"] for o in out}
    lost = sorted(r["id"] for r in allrows if isinstance(r, dict) and r.get("state") in FLOW_OPEN and r.get("id") not in have)
    if lost:
        raise SourceError(f"flow: the all-states read lists {len(lost)} open row(s) the --open read missed (e.g. {lost[0]})")
    return out


# ---------------------------------------------------------------- asks
ASK = re.compile(r"^([0-9a-f]{8,16})\s+\[(\w+)\]\s+(.*?)\s{2,}due (\S+)\s+\S+\s+\S+\s+(\S+?)→(\S+)")


def ask_lines(status):
    out = run(["ask", "list", "--status", status])
    rows = []
    for ln in out.splitlines():
        if not ln.strip():
            continue
        m = ASK.match(ln)
        if not m:
            raise SourceError(f"ask: unparsed line: {ln[:80]!r}")
        rows.append(m)
    return rows


def read_asks():
    allowed = ("open", "snoozed", "handback")
    # measured 2026-12-15 on the real CLI: `--status open` returns open, handback AND snoozed (195 + 2 + 31); the other filters are exact
    accepts = {"open": ("open", "handback", "snoozed"), "snoozed": ("snoozed",), "handback": ("handback",)}
    allrows = ask_lines("all")
    control_empty([{"id": m.group(1)} for m in allrows], "asks")
    truth = {}
    for m in allrows:
        if truth.setdefault(m.group(1), m.group(2)) != m.group(2):
            raise SourceError(f"ask: --status all lists {m.group(1)} with two statuses")
    seen, out = set(), []
    for status in allowed:
        for m in ask_lines(status):
            i, st = m.group(1), m.group(2)
            if st not in accepts[status]:
                raise SourceError(f"ask list --status {status} returned {i} with status {st!r}")
            if truth.get(i) != st:
                raise SourceError(f"ask: {i} is {st!r} in --status {status} but {truth.get(i)!r} in --status all")
            if i in seen:
                continue
            seen.add(i)
            out.append(item("asks", i, m.group(3), m.group(5), None, None, st))
    lost = sorted(i for i, st in truth.items() if st in allowed and i not in seen)
    if lost:
        raise SourceError(f"ask: the all-states read lists {len(lost)} open/snoozed/handback item(s) the filtered reads missed (e.g. {lost[0]})")
    asks_split(out)
    return out


ASK_KEY_FILE = os.environ.get("OPEN_WORK_ASK_KEY_FILE", os.path.join(HOME, "Projects/plan.realm.watch/data/ask.key"))
ASKS_API = os.environ.get("OPEN_WORK_ASKS_API", "https://plan.realm.watch/api/asks?assignees=all")


def asks_split(items):
    """Split the asks into JP, household and other from plan.realm.watch's own rule (its on_now and household fields:
    household = assignee cassandra, or both-cassandra in hers_quiet_ids; plan-62, merged 3d57f37). The key is read from
    its file inside this process, never put in argv or printed. The CLI read stays the count of record; the API read is
    a facet and a control: its id set must equal the CLI's, with the same statuses and well-typed fields. If the facet
    cannot be had or does not reconcile, NO split is published and the note says so (a lower bound: the count is complete,
    the split is not). A bad facet is never guessed from the CLI's lines."""
    import urllib.error
    import urllib.request
    if not items:   # nothing to split; an empty API answer here could be blindness, so no split is published either way
        return
    try:
        key = open(ASK_KEY_FILE, encoding="utf-8").read().strip()
        if not key:
            raise ValueError("the key file is empty")
        req = urllib.request.Request(ASKS_API, headers={"X-Ask-Key": key})
        with urllib.request.urlopen(req, timeout=TIMEOUT) as r:
            rows = json.load(r)
    except Exception as e:   # no key on this host, no network, 4xx/5xx, not JSON: the facet is unavailable
        # a FIXED message only: the exception text of a request that carries the key can contain the key (an invalid header
        # value is echoed by http.client), so only the exception's type and an HTTP status code are ever written
        code = f" HTTP {e.code}" if isinstance(e, urllib.error.HTTPError) else ""
        add(NOTES, "asks", f"the JP/household split is unavailable ({type(e).__name__}{code}); the count is complete, the split is not (a lower bound)")
        return
    try:
        if not isinstance(rows, list):
            raise ValueError("not a list")   # an empty list is legitimate when there are no open asks; the id-set check below catches a blind API
        api = {}
        for x in rows:
            if not (isinstance(x, dict) and isinstance(x.get("id"), str) and isinstance(x.get("assignee"), str)
                    and isinstance(x.get("status"), str) and isinstance(x.get("on_now"), bool) and isinstance(x.get("household"), bool)):
                raise ValueError("a row lacks id/assignee/status or on_now/household as booleans")
            if x["id"] in api:
                raise ValueError(f"id {x['id']} twice")
            api[x["id"]] = x
        cli = {i["id"]: i["state"] for i in items}
        if set(api) != set(cli):
            raise ValueError(f"id sets differ: {len(set(api) - set(cli))} only in the API, {len(set(cli) - set(api))} only in the CLI")
        bad = [i for i in cli if api[i]["status"] != cli[i]]
        if bad:
            raise ValueError(f"{len(bad)} status(es) differ between the API and the CLI (e.g. {bad[0]})")
    except ValueError as e:
        add(NOTES, "asks", f"the JP/household split did not reconcile with the CLI read ({e}): no split published (a lower bound)")
        return
    n = {"jp": 0, "household": 0, "other": 0, "on_now_jp": 0}
    for it in items:
        x = api[it["id"]]
        it["assignee"], it["household"], it["on_now"] = x["assignee"], x["household"], x["on_now"]
        if x["household"]:
            n["household"] += 1
        elif x["assignee"] == "jp":
            n["jp"] += 1
            n["on_now_jp"] += 1 if x["on_now"] else 0
        else:
            n["other"] += 1
    SPLIT["asks"] = n


# ---------------------------------------------------------------- github
def owner_map():
    path = os.environ.get("DREAMTEAM_REPO_OWNERS", os.path.join(HOME, ".config/dreamteam/repo-owners.tsv"))
    m = {}
    if os.path.isfile(path):
        for ln in open(path, encoding="utf-8"):
            p = ln.rstrip("\n").split("\t")
            if len(p) >= 2 and not p[0].startswith("#"):
                m[p[0]] = p[1]
    return m


def gh_search(q):
    items, page, total = [], 1, None
    while True:
        d = run_json(["gh", "api", "-X", "GET", "search/issues", "-f", f"q={q}", "-f", "per_page=100", "-f", f"page={page}"])
        if not isinstance(d, dict) or "items" not in d or "total_count" not in d:
            raise SourceError("gh: not the search shape")
        if d.get("incomplete_results"):
            raise SourceError(f"gh: incomplete results for {q!r}")
        total = d["total_count"]
        if total > 1000:
            raise SourceError(f"gh: {total} results for {q!r}: past the search cap of 1000, split the query")
        items += d["items"]
        if len(items) >= total or not d["items"]:
            break
        page += 1
    uniq = {(i.get("repository_url"), i.get("number")) for i in items}
    if len(items) != total or len(uniq) != total:
        raise SourceError(f"gh: read {len(items)} items, {len(uniq)} distinct, of {total} for {q!r} (results shifted between pages?)")
    return items


def read_gh(kind):
    quals = os.environ.get("OPEN_WORK_GH_QUALIFIERS", "user:jphein org:techempower-org").split()
    if not quals:
        raise SourceError("gh: no search scope configured (OPEN_WORK_GH_QUALIFIERS is empty)")
    omap, out, ids = owner_map(), [], set()
    for qual in quals:
        found = gh_search(f"{qual} is:{kind} is:open archived:false")
        if not found:   # an empty scope is believed only when the same scope shows something (any state)
            control_empty(gh_search(f"{qual} is:{kind}")[:1], f"gh {kind} {qual}", key="number")
        for it in found:
            need(it, ["number", "title", "repository_url", "created_at", "updated_at"], "gh")
            m = re.search(r"/repos/([^/]+/[^/]+)$", it["repository_url"])
            if not m:
                raise SourceError("gh: item without a repository url")
            repo = m.group(1)
            key = f"{repo}#{it['number']}"
            if key in ids:
                continue
            ids.add(key)
            owner = omap.get(repo) or omap.get(repo.split("/")[1]) or os.environ.get("DREAMTEAM_LEAD_MAIL", "sen")
            out.append(item(f"gh_{kind}s", key, it["title"], owner, parse_iso(it["created_at"]),
                            parse_iso(it["updated_at"]), "open"))
    return out


# ---------------------------------------------------------------- friction ledgers
def split_cells(line):
    """Split a Markdown table line on its pipes, but not on an escaped pipe or one inside a code span. A code span opens
    with a run of N backticks and closes with the next run of exactly N (CommonMark), so ``a|b`` is one span."""
    cells, cur, run, esc, i = [], [], 0, False, 0
    n = len(line)
    while i < n:
        ch = line[i]
        if esc:
            cur.append(ch)
            esc = False
        elif ch == "\\" and not run:
            cur.append(ch)
            esc = True
        elif ch == "`":
            j = i
            while j < n and line[j] == "`":
                j += 1
            length = j - i
            cur.append(line[i:j])
            if not run:
                run = length
            elif run == length:
                run = 0
            i = j
            continue
        elif ch == "|" and not run:
            cells.append("".join(cur))
            cur = []
        else:
            cur.append(ch)
        i += 1
    cells.append("".join(cur))
    return cells


def table_rows(path, header_need, source, text=None):
    """(header, rows) of the first Markdown table whose header holds every word of header_need. Cells split on a bare
    pipe; a column is found by its header word (col()), never by position. A data line with too few cells, or a line
    with the pipes of a row but no outer pipe, is not silently dropped: it is counted in NOTES (the count is then a
    lower bound). A missing header is an error."""
    if text is None and not os.path.isfile(path):
        raise SourceError(f"{path}: not a readable file")
    header, rows, skipped, padded, extra, in_block = None, [], 0, 0, 0, False
    for ln in (text.splitlines() if text is not None else open(path, encoding="utf-8")):
        ln = ln.rstrip("\n")
        if not ln.strip() or (ln.lstrip().startswith("#") and not (header is not None and "|" in ln)):
            in_block = False
            continue
        if re.match(r"^\s*\|[\s:|-]+\|\s*$", ln):
            continue
        if not ln.lstrip().startswith("|"):
            if header is not None and (in_block or ln.count("|") >= 1):
                skipped += 1      # after the header, a line with a pipe (or inside the block) that is not a row: damaged
            continue
        parts = split_cells(ln.strip())
        # a table row may omit its trailing pipe (GFM): then the last part is a real cell, not the empty tail after a pipe
        cells = [c.strip() for c in (parts[1:-1] if parts[-1].strip() == "" else parts[1:])]
        if header is None:
            if all(any(w.lower() in c.lower() for c in cells) for w in header_need):
                header, in_block = [c.lower() for c in cells], True
            continue
        in_block = True
        if len(cells) < len(header):
            if len(cells) < 2:
                skipped += 1
                continue
            # a row with missing cells (the real ledger has some): its status cannot be proven closed, so it is
            # padded with empty cells (an empty Fix/Status reads as open) and counted in INFO, not dropped
            padded += 1
            cells = cells + [""] * (len(header) - len(cells))
        elif len(cells) > len(header):
            # more cells than the header: a stray pipe (not in a code span) shifted the columns. Both ledgers keep their
            # Fix/Status in the LAST column, so the extra cells are folded into the one before it and the last cell is
            # the status. A shifted cell must never read as closed by accident: such a row is closed only when its
            # last cell opens with a terminal word (fixed, shipped, ...), otherwise its status is blanked (= open).
            extra += 1
            folded = " | ".join(cells[len(header) - 2:-1])
            last = cells[-1]
            cells = cells[:len(header) - 2] + [folded] + [last]
            # the last cell is kept ONLY when it is explicitly terminal and the cells folded in front of it name nothing open
            # or unfinished ("Open: investigate pending output | done" is open); otherwise the status is blanked (= open)
            if (not EXPLICIT_TERMINAL.match(last) or re.search(r"\bopen\b", folded, re.I) or unfinished_anywhere(folded)
                    or unfinished_anywhere(last)):
                cells[-1] = ""
        rows.append(cells)
    if header is None:
        raise SourceError(f"{path}: no table header with {header_need} (the file shape changed?)")
    if padded or extra:
        add(INFO, source, ((f"{padded} row(s) with missing cells counted as open; " if padded else "") + (f"{extra} row(s) with extra cells: closed only if the last cell opens with a terminal word" if extra else "")).rstrip("; "))
    if skipped:
        add(NOTES, source, f"{skipped} table line(s) not parsed as rows (a lower bound)")
    return header, rows


def col(header, word, source):
    for i, h in enumerate(header):
        if word in h:
            return i
    raise SourceError(f"{source}: no '{word}' column in the header {header}")


UNFINISHED = re.compile(r"\b(pending|required|needed|failed|not verified|remaining|partial(ly)?|todo|still|but|however|until|waiting|blocked|not yet|follow-?up)\b|\?", re.I)


TERMINAL_START = re.compile(r"^\W*(fixed\b|fix:|shipped\b|merged\b|done\b|closed\b|resolved\b|declined\b|moot\b|wont\s*fix\b|won't fix\b)", re.I)
CLOSED_VERIFIED = re.compile(r"^\W*closed\s+verified\s+\d{4}-\d{2}-\d{2}\b", re.I)   # nebula's #428 shape (date included): a replay on current main proved it
LEFT_TO_DO = re.compile(r"\b(pending|needed|todo|not yet|not verified|still open|follow-?up (needed|row|below|pending))\b", re.I)
HEDGED_WORDS = re.compile(r"\b(partial(ly)?|incomplete|half[- ]done|in progress|work in progress|wip)\b", re.I)   # anywhere in the cell
HEDGED = re.compile(r"\b(partial(ly)?|still open|not verified|remaining work|not done)\b|\?", re.I)
STRONG_UNFINISHED = re.compile(r"\b(pending|needed|not verified|remaining|todo|not yet|follow-?up|blocked|failed|still open|waiting|awaiting|unresolved|not fixed|not done)\b", re.I)


# A Fix cell counts CLOSED only on positive evidence: it BEGINS with an explicit terminal marker and contains no unfinished
# word anywhere. Everything else (free text, a state like "Investigating" or "In review", an empty cell, junk) is OPEN, so the
# count errs high, never low (xreview rounds 1-13 each found another free-text shape that read closed by default).
EXPLICIT_TERMINAL = re.compile(
    r"^\W*(closed\b|fixed\b|fix:|done\b|merged\b|shipped\b|resolved\b|declined\b|moot\b|wont\s*fix\b|won't fix\b"
    r"|[0-9a-f]{7,40}\b|https://github\.com/\S+/pull/\d+)", re.I)
NOT_DONE_WORDS = re.compile(
    r"\b(investigating|in review|under review|reviewing|queued|planned|scheduled|tbd|unknown|unsure|needs?|need to|"
    r"should|will|to do|not started|open question)\b", re.I)


def unfinished_anywhere(text):
    return bool(HEDGED.search(text[:60]) or HEDGED_WORDS.search(text) or LEFT_TO_DO.search(text)
                or STRONG_UNFINISHED.search(text) or NOT_DONE_WORDS.search(text))


# the two terminal marks as friction-row.sh reads them. --shipped: its MARK, unanchored at the end ("... (#310)" is a
# mark). --closed: a reason and a date that end the part.
FIXED_MARK = re.compile(r"fixed: ([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+@)?[0-9a-f]{7,40} [0-9]{4}-[0-9]{2}-[0-9]{2}")
CLOSED_MARK = re.compile(r"closed: .+ \d{4}-\d{2}-\d{2}\s*")


MARK_DATE = re.compile(r"(\d{4}-\d{2}-\d{2})\s*$")
FIX_UNDONE = re.compile(r"\b(did ?n[o']t|does ?n[o']t|do ?n[o']t) (fix|work|help|hold)|\bnot (fixed|resolved|working)\b"
                        r"|\bstill (fail\w*|broken|open|red|block\w*|happen\w*)\b|\b(fail\w*|broken|block\w*) again\b"
                        r"|\bcame back\b|\bregressed\b|\breopen(ed|s)\b", re.I)
# phrases that say a fix did not hold (Oracle r2 on #711: "no longer fails" is a fix, so words alone are not enough;
# r3: not a bare "reopen" or "regression": "reopen with the exact blocked text if it recurs" closes 23 ledger rows)


def _mark_date_ok(d):
    """A mark's date is a real day and not later than tomorrow (a day of slack for time zones): a hand-edited closed
    mark dated ahead ("once #712 lands 2027-01-15") is a plan, not a close (Oracle on #711)."""
    try:
        return dt.date.fromisoformat(d) <= dt.date.today() + dt.timedelta(days=1)
    except ValueError:
        return False


def final_mark(fix):
    """True when the cell carries a closed or fixed mark with no reopened mark after it (the last one wins). The mark is
    the ruling: what the cell said before it, and the words of a closed reason, do not reopen the row. Not a mark
    (Oracle rows on #711, 12-29, each a hand edit friction-row.sh never writes): one dated later than tomorrow; a
    fixed mark whose own part goes on to say the fix did not hold. A later part that says the fix did not hold
    (FIX_UNDONE, which takes the ledger's STILL OPEN re-verification line too) reopens the row, as reopened: does. Quotes are not judged: the
    ledger quotes freely before real marks (r2: line 282 has 7)."""
    final = False
    parts = fix.split("; ")
    for i, part in enumerate(parts[1:], 1):
        m = FIXED_MARK.match(part)
        if m:
            if FIX_UNDONE.search(part[m.end():]):
                final = False   # a later fixed mark that says it failed reopens (Oracle r3 on #711)
            elif _mark_date_ok(part[m.end() - 10:m.end()]):
                final = True
        elif CLOSED_MARK.fullmatch(part):
            if _mark_date_ok(MARK_DATE.search(part).group(1)):
                final = True
        elif part.startswith("reopened: ") or FIX_UNDONE.search(part):
            final = False
    return final


def tf_open(fix):
    """TOOLING-FRICTION: OPEN unless the Fix cell begins with an explicit terminal marker (closed, fixed, done, merged,
    shipped, resolved, declined, moot, a commit sha or a PR link) AND names no unfinished work anywhere. An empty cell,
    "Open...", or anything unrecognised is open. (257 of 562 rows start with "Open", the number STRATEGY.md counted.)
    A --closed or --shipped mark closes the row whatever the cell begins with."""
    if final_mark(fix):
        return False
    if not fix.strip() or re.match(r"^\W*open\b", fix, re.I):
        return True
    if not EXPLICIT_TERMINAL.match(fix):
        return True
    return unfinished_anywhere(fix)


def plan_closed(status):
    return bool(re.match(r"^\W*(shipped|declined)\b", status, re.I)) and not UNFINISHED.search(status) and not HEDGED_WORDS.search(status)


def date_epoch(cell):
    """YYYY-MM-DD, or MM-DD (the plan ledger's form: this year, last year if that would be in the future)."""
    m = re.match(r"(\d{4})-(\d{2})-(\d{2})", cell)
    full = bool(m)
    if m:
        y, mo, d = map(int, m.groups())
    else:
        m = re.match(r"(\d{1,2})-(\d{1,2})\b", cell)
        if not m:
            return None
        mo, d = map(int, m.groups())
        y = dt.datetime.fromtimestamp(NOW, dt.timezone.utc).year
    try:
        e = int(dt.datetime(y, mo, d, tzinfo=dt.timezone.utc).timestamp())
        if not full and e > NOW + 86400:
            e = int(dt.datetime(y - 1, mo, d, tzinfo=dt.timezone.utc).timestamp())
    except ValueError:
        return None
    return e


def read_tooling_friction():
    override = os.environ.get("OPEN_WORK_TOOLING_FRICTION")
    if override:   # a file path given by hand: test mode only, because no freshness control can apply to it
        need_test_mode("OPEN_WORK_TOOLING_FRICTION", "tooling_friction")
        add(INFO, "tooling_friction", f"read from the override path {override}, no fetch and no freshness control")
        path, text = override, None
    else:
        repo = os.environ.get("OPEN_WORK_TF_REPO", os.path.join(HOME, "Projects/dreamteam"))
        path = os.path.join(repo, "docs/TOOLING-FRICTION.md")
        text = fresh_repo_text(repo, "docs/TOOLING-FRICTION.md", "tooling_friction", os.environ.get("OPEN_WORK_LEDGER_REF", "origin/main"))
    header, rows = table_rows(path, ["date", "tool", "fix"], "tooling_friction", text)
    di, ti, fi = col(header, "date", "tooling_friction"), col(header, "tool", "tooling_friction"), col(header, "fix", "tooling_friction")
    out, closed = [], 0
    for c in rows:
        if not tf_open(c[fi]):
            closed += 1
            continue
        born = date_epoch(c[di])
        what = " ".join(c[i] for i in range(len(c)) if i not in (di, ti, fi))
        rid = "tf-" + hashlib.sha1("|".join(c[:3]).encode()).hexdigest()[:8]
        out.append(item("tooling_friction", rid, f"{c[ti][:50]}: {what}", "nebula-management", born, born, "open"))
    if not out:
        control_empty([{"id": "closed-row"}] if closed else [], "tooling_friction")
    elif closed == 0:
        raise SourceError("tooling_friction: no row reads as closed: the open-rule or the file shape is wrong")
    return out


# ---------------------------------------------------------------- forks
FORK_DRIFT_MAX_DAYS = 9          # the CHECK runs weekly (Sun 06:40); a file older than this is a dead timer, not a zero
FORK_NO_DEBT = ("fork-only", "dormant")


def read_forks():
    """Our commits that upstream lacks, one item per fork that still owes some (JP 2026-12-15 14:38 "upstreaming all our
    fixes for all our forks"). The list is the catalog's and the count is realmwatch's fork-drift: this reader only reads
    ~/.realmwatch/fleetwatch/fork-drift.json, no new list of forks. A fork owes what its row says:
      decision fork-only or dormant (the catalog's `upstreaming`)  -> nothing, by decision (Sen 15:16);
      `owed` (the owner-confirmed count)                           -> that, and the item says confirmed;
      otherwise `ahead` (ours, patch-absent upstream, unconfirmed) -> that, and the item says unconfirmed.
    A retired fork owes nothing. Fail closed: a file that is missing, unparsable, older than FORK_DRIFT_MAX_DAYS, a row
    without the `decision`/`ahead` keys (realmwatch #666 not deployed: the count is then the old raw one), a fork the
    check could not measure, or a count that is not a plain integer, is an error, never a zero."""
    override = os.environ.get("OPEN_WORK_FORK_DRIFT")
    if override:
        need_test_mode("OPEN_WORK_FORK_DRIFT", "forks")
        add(INFO, "forks", f"read from the override path {override}, no staleness control from the host")
        path = override
    else:
        base = os.environ.get("REALM_FLEETWATCH_DIR") or os.path.join(os.environ.get("REALM_STATE_DIR") or os.path.join(HOME, ".realmwatch"), "fleetwatch")
        path = os.path.join(base, "fork-drift.json")
    try:
        with open(path, encoding="utf-8") as f:
            doc = json.load(f)
    except (OSError, ValueError) as e:
        raise SourceError(f"forks: {path} unreadable ({type(e).__name__}): the fork-drift CHECK has not written it here")
    if not isinstance(doc, dict) or not isinstance(doc.get("rows"), list) or not doc["rows"]:
        raise SourceError("forks: fork-drift.json has no rows: the reader cannot see any fork, so no zero")
    ran = doc.get("ran_at")
    if not isinstance(ran, (int, float)) or isinstance(ran, bool):
        raise SourceError("forks: fork-drift.json carries no ran_at: its age cannot be told")
    if (NOW - ran) > FORK_DRIFT_MAX_DAYS * 86400:
        raise SourceError(f"forks: fork-drift.json is {round((NOW - ran) / 86400, 1)} d old (limit {FORK_DRIFT_MAX_DAYS}): the weekly CHECK is not running")
    out, decided = [], 0
    for r in doc["rows"]:
        if not isinstance(r, dict) or "repo" not in r or "state" not in r:
            raise SourceError("forks: a fork-drift row lacks repo/state (the reader's schema changed?)")
        need(r, ["decision", "ahead"], f"forks: {r['repo']}")
        if r["state"] == "retired":
            continue
        if r["state"] == "fail" or r.get("timeout"):
            raise SourceError(f"forks: {r['repo']} was not measured ({r.get('error') or r['state']}): its debt is unknown")
        if r["decision"] in FORK_NO_DEBT:
            decided += 1
            continue
        owed, ahead = r.get("owed"), r["ahead"]
        for name, v in (("owed", owed), ("ahead", ahead)):
            if v not in ("", None) and (not isinstance(v, int) or isinstance(v, bool) or v < 0):
                raise SourceError(f"forks: {r['repo']} {name}={v!r} is not a count")
        if owed not in ("", None):
            n, how = owed, "owner-confirmed"
        elif isinstance(ahead, int):
            n, how = ahead, "unconfirmed (ours, patch-absent upstream; brand layers and fixes upstream took rewritten are not removed)"
        else:
            raise SourceError(f"forks: {r['repo']} has no ahead count")
        if n > 0:
            basis = f"; basis {r['ahead_basis']}" if r.get("ahead_basis") else ""
            out.append(item("forks", f"fork-{r['repo']}", f"{r['repo']}: {n} commits to upstream, {how}{basis}",
                            r.get("owner") or "", int(ran), int(ran), "open"))
    add(INFO, "forks", f"{decided} fork(s) owe nothing by decision (fork-only or dormant); the file is from {iso(int(ran))}")
    return out


def read_plan_friction():
    override = os.environ.get("OPEN_WORK_PLAN_FRICTION")
    if override:
        need_test_mode("OPEN_WORK_PLAN_FRICTION", "plan_friction")
        add(INFO, "plan_friction", f"read from the override path {override}, no freshness control")
        path, text = override, None
    else:
        repo = os.environ.get("OPEN_WORK_PLAN_REPO", os.path.join(HOME, "srv/plan.realm.watch"))
        path = os.path.join(repo, "docs/FRICTION.md")
        text = local_repo_text(repo, "docs/FRICTION.md", "plan_friction")
    header, rows = table_rows(path, ["date", "status"], "plan_friction", text)
    di, si = col(header, "date", "plan_friction"), col(header, "status", "plan_friction")
    gi = 1 if len(header) > 1 and si != 1 and di != 1 else (0 if di != 0 else 1)
    out, closed = [], 0
    for c in rows:
        if plan_closed(c[si]):
            closed += 1
            continue
        born = date_epoch(c[di])
        rid = "pf-" + hashlib.sha1("|".join(c[:2]).encode()).hexdigest()[:8]
        out.append(item("plan_friction", rid, c[gi], "plan-62", born, born, c[si].split()[0].lower() if c[si] else "open"))
    if not out:
        control_empty([{"id": "closed-row"}] if closed else [], "plan_friction")
    elif closed == 0:
        raise SourceError("plan_friction: no row reads as shipped/declined: the status rule or the file shape is wrong")
    return out


# ---------------------------------------------------------------- deferrals
DEFERRAL_BULLET = re.compile(r"^\s*[-*]\s+(?P<lane>[^·\n]+?)\s+·\s+(?P<rest>\S.*?·.*?\S)\s*$")
# a state word, not prose: at the start of a field or right after a separator ("…, done 09:12", "pins: moot …"), never
# inside a sentence ("it is done when …"; Sen 12-19 08:2x on #523)
DEFERRAL_CLOSED = re.compile(r"(?:^|[·,;:(]\s*)(done|closed|moot)\b", re.I)


def deferral_bullets(path):
    """Sen's running list (12-18 onward): one deferral per '- <lane/owner> · <when> · <text>' line; the lane is the first
    field, the state open unless the line says done, closed or moot. [(lane, rest, line)]"""
    out = []
    try:
        lines = open(path, encoding="utf-8").read().splitlines()
    except (OSError, UnicodeDecodeError) as e:
        raise SourceError(f"{path}: not readable ({type(e).__name__})")
    for ln in lines:
        m = DEFERRAL_BULLET.match(ln)
        if m:
            out.append((m["lane"].strip(), m["rest"].strip(), ln.strip()))
    return out


def read_deferrals():
    d = os.environ.get("OPEN_WORK_DEFERRALS_DIR", os.path.join(HOME, "Projects/dreamteam/scratch/rollcall-2026-10-05"))
    if not os.path.isdir(d):
        raise SourceError(f"{d}: not a readable directory")
    files = sorted(f for f in os.listdir(d) if re.fullmatch(r"DEFERRALS-\d{4}-\d{2}-\d{2}\.md", f))
    if not files:
        raise SourceError(f"{d}: no DEFERRALS-<date>.md")
    newest = files[-1]
    # Syncthing'd, untracked files cannot be fetched, so their freshness is checked from what the folder shows
    latest_m = max(files, key=lambda f: os.path.getmtime(os.path.join(d, f)))
    if latest_m != newest:
        add(NOTES, "deferrals", f"{latest_m} was modified after the newest-by-name {newest}: which list is current is unclear (a lower bound)")
    newest_m = int(os.path.getmtime(os.path.join(d, newest)))
    add(INFO, "deferrals", f"{newest} modified {iso(newest_m)}")
    max_d = int(os.environ.get("OPEN_WORK_DEFERRALS_MAX_AGE_D", "14"))
    named = int(dt.datetime.strptime(newest[len("DEFERRALS-"):-len(".md")], "%Y-%m-%d").replace(tzinfo=dt.timezone.utc).timestamp())
    if (NOW - named) / 86400 > max_d:   # the snapshot's own date, which a copy or a touch cannot refresh
        add(NOTES, "deferrals", f"the newest list is dated {newest[len('DEFERRALS-'):-3]}, {(NOW - named) / 86400:.0f} d old (limit {max_d} d): the sweep may have moved on to a list this host has not received (a lower bound)")
    if (NOW - newest_m) / 86400 > max_d:
        add(NOTES, "deferrals", f"the newest list, {newest}, was last modified {(NOW - newest_m) / 86400:.0f} d ago (limit {max_d} d): the sweep may have moved on to a list this host has not received (a lower bound)")
    triage =os.environ.get("OPEN_WORK_DEFERRALS_TRIAGE", os.path.join(HOME, "Projects/dreamteam/scratch/open-work/deferrals-triage.md"))
    # both inputs are Syncthing'd and untracked, so neither can be fetched: a conflict or half-written file beside either
    # one (the list, or the triage file whose closures are subtracted from it) makes the count a lower bound
    for folder in sorted({d, os.path.dirname(os.path.abspath(triage))}):
        if os.path.isdir(folder):
            partial = [f for f in os.listdir(folder) if ".sync-conflict-" in f or (f.startswith(".syncthing.") and f.endswith(".tmp"))]
            if partial:
                add(NOTES, "deferrals", f"{len(partial)} Syncthing conflict or partial file(s) in {folder}: an input may be mid-sync (a lower bound)")
    closed_ids = set()
    if os.path.isfile(triage):
        for ln in open(triage, encoding="utf-8"):
            # the triaged row is named in the FIRST cell ("row (snippet, id)") and its class is the SECOND: only that
            # cell's last backticked id closes, never an id mentioned in the evidence ("duplicate of `bbbbbbbb`")
            cells = [c.strip() for c in split_cells(ln.strip())[1:-1]] if ln.lstrip().startswith("|") else []
            if len(cells) >= 2 and cells[1] in ("CLOSE-DONE", "CLOSE-MOOT", "DUP", "WONTDO"):
                ids = re.findall(r"`([0-9a-f]{8})`", cells[0])
                if ids:
                    closed_ids.add(ids[-1])
    try:
        header, allrows = table_rows(os.path.join(d, newest), ["lane", "row", "state"], "deferrals")
    except SourceError as e:              # Sen's lists since 12-18 are bullets, not a table (Sen 12-19 08:1x)
        bullets = deferral_bullets(os.path.join(d, newest))
        if not bullets:
            raise SourceError(f"{e} and no '- <lane> · <when> · <text>' bullets either") from e
        out = []
        for lane, rest, line in bullets:
            ids = re.findall(r"\b[0-9a-f]{8}\b", rest)
            rid = ids[0] if ids else "d-" + hashlib.sha1(line.encode()).hexdigest()[:8]
            if rid in closed_ids or DEFERRAL_CLOSED.search(rest):
                continue
            out.append(item("deferrals", rid, rest[:160], lane, None, None, "open"))
        add(INFO, "deferrals", f"{newest}: read as a bullet list ({len(bullets)} bullets)")
        return out
    li, ri, si, ii = (col(header, w, "deferrals") for w in ("lane", "row", "state", "item"))
    rows = [c for c in allrows if re.fullmatch(r"[0-9a-f]{8}", c[ri])]
    if len(rows) != len(allrows):
        add(NOTES, "deferrals", f"{len(allrows) - len(rows)} row(s) without a Flow id not counted (a lower bound)")
    if not rows:
        raise SourceError(f"{newest}: no rows with a Flow id parsed")
    out = []
    for c in rows:
        if c[ri] in closed_ids:
            continue
        out.append(item("deferrals", c[ri], c[ii], c[li], None, None, c[si]))
    return out


# ---------------------------------------------------------------- branches, handoffs
def roots(name, default):
    rs = [os.path.expanduser(r) for r in os.environ.get(name, default).split(":") if r]
    for r in rs:
        if not os.path.isdir(r):
            raise SourceError(f"{r}: not a readable directory (root of {name})")
    return rs


def read_branches():
    rs = roots("OPEN_WORK_UNPUSHED_ROOTS", f"{HOME}/Projects:{HOME}/srv")
    pre = ["ionice", "-c3", "nice", "-n", "15"] if os.environ.get("OPEN_WORK_NO_IONICE") != "1" else []
    argv = pre + ["python3", "-I", os.path.join(HERE, "unpushed_commits.py"), str(NOW), "0"] + rs
    try:
        p = subprocess.run(argv, capture_output=True, text=True, timeout=WALK_TIMEOUT, stdin=subprocess.DEVNULL)
    except (FileNotFoundError, subprocess.TimeoutExpired) as e:
        raise SourceError(f"unpushed_commits: {e}")
    if p.returncode != 0 or not re.search(r"^RESULT repos=(\d+) ", p.stdout, re.M):
        raise SourceError(f"unpushed_commits: exit {p.returncode}, no RESULT line")
    if int(re.search(r"^RESULT repos=(\d+) ", p.stdout, re.M).group(1)) == 0:
        raise SourceError("unpushed_commits: looked at 0 repositories: it cannot see (no zero)")
    out = []
    for ln in p.stdout.splitlines():
        if ln.startswith("RESULT "):
            continue
        f = ln.split("\t")
        if f[0] == "error":
            raise SourceError(f"unpushed_commits: a repository could not be read ({f[1] if len(f) > 1 else '?'}): a partial read is no count")
        if f[0] not in ("ahead", "no-remote") or len(f) < 4 or not f[3].isdigit():
            raise SourceError(f"unpushed_commits: unparsed record {ln[:60]!r}")
        born = int(f[3]) or None
        out.append(item("branches", f[1], f"{f[0]}: {f[2]} commit(s)", "", born, born, f[0]))
    return out


def read_handoffs():
    rs = roots("OPEN_WORK_HANDOFF_ROOTS", f"{HOME}/Projects:{HOME}/srv:{HOME}/.claude/projects")
    nd = int(os.environ.get("OPEN_WORK_HANDOFF_DAYS", "7"))
    pre = ["ionice", "-c3", "nice", "-n", "15"] if os.environ.get("OPEN_WORK_NO_IONICE") != "1" else []
    found, denied = [], 0
    prune = ["(", "-name", ".git", "-o", "-name", "node_modules", "-o", "-name", ".venv", "-o", "-name", "venv", "-o",
             "-name", "vendor", "-o", "-name", "__pycache__", "-o", "-name", ".stversions", "-o", "-name", ".cache", ")", "-prune", "-o"]
    for r in rs:
        argv = pre + ["find", "-H", r, "-maxdepth", HANDOFF_DEPTH] + prune + ["-name", "HANDOFF*.md", "-type", "f", "-printf", "%T@\t%p\n"]
        try:
            p = subprocess.run(argv, capture_output=True, text=True, timeout=WALK_TIMEOUT, stdin=subprocess.DEVNULL)
        except (FileNotFoundError, subprocess.TimeoutExpired) as e:
            raise SourceError(f"handoffs: {e}")
        errs = [ln for ln in p.stderr.splitlines() if ln.strip()]
        # find exits 1 for directories it may not enter. Those are counted and said; any other complaint is an error.
        # A path that vanishes while find walks a busy tree ("No such file or directory") is counted the same way: it is gone,
        # but a count taken during churn is not a complete census, so the note says lower bound. Anything else is an error,
        # and the message names the line that tripped it (not just the first line).
        tolerated = ("Permission denied", "No such file or directory")
        bad = [ln for ln in errs if not any(t in ln for t in tolerated)]
        if p.returncode not in (0, 1) or (p.returncode == 1 and not errs) or bad:
            raise SourceError(f"handoffs: find exit {p.returncode}: {(bad or errs or [''])[0][:160]}")
        denied += len(errs)
        for ln in p.stdout.splitlines():
            t, _, path = ln.partition("\t")
            found.append((int(float(t)), path))
    SCOPE["handoffs"] = f"find -maxdepth {HANDOFF_DEPTH} under {':'.join(rs)}; pruned: .git node_modules .venv venv vendor __pycache__ .stversions .cache"
    if denied:
        NOTES["handoffs"] = f"{denied} directories not readable or vanished during the walk, skipped (a lower bound)"
    if not found:
        raise SourceError("handoffs: no HANDOFF*.md of any age under the roots: the reader cannot see (no zero)")
    return [item("handoffs", p, os.path.basename(p), os.path.basename(os.path.dirname(os.path.dirname(p))) or "", t, t, "stale")
            for t, p in sorted(found) if NOW - t > nd * 86400]


READERS = {"flow": read_flow, "asks": read_asks, "gh_prs": lambda: read_gh("pr"), "gh_issues": lambda: read_gh("issue"),
           "tooling_friction": read_tooling_friction, "plan_friction": read_plan_friction, "deferrals": read_deferrals,
           "branches": read_branches, "handoffs": read_handoffs, "forks": read_forks}


STALE_DAYS = 14


def summarize(doc):
    """(status, fact, snapshot): fail when any source errored, warn while any item is unowned or untouched for
    STALE_DAYS, ok otherwise. Sources that cannot say when they were touched (asks, deferrals) are not counted stale."""
    srcs, errs, counts, stale, unowned = doc["sources"], [], {}, 0, 0
    for name, s in srcs.items():
        if s["status"] != "ok":
            errs.append(name)
            continue
        counts[name] = s["count"]
        for it in s["items"]:
            stale += 1 if it["age_days"] is not None and it["last_touch"] and (NOW - parse_iso(it["last_touch"])) > STALE_DAYS * 86400 else 0
            unowned += 1 if not it["owner"] else 0
    parts = ", ".join(f"{n} {c}" for n, c in counts.items())
    asks_split_ = (srcs.get("asks") or {}).get("split")
    if asks_split_ and "asks" in counts:
        parts = parts.replace(f"asks {counts['asks']}", f"asks {counts['asks']} (jp {asks_split_['jp']} of which {asks_split_['on_now_jp']} on now, household {asks_split_['household']}, other {asks_split_['other']})", 1)
    total = sum(counts.values())
    snap = {"date": dt.datetime.fromtimestamp(NOW).strftime("%Y-%m-%d"), "ts": doc["ts"], "counts": counts, "total": total,
            "stale_14d": stale, "unowned": unowned, "errors": errs}
    if asks_split_:
        snap["asks_split"] = asks_split_
    if errs:
        return "fail", f"{len(errs)} source(s) unreadable ({', '.join(errs)}): their counts are unknown, not zero; read: {parts or 'none'}", snap
    notes = [n for n in srcs if srcs[n].get("note")]
    status = "ok" if stale == 0 and unowned == 0 and not notes else "warn"
    tail = f"; lower bound for {', '.join(notes)} ({srcs[notes[0]]['note'][:60]})" if notes else ""
    snap["lower_bound"] = notes
    return status, f"{total} open: {parts}; {stale} untouched {STALE_DAYS} d or more, {unowned} without an owner{tail}", snap


def main(argv):
    if argv[1:2] == ["--summarize"] and len(argv) == 3:
        status, fact, snap = summarize(json.load(open(argv[2])))
        print(status)
        print(fact)
        print(json.dumps(snap, sort_keys=True))
        return 0
    only = None
    if argv[1:2] == ["--only"] and len(argv) == 3:
        only = argv[2].split(",")
        if any(o not in READERS for o in only):
            print("open_work: unknown source in --only", file=sys.stderr)
            return 22
    elif len(argv) > 1:
        print("usage: open_work.py [--only a,b]", file=sys.stderr)
        return 22
    res = {}
    for name, fn in READERS.items():
        if only and name not in only:
            continue
        try:
            items = fn()
            res[name] = {"status": "ok", "count": len(items), "items": items}
            if NOTES.get(name):
                res[name]["note"] = NOTES[name]
            if INFO.get(name):
                res[name]["info"] = INFO[name]
            if SCOPE.get(name):
                res[name]["scope"] = SCOPE[name]
            if SPLIT.get(name):
                res[name]["split"] = SPLIT[name]
        except SourceError as e:
            res[name] = {"status": "error", "count": None, "error": str(e), "items": []}
        except Exception as e:  # a reader bug is an error, never a zero
            res[name] = {"status": "error", "count": None, "error": f"{type(e).__name__}: {e}", "items": []}
    print(json.dumps({"schema": 1, "ts": iso(NOW), "sources": res}, indent=1))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
