# lead-stamp: a stamp mails the lane that gates the PR (2026-12-23)

**Suite:** `tests/test-lead-stamp.sh` (`scripts/lead-stamp`). Order: Flow row 3b1fbcd2 (owner Sen, 06:4x, re-scoped on
the evidence below; 12-24 12:00).

## What happened

On 12-23 two stamps sat on their PRs unseen: #619 at 04:52 and #620 at 05:37. The row first blamed the lane's raven
wake. The bridges' journals showed something else:

- No mail reached the lane between 04:24 and 06:39, only status receipts, which by design never wake.
- The lead host's bridge sent the lane nothing between 04:45 and 05:50.
- The wake works: it poked the lane's pane at 04:18 and the line was taken.

A stamp was a PR comment only, and nothing told the lane that gates the PR. The `sen-stamp: <sha>` line that
`scripts/pr-merge.sh` reads was posted by hand. `lead-stamp` posted only the signed `xreview: MERGE` shape.

## The change

- Both stamp modes need `--mail <lane@host>`. Without it the command is usage (22) and nothing is posted: a stamp with
  no mail sent is a failed stamp.
  - The address is plain names only (`[a-z0-9][a-z0-9_.-]*@[a-z0-9][a-z0-9.-]*`). It is passed to agent-mail as one
    argv word.
- New `--sen-stamp` mode posts exactly `sen-stamp: <head sha40>`.
  - It reads the head twice and refuses if the head moved between the reads.
  - The read-back must be that one line.
- Once the posted comment's read-back verifies, the lane gets one mail through `agent-mail send`:
  `stamped <owner/repo>#N at <sha40>: merge --gated-sha`. The raven wake already delivers mail to an idle pane.
- Failure exits:
  - A mail that fails is exit 6. The stamp is on the PR, and stderr gives the line to send by hand.
  - A read-back that fails is exit 4, and no mail is sent: that stamp is not to be merged on.
- `--dry-run` prints the comment and the mail and sends neither.
- A ruling with `--mail` is usage: a ruling mails nobody; the stamp that follows it does.

## Red first

- The suite at the head: 195 passed, 0 failed. The 31 existing signed-stamp calls now pass `--mail lane@hostb`.
- The same suite against main's `lead-stamp`: 139/56.
  - The red that matters is "a stamp with no --mail is refused". Main posts that stamp and exits 0.
  - The other 55 fail because main has no `--mail` (usage 22).
- New cases, with an `agent-mail` stub that logs each send or fails on demand:
  - One mail with the exact line after a signed stamp, and one after a sen-stamp.
  - No `--mail`: usage, nothing posted, nothing mailed.
  - Seven bad addresses refused.
  - A failed mail is exit 6, with the line in stderr.
  - A failed or altered read-back is exit 4 with no mail.
  - Dry runs post and send nothing.
  - A refused stamp mails nobody, and a ruling with `--mail` is refused.
  - A sen-stamp outside the lead's pane is refused, and a moved head is refused.
  - pr-merge.sh's own sed reader takes the posted sen-stamp line as the head.
- `tests/perturb-lead-stamp-mail.sh` (by hand): baseline green, then 10 red, 0 still green, 0 not applied. Each rule's
  mutant turns the suite red:
  - `--mail` not required;
  - any text taken as a lane;
  - a failed mail exits 0;
  - a signed stamp mails before its read-back;
  - a sen-stamp mails before its read-back;
  - a dry run sends;
  - a short sha in the sen-stamp line;
  - one head read;
  - a ruling may carry `--mail`;
  - a short sha in the mail.

## Not covered

- The lane address is the lead's to give. Nothing checks that it names the lane that actually gates the PR. PR comments
  carry no lane names (a public repo), so the lead takes the address from the gate lane's mail.
- The real `agent-mail` and raven delivery are not run: the stub stands in. The wake on the receiving side was shown
  working in the bridge journal (12-23 04:18), not by this suite.
- Friction row 8666e97 (2026-12-17) asks the signed mode to post the `sen-stamp` line itself on success. This change
  does not do that: the two modes stay separate.
