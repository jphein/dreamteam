# lane-model: the lane's own claude process is judged (Flow f24b8ad9)

**Suite:** `tests/test-lane-model-check.sh` (and `tests/perturb-lane-model.sh`, mutants P1–P12).

**Why:** CHECK lane-model judged a lane by its pane title and its record's `model=`. A lane started with
`--model claude-sonnet-5-5` and recorded as Opus answered on Sonnet for its first hours, was switched to Opus with `/model`, and
from then on passed every night on an Opus title and an Opus record: nothing read the process.

**What it pins now:** the fixture has a fake /proc per host (`LANE_MODEL_PROC='~/proc'`), Claude Code's sessions file and a
transcript, and the tmux stub prints `#{pane_pid}` when the format asks for it.
- Red on main (commit 71360255; main's check passes or warns on each): record Opus with a stale Opus title while the process started
  on and answers on Sonnet; no title and a process started on Sonnet; started on Sonnet and switched to Opus since; started on Opus
  and last answered on Sonnet; no title but a process started and answering on Opus (judged ok, not warn); claude under the pane's
  shell with a version number as comm and `--model=`.
- Controls: sidechain (subagent) messages on Haiku or Sonnet; a `<synthetic>` message; a headless claude below the lane's; a
  teammate pane on Sonnet; a sessions file of an earlier process with that pid (procStart differs); no `--model` at all.
- Two topmost claudes in the lane's pane: warn, never a guess.

**Mutants:** P1 the --model is not judged · P2 the transcript is not judged · P3 a subagent message is the lane's · P4 any sessions
file of that pid is believed · P5 a claude below a claude is judged too · P6 only the pane process itself is looked at · P7 the first
answer wins · P8 a claude is known by its comm alone · P9 a synthetic message is a model · P10 several claudes: the first is judged ·
P11 no title stays unjudged · P12 a --model= is not read.

**Not covered:** a session nobody registered (not a lane: out of this check's scope, as before); a transcript whose last main-thread
message lies more than 4 MiB from its end (no "answers" fact, the other three still judge); a `/model` switch with no message since
(the title covers it while the statusline has refreshed).
