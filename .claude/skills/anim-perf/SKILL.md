---
name: anim-perf
description: How to make scuttle's animations faster or smoother and prove it - the baseline, the target, the A/B loop and the rules that keep the numbers honest. Use before any change meant to improve animation performance, stalls, jitter, latency or scuttle's own cost per frame, and before claiming such a change helped.
---

# Making scuttle faster or smoother

Read `scripts/anim/README.md` first. It says what each measure means, which to trust and what the calibration
found. This page is the procedure and its rules.

Recordings take over the screen for about 20 seconds each and need it unlocked and left alone. Say so before the
first one, and hold `caffeinate -d` from the start of an unattended session.

## Procedure

1. **Baseline.** Before changing anything, bundle the build as it is (`IDENTITY=<hash> scripts/bundle.sh`) and copy
   it aside: `ditto build/scuttle.app build/ab/base/scuttle.app`. Record the floor too if there is no recent one:
   `scripts/anim/cal.sh <out dir> ax`.
2. **Target.** Agree on a number that passes or fails: a measure, a command, a condition and a value, such as a
   measure's gap to the `ax` calibration. Not "smoother". A modest target that is met beats a large one that
   invites a rewrite.
3. **Ideas.** Where the cause isn't known, find it before guessing: the logs `APP` turns on, then
   `sample scuttle 12 -file out.txt` during a run. Subagents asked for ideas each read one area of the code and
   record nothing.
4. **One change**, small enough that a gain or a loss can be put down to it. Bundle it.
5. **Compare** with `ANIMATION=<name> scripts/anim/ab.sh <out> <runs> base=build/ab/base/scuttle.app
   head=build/scuttle.app`, under every condition, and report each measure against the baseline. `ANIMATION` is the
   behaviour the change touches (`scripts/anim/animations.py` lists them), so a round records only that; before
   keeping a change, run `glide` and `more` too, since it must be no worse on any command. Look at `report.html`
   in the out directory: the edges' paths drawn over each other and the frames, build under build.
6. Keep the change or drop it, and go back to 3. Stop when a round gains no more than the runs vary, or when the
   gain no longer pays for the code it adds. Then say what was tried and dropped, not only what was kept.

## Rules

- Compare two builds by alternating them in one session (`ab.sh`), never by benching one and then the other.
  The release check is the one exception: it compares with a release's kept numbers (`benchmarks/`), after one run
  of the release to see that the Mac reads today as it did then.
- A change meant to improve the numbers never touches `scripts/anim`, its scenarios or its measures. A measure
  that is wrong is fixed in a change of its own, and the baseline recorded again after it.
- Never get a number by doing less: skipped steps, shorter glides, borders left untracked or anything else the
  screen would show. `duration-ms` and the other defaults stay as they are.
- A change is better only if it is no worse under any condition (`CONDITIONS`, both `resize` settings) and on any
  command.
- One recording at a time, and nothing else working meanwhile: no build, no tests, no second recording.
- A difference within the range of the runs is not a result. Record more runs or drop the change.
- A measure that reads `-` or `not measured` was not taken. It is not a pass: record the run again.
- After a refactor of anything the animations run through, `just anim-check` must pass.
