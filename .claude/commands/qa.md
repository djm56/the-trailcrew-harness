---
description: Run QA verification on a rendered target against a design or acceptance criteria — the QA verifier drives the browser, the orchestrator clears the gate
argument-hint: <target URL> [design reference or acceptance criteria] [environment name]
---

> **You are the orchestrator.** `qa-verifier` drives the browser; you clear the gate, brief it, and read what comes back. You never drive the browser yourself, and you never run its procedure in this session — its guard judges only calls made by the `qa-verifier` agent.

> **Canonical rules:** `.claude/agents/orchestrator.md` → QA Verification — Terminal Phase. Its conduct: `.claude/agents/qa-verifier.md`. Its procedure: the `visual-qa` skill. Where this file and orchestrator.md disagree, orchestrator.md wins.

---

## 1. Read The Arguments

Parse `$ARGUMENTS` for:
- the target URL
- a design reference or acceptance criteria (a link, a file path, or quoted text)
- an environment name

Use what is there. Ask, with `AskUserQuestion`, only for what is missing, one question per missing gate item. Don't ask again for anything the arguments already settled. In a headless run, follow Headless Mode in `.claude/agents/orchestrator.md` instead: the question becomes a stop. Standalone `/qa` headless writes no mission files; its final output is the gate question and nothing else.

---

## 2. Check For An Active Mission

An open mission is a folder under `.claude/missions/` with no `DEBRIEF.md` (`.claude/agents/orchestrator.md` → Picking Up A Session). If more than one folder is open, ask the operator which.

- **Open mission with a PROGRESS.md row marked `blocked`:** stop and tell the operator. A blocked mission is repaired before any step goes out. The exception is a `blocked` row left by an earlier QA gate stop: that row is re-used. It is flipped to `in-progress` when the gate clears and the brief goes out, and no second row is created. The repair rule does not apply to that case, because the operator's answer is the repair. Every other `blocked` row keeps the rule.
- **Open mission, no `blocked` row:** this QA is an injected step in that mission. After the gate clears, and immediately before the brief goes out, delegate its PROGRESS.md row to `doc-writer`: status `in-progress`, note `(operator-directed, injected HH:MM UTC)`. Run the progress update after `qa-verifier` reports. Fix, review and re-verify steps that follow are orchestrator-directed steps under orchestrator.md.
- **No open mission:** this is standalone QA. It only reports, `qa-verifier` writes its evidence under `.claude/qa/<run-id>/`, and no mission files are written. Anything that needs fixing becomes a `/mission`.

---

## 3. The Pre-Flight Gate (Blocking)

All five must hold. Any one missing is a stop, and you ask the operator. In a headless run, follow Headless Mode instead: the question becomes a stop. Check item 4, and the conf read in item 1, before you send any request to the target — the reachability check included. Your shell is outside its guard.

1. **Reachable target URL.**
   - Read `.claude/qa.conf` whatever the origin. With no conf, or one that doesn't set `QA_ALLOWED_ORIGINS`, only localhost is allowed (`localhost`, `127.0.0.1`, `[::1]`, any port). A set `QA_ALLOWED_ORIGINS` replaces that default, a `QA_BLOCKED_ORIGINS` entry always wins, and an entry without a port matches only its scheme's default port (80 for `http`, 443 for `https`). If the target's origin isn't allowed, only the operator can change the conf, or authorise a step that does; you cannot.
   - Then, and only then, confirm it resolves with a read-only request, for example `curl -q -sI <url>`. The `-q` must be curl's first argument: `write-guard.sh` refuses curl without it. No settings file allows curl since 2026-12-19, so this call prompts the operator. In a headless run it is refused, the reachability check cannot run, and the run stops (see `.claude/agents/orchestrator.md`, Headless Mode, QA in a headless run).

2. **Design reference or written acceptance criteria.**
   - None supplied is a stop. Never infer what "correct" means.

3. **Target staged and ready.**
   - Ask the operator to confirm it is built, content is in place, forms are wired to something safe, and any login is arranged. "Almost ready" is not ready.

4. **Environment named and non-production.**
   - `staging`, `development`, `localhost`, a preview URL. Production is a stop.
   - A target whose origin is in `QA_BLOCKED_ORIGINS` is a stop — that list is where production belongs.

5. **Browser tooling connected.**
   - Check your own tool list for browser tools under a prefix the `qa-verifier` `tools:` line grants: `mcp__playwright__`, `mcp__chrome-devtools__` or `mcp__claude-in-chrome__`. You can also check `/mcp`.
   - With none, stop and point the operator to the browser setup in `INSTALL.md` → Browser for QA.
   - New MCP servers and changes to agent files take effect only after a Claude Code restart.

---

## 4. Before Briefing The QA Verifier

