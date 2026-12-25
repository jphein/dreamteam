# test-heavy-run: the signal-reset cases see env's reset on a GNU-timeout host

**Suite:** `tests/test-heavy-run.sh`, sections 16, 16b, 16d (changed) and 16e (new).

**Why:** the post-merge mutant record of the lane-host small-slot PR (#580) at main 63ea255f ran 119/121 red on a host with
GNU coreutils 9.4. Two mutants stayed green there: "inherited ignores kept" (the `env --default-signal=HUP,INT` reset
removed) and "only HUP reset" (INT dropped from it). Cause: a heavy job runs as `env --default-signal=HUP,INT -- timeout -k 30
$HOLDMAX CMD`, and GNU `timeout` installs its own HUP and INT handlers, so its child starts with both at default whatever env
did. uutils `timeout` (0.10.0) keeps inherited ignores, so the same mutants were red on a uutils host. The cases tested the
default capped path, where the hold-cap timeout masked env's reset on GNU hosts. Pre-existing test gap, not a script fault.

**Change:** 16, 16d and 16b now run with `HEAVY_RUN_MAX_HOLD=0`, so no timeout stands between env and the job (or the
lane-tmp-run wrapper), and the cases see env's reset on every host. New 16e keeps one capped case (`HEAVY_RUN_MAX_HOLD=60`):
the job still starts with HUP and INT at default through the hold-cap timeout.

**Red first:** on a GNU-timeout host, `ONLY='inherited ignores kept|only HUP reset' bash tests/perturb-heavy-run.sh` with the
old suite: both not red; with this suite: both red. The suite green on a GNU-timeout host and on a uutils-timeout host.
Counts per host are in the PR's gate comment.

**Not covered:** a `timeout` that resets only one of the two signals; hosts whose `env` lacks `--default-signal` (16c covers
the message, not the reset).

**Order:** Flow row 315bd23a (test-16 fix PR), from the #580 post-merge record.
