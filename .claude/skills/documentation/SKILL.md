---
name: documentation
description: "Technical documentation writing skill covering README structure, changelog maintenance, architecture decision records (ADRs), user-facing docs, and mission file management. Used by the doc-writer sub-agent."
---

# Writing Documentation

## README Shape

```markdown
# Project Name

Brief one-line description.

## Requirements

- Language and runtime versions
- Framework versions (where relevant)
- Dependencies

## Installation

Step-by-step install instructions.

## Usage

How to use the thing with examples.

## Configuration

Available settings and their defaults.

## Public API or Extension Points

List any public API surfaces, registrable hooks, or extension mechanisms a consumer can call into. If the project has none, omit this section.

## Changelog

See CHANGELOG.md.
```

## Changelog Shape

```markdown
## [1.2.0] - YYYY-MM-DD
### Added
- New feature description.

### Changed
- Modified behavior description.

### Fixed
- Bug fix description.

### Removed
- Removed feature description.
```

Follow the [Keep a Changelog](https://keepachangelog.com/) conventions.

## Writing Mission Files

When the orchestrator hands you a mission file update:

- `.claude/agents/orchestrator.md` → Execution Loop is the authority on when a progress update happens.
- `.claude/templates/mission/MISSION-TEMPLATE.md` is the authority for `BRIEF.md` and `PROGRESS.md`. `.claude/templates/mission/DEBRIEF-TEMPLATE.md` is the authority for `DEBRIEF.md`.
- **PROGRESS.md** (mission-local) — the plan plus live step status, in the `Step | Phase | Agent | Status | Notes` table. Mark the finished step `done`; leave the next one alone, because the orchestrator set it to `in-progress` when its brief went out.

Heading text, field names, and field order stay exactly as the templates have them — only values move.

## House Style

- Active voice.
- Short, direct sentences.
- Code in code blocks, always.
- Link to a file rather than copying its content.
- Tables when you're comparing structured things.
