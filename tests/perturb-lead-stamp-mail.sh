#!/bin/bash
# By hand, not under run.sh: one mutant per rule of lead-stamp's lane mail (Flow 3b1fbcd2). Each must turn
# tests/test-lead-stamp.sh red; a mutant whose text is not found exactly once is NOT APPLIED and tests nothing.
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
W="$(mktemp -d -p "${TMPDIR:-$HOME/.cache}" perturb-lsm.XXXXXX)" || exit 1
trap 'rm -rf -- "$W"' EXIT
red=0; green=0; na=0; herr=0
# suite: run the copy's suite; src = its exit status, nfail = its FAIL lines, last = its summary line
suite() { local o; o=$(bash "$W/t/tests/test-lead-stamp.sh" 2>&1); src=$?; nfail=$(grep -c '^FAIL: ' <<<"$o"); last=$(tail -n 1 <<<"$o"); }
# a mutant is RED only when the suite exits non-zero with FAIL lines and a summary that counts them; GREEN only on a
# clean pass; anything else (a crash, no summary, a non-zero exit with no FAIL line) is a HARNESS ERROR (r1 #5)
verdict() {
  suite
  if [ "$src" -ne 0 ] && [ "$nfail" -gt 0 ] && [[ "$last" =~ ^lead-stamp:\ [0-9]+\ passed,\ ([1-9][0-9]*)\ failed$ ]] && [ "${BASH_REMATCH[1]}" -eq "$nfail" ]; then
    echo "red ($last): $1"; red=$((red+1))
  elif [ "$src" -eq 0 ] && [ "$nfail" -eq 0 ] && [[ "$last" =~ ,\ 0\ failed$ ]]; then
    echo "STILL GREEN: $1"; green=$((green+1))
  else
    echo "HARNESS ERROR (exit $src, $nfail FAIL lines, last: ${last:0:80}): $1"; herr=$((herr+1))
  fi
}
fresh() { rm -rf -- "${W:?}/t"; mkdir -p "$W/t"; cp -a "$ROOT/scripts" "$ROOT/tests" "$ROOT/config.json" "$W/t/"; }
mutate() { # name, from, to (in scripts/lead-stamp)
  fresh
  python3 -I - "$W/t/scripts/lead-stamp" "$2" "$3" <<'P' || { echo "NOT APPLIED: $1"; na=$((na+1)); return; }
import sys
p, a, b = sys.argv[1:4]
s = open(p).read()
if s.count(a) != 1:
    sys.exit(1)
open(p, "w").write(s.replace(a, b))
P
  verdict "$1"
}
mutate2() { # name, from1, to1, from2, to2: one rule written in two places
  fresh
  python3 -I - "$W/t/scripts/lead-stamp" "$2" "$3" "$4" "$5" <<'P' || { echo "NOT APPLIED: $1"; na=$((na+1)); return; }
import sys
p, a, b, c, d = sys.argv[1:6]
s = open(p).read()
if s.count(a) != 1 or s.count(c) != 1:
    sys.exit(1)
open(p, "w").write(s.replace(a, b).replace(c, d))
P
  verdict "$1"
}
fresh
suite  # the baseline: exit 0, a summary with 0 failed and no FAIL line, or nothing below means anything
if [ "$src" -eq 0 ] && [ "$nfail" -eq 0 ] && [[ "$last" =~ ^lead-stamp:\ [0-9]+\ passed,\ 0\ failed$ ]]; then echo "baseline green: $last"
else echo "BASELINE NOT GREEN (exit $src, $nfail FAIL lines): $last"; exit 2; fi
mutate "any --mail text is taken as a lane" 'LANE = re.compile(r"^[a-z0-9][a-z0-9_.-]{0,63}@[a-z0-9][a-z0-9.-]{0,63}$")' 'LANE = re.compile(r"^.+$")'
mutate "a failed mail still exits 0" "          f\"mail it by hand: {text}\", file=sys.stderr)
    return 6" "          f\"mail it by hand: {text}\", file=sys.stderr)
    return 0"
