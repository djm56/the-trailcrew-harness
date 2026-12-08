# Mission Folder Scaffold

Creating `.claude/missions/<mission-folder>/` means creating these two files, exactly as laid out below.

The folder is `.claude/missions/<YYYY-MM-DD>-<short-slug>/`, where `<YYYY-MM-DD>` is today's UTC date and `<short-slug>` is kebab-case, taken from the objective. The orchestrator names the folder and hands it over; the full rule is in `.claude/agents/orchestrator.md` → Standing Up A New Mission.

## BRIEF.md

```markdown
# Brief — <mission-folder>

## Goal
[one-line restatement from the orchestrator brief]

## Acceptance Criteria
[bullet list]

## Key Files
[paths relevant to this mission]

## Notes
[constraints, prior attempts, or cross-agent context]
```

**Every path in `Key Files` is confirmed as it's written** — listed or read, not assumed. A path that doesn't exist yet gets an explicit `— to be created at step N` marker rather than being written bare. A wrong path in canonical mission state is invisible guidance: later agents take the documented structure as correct and nobody thinks to question it.

## DEBRIEF.md

Written at completion, never at mission start.

- Path: `.claude/missions/<mission-folder>/DEBRIEF.md`
- Format comes from: `.claude/templates/mission/DEBRIEF-TEMPLATE.md`
- What it's for: the end-to-end outcome, the assumptions that turned out wrong, the mistakes agents made, and whatever a similar mission later would want to know.

## PROGRESS.md

```markdown
# Progress — <mission-folder>

| Step | Phase | Agent | Status | Notes |
|------|-------|-------|--------|-------|

<!-- Update row status after each sub-agent completes: pending → in-progress → done | failed | blocked (a blocked step returns to in-progress when re-issued after the operator answers) -->
```

**Worth being clear about**: PROGRESS.md is the canonical plan and the live step status. At mission start every planned step goes in as `pending`. A step becomes `in-progress` **the moment its brief is delegated** — not afterwards — and the progress update that follows the step moves it to `done` (or `failed`, or `blocked` when the step stopped on a refusal or an operator question). By the time a progress update runs, the next step is already `in-progress`; the update doesn't set it. A `blocked` step goes back to `in-progress` when it is re-issued after the operator has answered.

**The Phase column** groups steps under a phase or sub-phase label (`1.2`, `2.4 Part 3`, and so on). Unphased or single-phase missions use `—`. It's a required column either way, so a plan reads the same whether it has two steps or forty.
