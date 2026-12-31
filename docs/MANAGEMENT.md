# Managing an agent fleet with people-management research

**Question:** how should a lead and an owner manage about twelve persistent agent lanes plus short-lived
teammates, using what the evidence on managing people says? This page covers where that evidence transfers and
where it does not. Written 2026-11-17 from that day's fleet log. Lines marked *(inference)* are this document's
reading, not a source's finding.

**Leverage first.** Grove's measure of a manager is the output of the organisation they run. Leverage is highest for
work that shapes many later outputs, and for catching a defect at the cheapest stage [1]. Hackman and Wageman put
team performance at roughly 60 % design before the work starts, 30 % the launch and 10 % coaching during the
work [6]. Multi-agent results point the same way. In Anthropic's research system, vague task descriptions from the
lead caused duplicated and drifting subagent work [12]. The MAST study traces most multi-agent breakdowns to
specification, inter-agent misalignment and verification, not to model skill [13]. The practices below are ranked
on that basis.

## 1. Ten practices that transfer

| # | Practice · source | What it looks like here | Mechanism | Today's incident it addresses |
|---|---|---|---|---|
| 1 | **Intent-first briefs.** Mission command: state the purpose and end state, then let the subordinate choose how [9]. Hackman's 60 % [6]. | Every order and brief opens with *intent* (why), *done* (what JP will see), *facts* (the fleet-facts block) and *limits*. | Brief template; `flow order` lint asks for intent/done lines; lexicon fleet-facts block appended to briefs. | A lane guessed a town for snow prep instead of looking it up, and the owner asked why it lacked context. |
| 2 | **Fix the system when told twice.** Deming: most trouble belongs to the system, which only management can change (his 94 %) [3]. | A correction the owner gives a second time is a system defect. It gets a rule plus its mechanism the same day, not a second apology. | The lead logs `said-twice:` lines; each becomes a FRICTION or TOOLING-FRICTION row; the 08:11 pass counts them. | "Why do you need me?" and "of course you can close cards" came a minute apart on the same two cards (17:27, 17:28). |
| 3 | **Closed-loop callouts.** Crew resource management: call out each state change, read the order back, close the loop [10]. | A lane that stops with an open row says where the row stands (`checkpoint`, `block`, `done`) before it goes quiet. An order is read back as the first checkpoint, in the lane's words. | Stop hook: an open Flow row with no word since the last order blocks the stop with "say where <id> stands". Replaces the reply-ACK convention (§4). | An idle agent went quiet twice without saying what happened to an approved task; the lead had to ask. |
| 4 | **One voice per thread.** Aviation splits "pilot flying" from "pilot monitoring" so one person acts and one watches [10]. Team Topologies: clear ownership boundaries [7]. | Each owner thread has one answering lane. The lead routes and stays quiet on it; others feed facts to the owner of the thread. | `plan-chat reply` refuses a reply on a thread another lane owns, unless `--handoff <lane>`. | Two agents answered the owner on one thread within a minute (16:03); two DMed him the same steps (16:15–16:16). |
| 5 | **Delegate by task-relevant maturity.** Grove: the right amount of structure and checking depends on the subordinate's maturity *for this task* [1]. Fournier on delegation levels [5]. | Each row carries a level: **do** (act, report at done), **do-and-tell** (act, checkpoint each step), **ask-first**. A new host or new domain starts at do-and-tell. | `flow order --level`; the `flow stuck` threshold follows the level; the existing `--why-jp` gate keeps ask-first narrow. | "Why do you need me?": a lane brought the owner a card it could close itself. |
| 6 | **Timebox inspection; build quality in.** Deming point 3: stop relying on inspection [3]. Scrum: every event is timeboxed [8]. | A review that keeps finding issues signals that the diff or the spec is too big. At the cap, split the change or write the red test that would have caught it; do not run another round. | `xreview --pr <owner/repo#N>` counts rounds per repo+PR (state `~/.local/state/xreview/rounds/`) and refuses round 13 (exit 8) unless `--over-cap "<reason>" --row <flow id>` first posts the reason to that Flow row; `xreview --rounds` is the "rounds N" of the PR comment (claude-config #152, 2026-11-17; tests `tests/test-xreview-rounds.sh`). | Review loops ran 42 and 16 rounds against a cap of 12. |
| 7 | **Bottom line up front.** US Army correspondence standard: the conclusion and the ask come first [11]. Grove: a report is a discipline for its writer [1]. | The first line of every report is the one the owner needs: result, then his one action or "none". The Definition of Done (Changed · Checked · Evidence · Not verified) follows. | Report template; the lead rejects a report whose first line is not the answer. *(inference: a length lint can follow if the template alone does not hold.)* | Reports arrive as long prose; the lead relays; the owner reads only the last message. |
| 8 | **Indicators that can see.** Grove: watch output indicators, pair each with a counter-indicator, catch problems at the lowest-value stage [1]. | Every integration the owner relies on has a CHECK line with a positive control, so silence means health, not blindness. | CHECK lines on the Watch; a new device or backend ships with its CHECK. | A device sat offline 23 h, and another for 5 days, before anyone noticed (16:43). |
| 9 | **Limit work in progress.** Kanban: cap WIP so work finishes; by Little's law, more WIP means longer cycle time [8, 14]. | One task in progress per lane, plus one waiting. A turn over 60 min checkpoints. Orders cannot reach a lane mid-turn, so long turns hide it from the lead. | `flow` warns when a lane opens a second in-progress row; the turn-watch line in the lead's sweep. | A lane spent 2 h 18 min in one turn while the lead's orders waited in its queue (12:46). |
| 10 | **Weekly blameless retro.** Scrum retrospective [8]; Edmondson: teams that report errors learn faster, and "failing well" means small, early and studied [4]. Google's Aristotle ranks psychological safety first [2]. | Once a week: what worked, what repeated, one change with a mechanism. Bad news is cheap to give: `flow block` and "Not verified" are the expected moves, not admissions. | Sunday retro section in the plan pass, built from `flow stuck`, said-twice counts, review-round overruns and TOOLING-FRICTION age. | Prevents the repeat class: the same double-answer or over-cap pattern returning next week. |

Good patterns from the same day that these build on: rows checkpointed with evidence, the Definition of Done,
one-tap asks with `--why-jp`, the "finish now" rule, and a lane retracting a claim with its source within minutes
(16:1x) when the owner doubted it.

## 2. Five things that do not transfer, and what replaces them

| Human lever | Why it does not transfer | What replaces it for agents |
|---|---|---|
| **Motivation and recognition** (Oxygen: a good manager shows concern for team members' success and well-being [2]) | An agent has no drive to raise. Its effort tracks its instructions and context. | **Context and the brief.** A clear intent, done-line and facts block do the work praise does for people (practice 1). |
| **Careers and growth** (Fournier's 1:1 career talks [5]) | A lane does not carry growth between sessions. What it learned leaves when the session ends. | **The org learns instead.** Lessons go into skills, CLAUDE.md, hooks and memory files; a lesson without a mechanism has not been learned. |
| **Fatigue and burnout** | No fatigue, but a context window that fills up and degrades, and a turn that cannot be interrupted. | **Token and turn budgets.** Compact at natural breakpoints, cap turn length, resume rather than respawn. |
| **Trust built over years** (Grove's maturity grows with time [1]) | Each session starts cold, and models state guesses with confidence. They also lean toward agreeing with the person they answer [15]. | **Evidence per claim.** Trust attaches to a rerunnable check, not to the agent's track record; maturity is per task *and* per session (practice 5). |
| **Salary and incentives** | Nothing to pay. Cost lands on the owner as quota and money. | **Quota as the budget.** Seats, model tier and parallelism are the spend; Brooks's n(n−1)/2 channels [16] and the ~15× token cost of multi-agent work [12] mean more lanes are not free. |

Psychological safety transfers only in part *(inference)*. Agents feel no fear, but they lean toward answering and
agreeing [15]. That produces the same symptom, unreported doubt, so the remedy is the same: make "I don't know",
`block` and "Not verified" the cheapest moves in the template.

## 3. Operating rhythm (one page)

**The lead's day**
- **Checkpoints, not acks.** An order is a Flow row; the lane's first checkpoint reads the order back. Silence past
  the level's threshold shows in `flow stuck`; the lead asks once, then routes the work elsewhere.
- **Stuck detection** each sweep: `flow stuck`, idle lanes holding open rows, turns over 60 min, review rounds over
  the cap.
- **One voice per thread.** Every owner thread has an owner lane. The lead answers the owner only on its own threads
  and when routing; it does not echo a lane's answer.
- **Who answers the owner:** the thread's owner lane, through plan-chat or a one-tap card, never a second DM.
- **Relay by summary, not by forwarding:** one BLUF line to the owner, the detail stays on the row.
- **Weekly 1:1 per lane** (Grove: the subordinate's meeting [1]). The lead reads the lane's HANDOFF and its rows
  and asks: what is blocked, what keeps repeating, and what would make your briefs better?

**The owner's day**
- **One list, one tap each** (`/now`). Anything else that reaches him is a defect for practice 2.
- **Coaching in the flow of work:** once a day the plan pass names one thing he did that was management (what,
  and why it worked) and at most one next-time move, in plain words. The muscles to work on: delegation level
  (practice 5), stating "done" in the ask (1), reviewing by evidence (7, 8), saying a correction once and expecting
  a mechanism (2).
- **Says it once.** If he must repeat himself, the lead owes him a mechanism, not a reply.

**The weekly retro** (Sunday, in the plan pass): three numbers (stuck rows, said-twice lines, review overruns),
one thing that worked, one change with its mechanism and owner as a Flow row. Blameless: name the system, not
the lane.

## 4. Rule changes this proposes

- **SKILL.md "Cadence & ACK" (D3):** replace "every assignment ends `reply ACK`" with "the first `flow checkpoint`
  reads the order back". An ACK proves delivery; a read-back proves understanding [10].
- **FOR-AGENTS rule 27:** add `--level do|tell|ask` to `flow order`. A row ordered for a lane off familiar should
  carry that lane's name, not the lead's. Today such a row refused the lane's own checkpoint (rc 22).
- **The fleet's 12-round review cap** (set by the lead 2026-11-17 08:09): give it its mechanism (practice 6).
  Done 2026-11-17 (claude-config #152): `xreview --pr` counts, round 13 needs `--over-cap` posted to the row.

## 5. Three changes to ship this week (Flow rows, children of 1b134723)

1. **Stop-hook callout** (practice 3). A lane cannot end a turn holding an open row it has not spoken on since the
   last order. Owner: the dreamteam lane (via Sen). Row `76b3ff47`.
2. **Thread owner in plan-chat** (practice 4): one answering lane per thread, `--handoff` to pass it. Owner: plan-62.
   Row `b0654b98`.
3. **xreview round counter** (practice 6): refuse round 13 without `--over-cap`, which posts to the row.
   Owner: palace-nemotron-80 (claude-config). Row `603e11ba`.

All three are expected by Sat 2026-11-21 18:00.

## 6. One week on (2026-11-24): what shipped, and three things the week taught

**Shipped from §5.** The Stop-hook callout is live (`scripts/flow-callout.sh`, practice 3). The xreview round
counter is live (practice 6). The thread owner in plan-chat (practice 4, row `b0654b98`) is still ordered.

**Practice 6 needed an ending.** A cap says when inspection stops, not what happens then. What now happens:
the lead may declare a round final, and after a final round the lead RULES in a PR comment. Either the PR merges
on the lane's own gate once the named fixes land, each with a red test (dreamteam #279: round 3 was final and
still DO-NOT-MERGE, two fixes were named, the lane merged that night and cited the ruling), or it is closed. A
finding of the same class as an earlier round, in a final round, closes it: that is Deming's point about
inspection [3] made concrete, the diff or its spec is the defect, and another round cannot repair either.
SKILL.md Fleet lesson 18.

**Practice 3 needed stopping rules, not only a callout.** The hook holds a lane that goes quiet on an open row.
Two more ways of stopping wrongly showed up. Lanes sat on a quota notice after the pool could serve again
(11-21, 3.5 h on serialhub; the instrument is the proxy's `live_seats`, and a "usage limit" notice is about one
seat), and a lane that had been served a failover turn sat at its prompt and was reported as hung or restarted
(19 such turns in six days; none was a restart). Both are indicators that could not see (practice 8): the notice and the quiet pane each looked like
a state and were neither. SKILL.md Fleet lessons 15, 16 and 19.

**Practice 7 has no mechanism yet.** "The lead rejects a report whose first line is not the answer" is a rule
without one, and every session on the fleet's hosts was meanwhile being told to write explanatory blocks (a
user-level plugin, found 2026-11-24). An output style for lanes (the bottom line, then the four parts, twelve
lines) merged in dreamteam #284 on 2026-11-24 and is wired to NO lane: `.laneStyle.lanes` ships empty, the lead
is excluded by its session record, and the fleet-wide switch stays off until JP or the lead says otherwise.
Measured before the merge on three fixed prompts, output tokens with the style against without: a fix 1147 → 778
(−32 %), an explanation 990 → 750 (−24 %), a failing build 530 → 426 (−19 %). Those are three prompts on one
model, not the fleet: what it saves in real lane transcripts is still to be measured after a first lane is
switched.

**The lead's own continuity became a contract, not a habit** (dreamteam #281, merged 2026-11-24). Practice 3
watches lanes; nothing watched the lead, and a lead that died took the fleet's attention with it. The contract
has three parts, and each is a record someone can read back. (1) Who the lead is gets WRITTEN DOWN at every session start (`scripts/lead-session-write.sh`: session id, pane,
working directory), and the lead is STARTED by `scripts/lead-launch.sh`, which puts it in its own unit,
`lead-<session>.scope`; a lead started by hand outside that launcher is not in that unit, and both scripts'
headers say so. (2) `scripts/lead-watchdog.sh` brings a dead lead back FROM THAT RECORD, in the same scope, and checks
and acts under one lock that the launcher also takes, so two runs racing for one dead lead produce one lead,
never two. (3) The state directory is passed explicitly and a mismatch is refused before any lock is opened, so
a watchdog and a launcher that disagree about where the record lives cannot both believe they hold it. Not yet
done at the time of writing: the install on the lead's host and one run against a throwaway session before it
watches the real one (the ruling's condition, on the lead's word).

**A reading of the week** *(inference)*: the three corrections share one shape. Each replaced a judgement the
lead or a lane had to make from what a screen showed (is it stuck, is it typing, is the pool empty, is this
review done) with a number or a record someone can read back. That is practice 8 again, and it is cheaper than
any amount of care.

## 7. Lane mail never becomes a prompt on a person's screen (2026-12-03)

**Rule (lead, 2026-12-03 08:23, made unconditional 08:34):** lanes reach the lead, and each other, by raven /
`agent-mail` only. A lane never uses the harness's SendMessage tool toward any session: it cannot know who sits at
a pane.

**Why.** On 2026-12-03 at 08:20 the owner, sitting at the lead's terminal, got a harness dialog asking whether a
message may be sent to an agent, allow or deny, while lane mail was arriving. A lane had been addressing the lead's
raven socket with SendMessage; the harness treats that as a cross-session message and holds it for the receiving
session's user when the two sessions run in different permission modes. Mail sent with `agent-mail` is typed into
the pane and asks nothing. This is practice 2 ("one list, one tap each": anything else that reaches him is a
defect) with a new way to break it.

**Mechanism.** (1) The lane output style carries the rule (`output-styles/lane.md`, "Mail"), so every styled lane is
told at each start, resume and compaction; `tests/test-lane-style.sh` compares the style byte for byte. (2) The
lead's sweep reads every pane, its own included, for that dialog and reports it once as a defect naming the sender:
claude-config #175, tracked on Flow row `443f55aa`. Until (2) is merged the detection is the owner noticing, which
is the failure this rule exists to end.

**Tested 2026-12-19 13:08-13:10** (friction row of 2026-12-03 08:22). With the lead at its pane (bypass,
`crossSessionInbound` accept) and the lead watching, morpheus-raven (bypass) sent one message per path: `raven send`,
`agent-mail send` (it took the raven path), and, for the test only, SendMessage to the lead's raven socket. All three
arrived injected with no dialog. So with both sessions in one mode nothing prompts; the 12-03 dialog fits the
mode mismatch named above, which the test did not repeat. (3) The lane style now says the lead and the lanes are
started in one permission mode, and a lane in another mode says so to the lead once by raven.

## 8. A teammate never prints a live command line (2026-12-25)

**Rule (lead, 2026-12-25 20:41):** a teammate never prints its own `/proc/self/cmdline`, or the lead's or any other
Claude process's argv. That includes `ps -o args`, `pgrep -a` and a tmux pane's `#{pane_start_command}`, which
holds the same argv. A probe that needs to know what a flag does reads the option table from the binary (`--help`,
the bundled source). It never reads a live process's command line.

**Why.** A teammate's token rides in its argv, beside its agent id, so a printed command line puts that token into
the transcript, the memory palace and every log that keeps tool output. A names-only read is allowed: flag NAMES
without their values, env variable names without values. It is the shape used when a teammate's environment was
compared with its lead's on 2026-12-25, but it is a projection the reader has to write correctly every time, not
a guarantee.

**Mechanism.** None yet (2026-12-25). Hooks read `/proc/<pid>/cmdline` to identify processes, but none stops a
command from printing one. Candidate: a PreToolUse guard that blocks a Bash command which reads
`/proc/*/cmdline`, `ps … args`, `pgrep -a` or `pane_start_command` for a Claude process, unless the output goes
through a names-only projection. Tracked as the TOOLING-FRICTION row of 2026-12-25 20:42, due 2026-12-31.

## 9. A stamp ask carries its own scan line (2026-12-25)

**Rule (lead, 2026-12-25 20:43):** an ask for the lead's merge stamp names the PR and its head sha, the gate line,
the red step, the mutant count (applied, red, survived) and the review state, and it always carries this line:

```
gitleaks: <BASE>..<HEAD> <N> commits, <FINDINGS>, rc <N>
```

The first time gitleaks runs on a host, the line also names its positive control: a planted fake key that the same
command reports.

**Why.** Four asks on 2026-12-25 came without the scan line, and each cost a round trip before it could be stamped.
A scan count with no range, no rc and no proof that the scanner can see is not evidence (practice 8, indicators
that can see).

**Mechanism.** None yet (2026-12-25). The shape is written here and in the dreamteam skill ("Merging a wave"). The
candidate is for `scripts/lead-stamp` to refuse an ask whose PR has no gitleaks comment at its head sha. It is
tracked as the TOOLING-FRICTION row of 2026-12-25 20:45, due 2026-12-31.

## 10. A review thread is resolved only after it is answered (2026-12-28)

**Rule (lead, 2026-12-28 12:43):** lanes may call GitHub's GraphQL `resolveReviewThread`. It is the second allowed
GraphQL call, beside `markPullRequestReadyForReview` (every other GitHub call stays REST). Two conditions, written on
the PR:

1. The thread is resolved only AFTER a fix commit or an evidence reply has been posted in that thread. It is never
   resolved to unblock a merge.
2. The resolving comment names the fix sha, or the reason the point does not hold.

**Why.** On 2026-12-28 a stamped PR's merge was refused with "All comments must be resolved". The one open thread was
a bot review comment that made a plausible functional point about the PR's own subject. Resolving it to get the merge
through could have shipped a real bug. The PR went back to its author instead (fix red first, or answer with evidence),
then main was merged in, and a new gate line and restamp followed.

**Mechanism.** None yet (2026-12-28). The rule is written here. The candidate: `scripts/pr-merge.sh` reports a 405
"All comments must be resolved" as its own exit with the open thread ids, so a merge never tries to resolve threads
itself. Tracked as Flow row 84fb2cfb, due 2026-12-31.

## 11. One merger per repo (2026-12-30)

**Rule (lead, 2026-12-30 07:04 and 07:19):** each repo has exactly one lane that merges into its main. A lead stamp
on a PR anywhere means "ready for that repo's merger". It never means "merge it" for whichever lane holds the PR.

| Repo | Merger |
|---|---|
| dreamteam | teamclaude, in its merge trains only |
| claude-config | nebula-management |
| mempalace, palace-daemon | morpheus-palace |
| any other repo | the lane that owns it |

The merger runs a fresh merge tree against the current main before each merge, checks the PR body for ordering
words ("merge last", "after #N"), and posts the local-gate status on the new main. An author lane or a sibling that
holds a stamped PR sends the merger a ready line (the PR, its stamped sha, the gate and mutant evidence) and waits.
A merge order the lead gives names the merger. A stamp mail that names none still goes to the merger.

**Why.** On the morning of 2026-12-30 at least five PRs were merged by a lane other than their repo's merger:

| PR | Merged (PST) | By | Source |
|---|---|---|---|
| claude-config #476 | 05:42 | morpheus-raven | its merge comment |
| claude-config #654 | 06:22 | money | the lead's Flow row 54bd268f (the PR names no merger) |
| claude-config #711 | 07:01 | teamclaude | teamclaude's own word |
| dreamteam #867 | 07:14 | realmwatch | its merge comment |
| claude-config #725 | 07:14 | realmwatch | its merge comment |

Each had a stamp at the sha that merged, so nothing was unsafe at the merge itself. But each one moved main under PRs
that were already ordered and gated against the old main. #711 landed ahead of #710 and shared one test file with it
(`hooks/tests/perturb-mktemp-tmp-guard.sh`), so #710's gate and mutants have to run again on a tree that includes
#711. Two lanes that merge into one repo cannot both keep the merge order, and the second one finds out only from a
moved main. GitHub's `merged_by` is the same account for every lane, so only a merge comment that names the lane
makes a slip provable afterwards.

**Mechanism.** None yet on main (2026-12-30). The rule is written here, and from now on the lead's stamp mails name
the merger. Pending in dreamteam #874: `scripts/pr-merge.sh` refuses (exit 7) a caller whose `AGENT_MAIL_FROM` is not
the repo's merger in `scripts/mergers.conf`. Tracked on Flow row 54bd268f.

## Sources

1. Andrew S. Grove, *High Output Management*, Random House, 1983 (leverage, task-relevant maturity, indicators, one-on-ones).
2. Google re:Work, "Project Oxygen" (2008–) and "Guide: Understand team effectiveness" (Project Aristotle, 2015).
3. W. Edwards Deming, *Out of the Crisis*, MIT CAES, 1986 (14 points; the 94 % system estimate).
4. Amy C. Edmondson, "Psychological Safety and Learning Behavior in Work Teams," *Administrative Science Quarterly* 44(2), 1999; *Right Kind of Wrong*, Atria, 2023.
5. Camille Fournier, *The Manager's Path*, O'Reilly, 2017.
6. J. Richard Hackman, *Leading Teams*, Harvard Business School Press, 2002; Hackman & Wageman, "A Theory of Team Coaching," *Academy of Management Review* 30(2), 2005 (60-30-10).
7. Matthew Skelton & Manuel Pais, *Team Topologies*, IT Revolution, 2019.
8. Ken Schwaber & Jeff Sutherland, *The Scrum Guide*, 2020; David J. Anderson, *Kanban*, Blue Hole Press, 2010.
9. US Army, ADP 6-0 *Mission Command*, 2019; Stephen Bungay, *The Art of Action*, Nicholas Brealey, 2011.
10. FAA Advisory Circular 120-51E, *Crew Resource Management Training*, 2004.
11. US Army Regulation 25-50, *Preparing and Managing Correspondence* (bottom line up front).
12. Anthropic, "How we built our multi-agent research system," engineering blog, June 2025.
13. Cemri et al., "Why Do Multi-Agent LLM Systems Fail?" (MAST), arXiv:2503.13657, 2025.
14. John D. C. Little, "A Proof for the Queuing Formula L = λW," *Operations Research* 9(3), 1961.
15. Sharma et al., "Towards Understanding Sycophancy in Language Models," arXiv:2310.13548, 2023.
16. Frederick P. Brooks Jr., *The Mythical Man-Month*, Addison-Wesley, 1975.

Lencioni is left out: his five dysfunctions add nothing here that Edmondson and Hackman do not already cover
with stronger evidence.