- **Is the guard running?** `qa-guard.sh` is registered in `.claude/settings.json` and in the `qa-verifier` frontmatter, so it runs in every mode, including a `-p` session. It judges only calls made by the `qa-verifier` agent. The guard check below is how the QA verifier confirms it at the start; if the guard may not be running, tell the operator, and stop unless they accept an unguarded run. In a headless run follow Headless Mode instead: an unguarded run is never accepted, and it is a stop unless `QA_GUARD_VERIFIED=yes` is set in `headless.conf`, which is what clears it.

- **Link check.**
  - If a link checker is already installed, run it yourself, read-only, against the target. Check with `command -v` (for example `lychee`, `linkinator`, `muffet`); never install one, and never use `npx` or similar to fetch one.
  - Exclude every pattern on the skip list in `.claude/skills/visual-qa/technical-integrity.md` and every `QA_BLOCKED_ORIGINS` entry — the crawl runs from your shell, outside the guard, and would otherwise follow a staging link into production.
  - Confirm the tool's cache and output defaults first (its `--help`, for example); if you can't confirm it writes nothing, don't run it. Its output goes to your terminal, never to a file.
  - Paste its output into the brief and do not grade it. `qa-verifier` does.
  - With none installed, the brief says: `No link checker installed — cross-origin links will be Unverified.`

- **Browser.**
  - Its default is an isolated automation browser.
  - Name the operator's own logged-in browser (Claude in Chrome, for example) only when the operator says so for this run, typically for a target behind a login automation can't pass.
  - Screenshot-only review only when the operator authorises it for this run.

- **Pass label.** The first pass is `QA pass — initial`.

- **Optional guard check.** You may name one URL for it to try once at the start that is not in `QA_ALLOWED_ORIGINS` and goes nowhere, such as `http://guard-check.invalid/`. A denial indicates the guard is running — it exercises navigation only, not path checks. No denial means it may not be, and the QA verifier reports that at the top.

---

## 5. The Brief

```
qa-verifier — QA verification — <pass label>

Step: <mission step number | standalone>
Target URL: <exact URL>
Environment: <name> — confirmed non-production
Design reference / acceptance criteria: <link, path or quoted criteria>
Browser: isolated automation browser | <operator's browser>, named by the operator for this run
Screenshot-only review authorised: no | yes, by the operator, for this run
Pages and widths in scope: <list> | skill defaults
Link-check output: <pasted output> | No link checker installed — cross-origin links will be Unverified.
Guard check URL: <off-allowlist URL> | none
Follows up: QA step <N>, after fix step <N> and review step <N> — re-verify only
Findings to re-check: <list> — re-verify only

Follow .claude/agents/qa-verifier.md and the visual-qa skill. Report only; fix nothing.

When done, end your output with this line:
STEP <step number | standalone> COMPLETE — progress update required before next step.
```

Rules for the brief:

- A re-verify brief uses `QA re-verify 1 of 2` or `QA re-verify 2 of 2`, names the QA step it follows up and the fix and review steps between, and lists the findings to re-check.
- A brief says what to look at, never what will be found: no proposed severity, no count of passes closed without a DEFECT, no "minor" before the QA verifier has graded it.

---

## 6. After The QA Verifier Reports

- Check its files-written line. Every path must be inside `.claude/missions/<mission-folder>/qa/<run-id>/` in a mission, or `.claude/qa/<run-id>/` for standalone QA. The Playwright server's automatically named output files, which sit under `.claude/qa/.playwright-mcp/`, are not listed there and are not a violation.
- **PASS** — meets intent.
- **DEFECT** — blocks.
  - In a mission, the fix follows orchestrator.md: a fix round under the rule Senior developer by escalation only in `.claude/agents/orchestrator.md#delegation-rules`, then `code-reviewer`, then a re-verify.
  - Standalone, report it to the operator; fixing it becomes a `/mission`.
  - A DEVIATION the operator sends back is fixed, reviewed and re-verified like a DEFECT. A DEFECT, or a DEVIATION the operator sent back, still open after `QA re-verify 2 of 2` goes to the operator.
- **DEVIATION** — the operator accepts it or sends it back. You never decide on their behalf.
- **OBSERVATION**, **Unverified**, **Needs human review** — report them to the operator. In a mission they go in the `QA Verdict` section of `DEBRIEF.md`.
- Never override a grade.
- In a mission, run the progress update as for any step.
- **Standalone:** ignore the progress-update line in its sign-off — no progress update and no mission-file writes.

---

## The QA Verifier's Limits, In Brief

- reports, never fixes
- at most three passes: `QA pass — initial`, `QA re-verify 1 of 2`, `QA re-verify 2 of 2`
- no production, ever
- can't ask the operator; its questions come to you
- no reference means no QA
