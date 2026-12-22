---
description: Frame and execute a structured mission with scope, plan, and specialist assignments
argument-hint: <mission request>
---

> **You are running as the orchestrator.** The primary agent executes this under `.claude/agents/orchestrator.md`. Every piece of implementation goes out to a specialist through the delegation tool — `Agent`, called `Task` on older Claude Code builds.

> **Full rules**: `.claude/agents/orchestrator.md` covers every phase below in detail.

## The Execution Loop

Every logical step in the plan runs through this exact sequence:

```
A. HAND the step to the named sub-agent.
   Set the step to `in-progress` in PROGRESS.md as part of handing it out.
   In the brief: "When done, end output with one line:
   STEP [N] COMPLETE — progress update required before next step."

B. READ what comes back. Satisfy yourself the step is done.

C. HAND a progress update to `doc-writer` straight away — in the SAME TURN as the
   step report. A progress update promised in a closing sentence and left for the next
   turn counts as skipped.
   "Progress update for step [N]. Update PROGRESS.md (mark step [N] done). Confirm the step number."

D. READ the confirmation — it names the step number.
   Missing or partial means `doc-writer` itself is blocked at step N: no row is delegated
   back to it. STOP. Full rule, including the doc-writer exit:
   `.claude/agents/orchestrator.md`, Execution Loop.

E. ONLY THEN move to step N+1.
```

Nothing batched. Nothing deferred. No "I'll write it up at the end." Every step gets its own progress update.

A step the operator injects mid-mission gets its PROGRESS.md row — `in-progress`, noted `(operator-directed, injected HH:MM UTC)` — **before** the work goes out, then runs A–E unchanged.

---

## PROGRESS.md Shape

At initialization, build both `BRIEF.md` and `PROGRESS.md` from `.claude/templates/mission/MISSION-TEMPLATE.md`, copied exactly. Then fill `PROGRESS.md` with a row per planned step.

```markdown
# Progress — <YYYY-MM-DD>-<short-slug>

| Step | Phase | Agent | Status | Notes |
|------|-------|-------|--------|-------|
| 1 | [phase or —] | `agent-name` | pending | [description] |
| 2 | [phase or —] | `agent-name` | pending | [description] |
```

Statuses run `pending` → `in-progress` → `done` | `failed`, plus `blocked`. A step becomes `in-progress` when its brief is delegated, not afterwards; a `blocked` step goes back to `in-progress` when it is re-issued after the operator answers. `Phase` groups steps under a phase label; unphased missions use `—`.

---

## Running The Mission

1. Restate the goal and set out what "done" actually means.
2. Name the risks, dependencies, and assumptions you're working under.
3. Write a numbered plan. Every step names the sub-agent who owns it.
4. **Delegation rules (mandatory):** who gets coding work, what follows every coding step, and when the senior developer is called in are set out in full in `.claude/agents/orchestrator.md#delegation-rules`. A plan that breaks them is INVALID; rewrite it.
   - **QA verification:** `qa-verifier` is a terminal, opt-in phase, canonical in `.claude/agents/orchestrator.md` under QA Verification — Terminal Phase. It is never in a plan by default; when the operator asks for QA up front, its step may be planned after the final coding step and its review, with only non-coding steps after it. Call it through `/qa`'s procedure.
5. Every code-producing step is followed immediately by `code-reviewer`. No exceptions. The definition of a code-producing step is in `.claude/agents/orchestrator.md` under Terms.
6. Name the mission folder yourself: `.claude/missions/<YYYY-MM-DD>-<short-slug>/` — today's UTC date, and a kebab-case slug taken from the objective. No counter. An existing folder is never overwritten; pick another slug. In a fleet run this step does not apply: `harness-run` has already made the folder, as the `FLEET MISSION FOLDER` (see Fleet Runs in `.claude/agents/orchestrator.md`).
7. Hand mission initialization to `doc-writer`, passing the folder path: build BRIEF.md and PROGRESS.md from MISSION-TEMPLATE.md exactly. **Check them off before step 1 runs.**
8. Work the plan through the execution loop above.
9. Closing the mission — **in this exact order**. The tracker check and DEBRIEF are prerequisites, not formalities:
   - Write a closing summary of what changed, for the operator.
   - **Tracker check (BLOCKING)**: diff every canonical tracker the mission touched against what's actually on disk. Drift either way — code with no completed step, or a tracker claiming work the disk doesn't have — is either synced before closing or recorded in DEBRIEF.md as not done / done but untracked / never in plan. When `qa-verifier` ran, also check its verdicts: no DEFECT open without an operator decision, and every DEVIATION carrying the operator's accept-or-fix decision, all recorded in DEBRIEF.md's QA Verdict section.
   - **Then, and only then, create `.claude/missions/<mission-folder>/DEBRIEF.md` (BLOCKING)** (in a fleet run, `DEBRIEF.md` in the `FLEET MISSION FOLDER`; see Fleet Runs in `.claude/agents/orchestrator.md`) via `doc-writer`, from `.claude/templates/mission/DEBRIEF-TEMPLATE.md`. Get confirmation that the mandatory sections are there — "Wrong Assumptions", "Sub-Agent Mistakes and Corrections", and "Deferred Review Items". The outcome — `done` or `failed` — is recorded on the `Outcome` line of `DEBRIEF.md`. The mission is closed when `DEBRIEF.md` exists.
   - **If you break the order** — skipping the report before the tracker check and DEBRIEF have run — the mission is not done. Go back and run them.

Keep the output tight and ready to act on.

Start a new mission for this project from the following request:
$ARGUMENTS
