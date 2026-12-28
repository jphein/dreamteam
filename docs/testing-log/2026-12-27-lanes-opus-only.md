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
- Review r1 (6a9577c0, red first: 15 checks of the registry suite, 14 of the check's suite, 1 of model-default's):
  - A lane that names no model gets the fleet default as an explicit `--model`. The command given to tmux is run with a
    stand-in `claude` that picks as the real one does, Sonnet named by the env file, the sidecar's `model` or the sidecar's
    `env`, at a launch and at a relaunch. `test-model-default-check.sh` pins that default to `EXPECTED_DEFAULT`.
  - A registry that is missing or cannot be read is a warn that names the host. The check's default host list is compared
    with MODEL-POLICY "Lane hosts" plus ubox0. A record that spells its host another way is judged, never ok.
  - ubox0 by its full name; a reason older than 7 days or without a word is refused; an ssh that ignores TERM is killed.
- Mutants: `tests/perturb-lane-model.sh` (by hand), 39 mutants, all red, two green controls.
- NOT covered: a real relaunch (`tests/probe-lane-relaunch.sh`, by hand); a session nobody registered; a host
  given as an address. The lane host ORDER is text only.
