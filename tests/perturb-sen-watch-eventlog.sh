#!/usr/bin/env bash
# dreamteam — tests/perturb-sen-watch-eventlog.sh: each mutant of the event log in sen-watch.sh, applied to a COPY of the
# tree one at a time, must turn tests/test-sen-watch-eventlog.sh red. Prints "killed N of M"; exit 1 when one survives.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/base/scripts" "$TMP/base/tests"
cp -p "$ROOT/scripts/sen-watch.sh" "$TMP/base/scripts/"; cp -p "$ROOT/tests/test-sen-watch-eventlog.sh" "$TMP/base/tests/"
bash "$TMP/base/tests/test-sen-watch-eventlog.sh" > "$TMP/baseline.out" 2>&1 || { echo "baseline is red: not perturbing"; tail -3 "$TMP/baseline.out"; exit 1; }
# name <TAB> old text <TAB> new text (python str.replace on scripts/sen-watch.sh, exactly one occurrence required)
MUTANTS=$(cat <<'EOF'
M1 log never written	        if ev:\n            keep(line)	        pass
M2 log before delivery	        line = s\n        while s:\n            try:\n                s = s[os.write(1, s):]\n            except BlockingIOError:\n                select.select([], [1], [])\n        if ev:\n            keep(line)	        line = s\n        if ev:\n            keep(line)\n        while s:\n            try:\n                s = s[os.write(1, s):]\n            except BlockingIOError:\n                select.select([], [1], [])
M3 log error stops the writer	    except OSError:\n        return\n	    except OSError:\n        raise\n
M4 log written in two writes	        os.write(fd, time.strftime("%H:%M:%S ").encode() + line)	        os.write(fd, time.strftime("%H:%M:%S ").encode()); os.write(fd, line)
M5 no stamp	        os.write(fd, time.strftime("%H:%M:%S ").encode() + line)	        os.write(fd, line)
M6 world-readable log	os.O_CLOEXEC, 0o600)	os.O_CLOEXEC, 0o644)
M7 no default dir	export SEN_WATCH_EVENTLOG_DIR="${SEN_WATCH_EVENTLOG_DIR:-$STATE/events}"	export SEN_WATCH_EVENTLOG_DIR="${SEN_WATCH_EVENTLOG_DIR:-}"
M8 prune everything old	-name '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9].log' \\	\\
M9 prune never called	\neventlog_prune\n# emit_seen	\n# emit_seen
M10 dispatch DOWN printed bare	wz-dispatch)\\n' | lineout ''; fi	wz-dispatch)\\n'; fi
M11 python3-missing line not logged	"$m" >> "$d/$(date +%Y-%m-%d).log"	"$m" > /dev/null
M12 prune takes directories	-maxdepth 1 -type f 	-maxdepth 1 
M13 prune descends	-maxdepth 1 -type f	-type f
M14 prune window ignored	-mtime +"${SEN_WATCH_EVENTLOG_DAYS:-14}"	-mtime +14
EOF
)
total=0; killed=0
while IFS=$'\t' read -r name old new; do
  [ -n "$name" ] || continue
  total=$((total + 1)); d="$TMP/m$total"; cp -a "$TMP/base" "$d"
  if ! python3 -I - "$d/scripts/sen-watch.sh" "$old" "$new" <<'PY'
import sys
p, a, b = sys.argv[1], sys.argv[2].encode().decode("unicode_escape"), sys.argv[3].encode().decode("unicode_escape")
t = open(p).read()
if t.count(a) != 1:
    sys.exit("old text found %d times" % t.count(a))
open(p, "w").write(t.replace(a, b))
PY
  then echo "NOT APPLIED  $name"; continue; fi
  out=$(bash "$d/tests/test-sen-watch-eventlog.sh" 2>&1); n=$(grep -c '^FAIL' <<<"$out")
  if [ "$n" -gt 0 ]; then killed=$((killed + 1)); echo "killed       $name ($n FAIL, first: $(grep -m1 '^FAIL' <<<"$out" | cut -c1-90))"
  else echo "SURVIVED     $name"; fi
  rm -rf "$d"
done <<<"$MUTANTS"
echo "killed $killed of $total"; [ "$killed" -eq "$total" ]
