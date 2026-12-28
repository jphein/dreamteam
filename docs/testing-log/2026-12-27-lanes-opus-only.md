# Every lane on Opus, no lane on ubox0, CHECK lane-model (Flow b6616c9d; JP 2026-12-27 18:30 and 18:36)

- `tests/test-lane-registry.sh` section 9 (48 checks): `lane-launch.sh --model` and a recorded model at
  `lane-relaunch.sh` must be a `claude-opus-*` id or absent; a refusal starts nothing, writes no record, exits 1 with one
  stderr line naming the rule; the other lanes of a relaunch still come back; a running lane is never touched; the record
  holds the model a launch was given. ubox0 needs `--host-reason "YYYY-MM-DD: why"` with a real date not in the future.
  A run that relaunched a lane ends with `lane-model-check.sh --local`, on stderr and in the run log. Older pins that used
  `opus[1m]`, `opus-x` and `first-model` now name full ids: the rule refuses those.
- `tests/test-lane-model-check.sh` (52 checks): fake ssh and tmux per host. Title and record each judged; only the lane's
  own pane (teammates may run Sonnet); not running = the record; anything that cannot be judged is warn, never ok; an
  answer cut short is no answer; `--local` publishes nothing; the unit pair.
- `tests/test-unit-path.sh`: the new unit is in its lists.
- Red first: 33 checks of section 9, 47 of the check's suite and 15 of unit-path failed before the code.
- Mutants: `tests/perturb-lane-model.sh` (by hand), 24 mutants, all red, two green controls.
- NOT covered: a real relaunch (`tests/probe-lane-relaunch.sh`, by hand); a session nobody registered; a model in a lane's
  settings sidecar until its title shows it; `exchange` is not in the check's host list. The lane host ORDER is text only.
