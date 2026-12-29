#!/usr/bin/env bash
# test-train-gate-doc.sh — docs/TRAIN-GATE.md (Sen 2026-12-27, the Jan-5 drain ruling) stays true to the repo:
#   1. it exists and has the six parts the ruling names: build, run, merge order, the equality check, the freeze, the bisect;
#   2. it keeps the ruling's limits: at most 8 PRs a train, and each PR keeps its own review, red-first and mutants;
#   3. every scripts/<name> it names exists in this tree;
#   4. every --flag it gives pr-merge.sh is one pr-merge.sh's usage line accepts.
# A doc that names a script or flag that is gone fails here, so the page other lanes copy cannot rot quietly.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
D="$ROOT/docs/TRAIN-GATE.md"
f=0; n=0
ok()  { n=$((n+1)); echo "  ok: $1"; }
bad() { n=$((n+1)); f=$((f+1)); echo "  FAIL: $1"; }

if [ -f "$D" ]; then ok "docs/TRAIN-GATE.md exists"; else bad "docs/TRAIN-GATE.md exists"; fi
doc=$(cat "$D" 2>/dev/null || true)

# 1. the six parts, each a "## " heading
for h in "Build" "Run" "Merge order" "Equality check" "Freeze" "Bisect"; do
  if printf '%s\n' "$doc" | grep -qiE "^## ([0-9]+\. )?$h\b"; then ok "has a '## $h' part"; else bad "has a '## $h' part"; fi
done

# 2. the ruling's limits
if printf '%s\n' "$doc" | grep -qiE 'at most 8 PRs'; then ok "says at most 8 PRs a train"; else bad "says at most 8 PRs a train"; fi
for w in "review" "red-first" "mutants"; do
  if printf '%s\n' "$doc" | grep -qi -- "$w"; then ok "names '$w' as kept per PR"; else bad "names '$w' as kept per PR"; fi
done

# 3. every scripts/<name> it names exists
names=$(printf '%s\n' "$doc" | grep -oE 'scripts/[A-Za-z0-9._-]+\.(sh|py)' | sort -u)
if [ -z "$names" ]; then bad "names at least one script"; fi
for s in $names; do
  if [ -f "$ROOT/$s" ]; then ok "$s exists"; else bad "$s exists (named in the doc, missing in the tree)"; fi
done

# 4. every pr-merge.sh flag it uses is in pr-merge.sh's usage line
usage=$(grep -m1 '^usage()' "$ROOT/scripts/pr-merge.sh" 2>/dev/null || true)
flags=$(printf '%s\n' "$doc" | grep 'pr-merge\.sh' | grep -oE -- '--[a-z][a-z-]+' | sort -u)
if [ -z "$flags" ]; then bad "gives pr-merge.sh at least one flag"; fi
for fl in $flags; do
  if printf '%s\n' "$usage" | grep -q -- "$fl"; then ok "pr-merge.sh accepts $fl"; else bad "pr-merge.sh accepts $fl (named in the doc, not in its usage line)"; fi
done

echo "test-train-gate-doc: $((n-f)) of $n passed"
[ "$f" -eq 0 ]