mutate "a dry run sends the mail" "    if dry:
        print(f\"mail {lane}: {text}\")
        return 0
    am =" "    am ="
mutate "the sen-stamp line carries a short sha" '    body = f"sen-stamp: {first}"' '    body = f"sen-stamp: {first[:8]}"'
mutate "the sen-stamp reads the head once" '    if not dry and head() != first:
        raise Refused("the head moved while stamping' '    if False:
        raise Refused("the head moved while stamping'
mutate "a ruling may carry --mail" "            if not (a.ruling and a.text_file) or a.sen_stamp or a.mail:" "            if not (a.ruling and a.text_file) or a.sen_stamp:"
mutate "the mail names a short sha" '    return f"stamped {target} at {sha}: merge --gated-sha{cond}"' '    return f"stamped {target} at {sha[:8]}: merge --gated-sha{cond}"'
mutate "r1#1: a POST answer with no comment id is taken as posted" '    return cid if isinstance(cid, int) and not isinstance(cid, bool) and cid > 0 else None' '    return cid if cid is not None else 9000000001'
mutate "r1#1: the sen-stamp preview branch is 'got is None' again" '    if dry:
        post(owner, repo, n, body, dry)
        return mail_lane(lane, target, first, dry, cond)
    cid = posted_id(post(owner, repo, n, body, dry))
    if cid is None:
        return no_id("sen-stamp", target)' '    got = post(owner, repo, n, body, dry)
    if got is None:
        return mail_lane(lane, target, first, dry, cond)
    cid = got.get("id")'
mutate "a stamp without --mail goes ahead" "        if not a.mail or not LANE.fullmatch(a.mail):" "        if a.mail and not LANE.fullmatch(a.mail):"
mutate "the signed stamp mails before its read-back verifies" '    if checked_after_post("comment", cid, verify):' '    mail_lane(lane, target, head, dry)
    if checked_after_post("comment", cid, verify):'
mutate "the sen-stamp mails before its read-back verifies" '    if checked_after_post("sen-stamp", cid, verify):' '    mail_lane(lane, target, first, dry)
    if checked_after_post("sen-stamp", cid, verify):'
mutate2 "r1#2: a read-back that is not an object is neither refused nor caught (exit 1, not 4)" '    if not isinstance(r, dict):
        raise ToolFailed' '    if False:
        raise ToolFailed' 'ValueError, TypeError, AttributeError, KeyError,' 'ValueError, TypeError, KeyError,'
mutate "r1#3: the address is matched, not fullmatched" '        if not a.mail or not LANE.fullmatch(a.mail):' '        if not a.mail or not LANE.match(a.mail):'
mutate "r1#5: the mail has no timeout of its own" 'text=True, timeout=secs)' 'text=True, timeout=None)'
mutate2 "r2#1: an infinite timeout reaches the mail call uncaught (exit 1, not 6)" '    if not (math.isfinite(secs) and 0 < secs <= 3600):' '    if not (secs == secs and 0 < secs):' 'ValueError, OverflowError) as exc:' 'ValueError) as exc:'
mutate "r2#1: a timeout of over an hour is taken" '0 < secs <= 3600):' '0 < secs):'
# Flow 343a0ea8 (2026-12-25): the ruling's condition travels in the mail
mutate "the mail drops the ruling's condition" '    return f"stamped {target} at {sha}: merge --gated-sha{cond}"' '    return f"stamped {target} at {sha}: merge --gated-sha"'
mutate "the merge word is read case-blind (a MERGE verdict is quoted)" 'MERGE_WORD = re.compile(r"(?<![\w./-])[Mm]erge(?![\w/-]|\.\w)")' 'MERGE_WORD = re.compile(r"(?<![\w./-])merge(?![\w/-]|\.\w)", re.I)'
mutate "the quote starts at the merge word, not at its sentence" '        sent = body[start:' '        sent = body[m.start():'
mutate "the merge word must be followed by a space" 'MERGE_WORD = re.compile(r"(?<![\w./-])[Mm]erge(?![\w/-]|\.\w)")' 'MERGE_WORD = re.compile(r"(?<![\w./-])[Mm]erge(?=\s)")'
mutate "a cut sentence is not said to be cut" ' " (cut: read the ruling before merging)"' ' ""'
mutate "the oldest ruling is quoted, not the newest" '    for c in reversed(cs):' '    for c in cs:'
mutate "a collaborator's ruling is quoted" 'RULERS = {"OWNER", "MEMBER"}' 'RULERS = {"OWNER", "MEMBER", "COLLABORATOR"}'
mutate "an untrusted ruling is quoted" '        if str(c.get("author_association") or "").upper() not in RULERS:
            continue
        lines = str(c.get("body")' '        lines = str(c.get("body")'
mutate "a comment that only quotes a ruling counts as one" '        if QUOTED.match(lines[0]) or not _plain' '        if not _plain'
mutate "an HTML quote counts as a ruling" '(?:>|<blockquote\b)' '(?:>)'
mutate "an indented quote counts as a ruling" 're.compile(r"\s*(?:>' 're.compile(r"(?:>'
mutate "a ruling written by hand is skipped" '        if QUOTED.match(lines[0]) or not _plain' '        if not _one(lines, "lead-ruling: v1 ") or QUOTED.match(lines[0]) or not _plain'
mutate "no merge sentence reads as no condition" "            return f' · ruling {cid}: no sentence with the word \"merge\" was found: read the ruling before merging'" '            return f" · ruling {cid}: no condition line"'
mutate "a ruling text with its own token line is posted" '    if any(x.startswith("lead-ruling: v1 ") for x in text.split("\n")):' '    if False:'
echo "---"
echo "$red red, $green still green, $na not applied, $herr harness errors"
[ "$green" -eq 0 ] && [ "$na" -eq 0 ] && [ "$herr" -eq 0 ]
