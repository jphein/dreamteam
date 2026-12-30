# open-work: the unit's time limit (2026-12-28)

`tests/test-open-work-units.sh` pinned `TimeoutStartSec=15min`, chosen for a 270 s run. The daily run has grown with the
counts it reads: 12 min 16 s on 2026-12-28, and on 2026-12-27 the unit stopped a run at 15 min, so there was no count.
The limit is 40 min now. The test asks for one limit line of 25 to 60 whole minutes: at least twice the measured run, and
an end the same morning for a hung one. Red at 15min before the change; 5min, 90min, a missing line and a second line are red too.
