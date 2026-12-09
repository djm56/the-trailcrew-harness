# The Trailcrew Harness

A multi-agent development harness: one orchestrator and its specialists.

## The Team

The team is listed in `.claude/TEAM-MANIFEST.md`:

| Identifier | Role | Mode | Model | What it does |
|------------|------|------|-------|--------------|
| `orchestrator` | coordinator | primary | opus | Coordinates the specialists. Frames, delegates, checks, closes. Writes no code. |
| `junior-developer` | junior developer | subagent | haiku | Builds. Takes every scoped coding step. |
| `senior-developer` | senior developer | subagent | sonnet | **Reserve.** Picks up code after `junior-developer` completes its fix rounds. Never in an initial plan. |
| `code-reviewer` | code reviewer | subagent | sonnet | Reads changed files for correctness, security, style, and docs. Holds no shell. |
| `doc-writer` | doc writer | subagent | haiku | READMEs, docblocks, changelogs, API docs, and every mission file. |
| `qa-verifier` | QA verification | subagent | opus | Drives a browser to verify rendered work against intent. Reports findings; never fixes. Terminal, opt-in phase. |

Each agent is defined by a file in `.claude/agents/`. The orchestrator's full operating rules are in `.claude/agents/orchestrator.md`, and that file is the reference for everything in this section.

## Running Work Through It

- **The orchestrator always plans.** A mission opens with a numbered plan, and each step gets an explicit brief.
- **Delegation rules.** Who gets coding work, what follows every coding step, and when the senior developer is called in are set out in [`.claude/agents/orchestrator.md#delegation-rules`](.claude/agents/orchestrator.md#delegation-rules).
- **`qa-verifier` is an opt-in terminal phase.** It is called through `/qa` after the final coding step and its review. It is never in a plan by default.
- **`doc-writer` keeps the mission files.** It writes `BRIEF.md`, `PROGRESS.md` and `DEBRIEF.md`, and it records each step's progress before the next step starts.

Start a mission with `/mission <request>`, defined in `.claude/commands/mission.md`. Run QA with `/qa <target URL> [design reference or acceptance criteria] [environment name]`, defined in `.claude/commands/qa.md`.

## Where Things Live

- **Mission folders** — `.claude/missions/<YYYY-MM-DD>-<short-slug>/`. The date is the UTC date and the slug is kebab-case, taken from the objective. A folder holds `BRIEF.md` and `PROGRESS.md`, plus `DEBRIEF.md` at close. A folder with no `DEBRIEF.md` is open. The `DEBRIEF.md` template carries an `Outcome` line that reads `done | failed`. Mission folders are local: `.gitignore` ignores everything in `.claude/missions/` except `.gitkeep`, so they are never committed.
- **Mission QA evidence** — `.claude/missions/<mission-folder>/qa/<run-id>/`.
- **Standalone QA evidence** — `.claude/qa/<run-id>/`, written by `/qa` when it runs outside a mission.
- **Templates** — `.claude/templates/mission/`, holding `MISSION-TEMPLATE.md` and `DEBRIEF-TEMPLATE.md`. These are the only authority for the mission files.
- **Operator profile** — `.claude/about/`. Optional. `/about-setup` (`.claude/commands/about-setup.md`) creates it. Without it, the team runs on defaults.
- **Doctrine** — `.claude/PRINCIPLES.md`, `.claude/agents/`, and `.claude/skills/`.
- **Headless runner** — `run-headless.sh`, for unattended runs. See [INSTALL.md](INSTALL.md#7-running-headless).
- **Headless answers** — `.claude/headless.conf`, copied from `.claude/headless.conf.example`. It is not committed.
- **MCP servers** — `.mcp.json`, which registers the `playwright` browser server for QA.

## Getting Started

Setup, permissions, the QA browser, interactive and headless runs, and the checks that confirm it all works are in [INSTALL.md](INSTALL.md).

## Configuration

- `.claude/settings.json` sets the model to `opus`, denies `Bash(sed -i:*)` and `Bash(perl -i:*)`, and registers the guards described below. The push guard is registered there too.
- The `tools:` line in each file under `.claude/agents/` decides what that subagent can use. An agent file with no `tools:` line inherits every tool.
- `.claude/qa.conf` holds the QA origin lists. See [INSTALL.md](INSTALL.md#5-qa-allowlist-optional).
- `.claude/headless.conf` (from `.claude/headless.conf.example`) answers in advance the questions a headless run would otherwise stop on. See [INSTALL.md](INSTALL.md#7-running-headless).
- `.mcp.json` registers the `playwright` MCP server. See [INSTALL.md](INSTALL.md#4-browser-for-qa-optional).
- `run-headless.sh` starts an unattended run. See [INSTALL.md](INSTALL.md#7-running-headless).

## The Orchestrator Guard

`.claude/hooks/orchestrator-guard.sh` is registered in `.claude/settings.json`. It refuses the orchestrator's file writes except to plan files, this project's Claude Code memory folder and this session's scratchpad, and limits its `Bash` to a read-only allowlist with no output redirects to files. The allowlist includes read-only pull request, check and CI run inspection with the GitHub CLI; the hook header and the allow rules in `settings.json` list the exact forms. The hook also allows `gh api` as a GET or a graphql query, but `settings.json` denies `gh api` in its plain spelling. Project files always go to doc-writer or junior-developer. The Bash allowlist is a best-effort backstop, not a sandbox. Its known limitations are listed in the hook header, and the operator accepted them on 2026-12-04. The symlink risk in the scratchpad and memory folder is listed in the hook header as known and not mitigated; accepting it is the operator's decision.

## The Push Guard

`.claude/hooks/push-guard.sh` is registered in `.claude/settings.json` on `Bash`. It applies to every caller, the orchestrator and every subagent alike. Within its scope it allows only the plain push of a task branch to `origin`: `git push [-u|--set-upstream] origin task/<name>[:task/<name>]`, with the destination, if given, the same task branch. `settings.json` pre-allows only the plain and `-u` forms, so `--set-upstream` reaches the operator's permission prompt. The hook refuses every other push shape, including a push to `main` or `staging`, a force push, a second refspec, a destination other than the source, and any shell operator or quote in the command.

The prefix-matched allow rules in `settings.json` cannot see the end of a command, so `git push origin task/x:main` or `git push origin task/x --force` would pass them. The hook reads the whole command and closes those gaps. Push spellings the allow rules do not cover, such as the long form `--set-upstream`, reach the operator's permission prompt rather than being pre-allowed. Merging stays with the operator: `gh pr merge` and `gh api` in their plain spelling are denied in `settings.json`.

The guard fails open. Without `jq` or `tr` it prints nothing and writes a one-line note to stderr. Its extra checks, which catch push shapes the prefix-matched allow rules miss, are then off; the `settings.json` allow and deny rules still apply. The fix is to install `jq`, as [INSTALL.md](INSTALL.md#1-requirements) describes; `tr` is part of every POSIX system. The header of `.claude/hooks/push-guard.sh` lists the checks and the known limitations.

## The QA Guard

`.claude/hooks/qa-guard.sh` is registered in `.claude/settings.json` and in the frontmatter of `.claude/agents/qa-verifier.md`. It runs in every mode, including `-p`. It runs before every `Write`, `Edit` and MCP tool call that the QA verifier makes, browser tools included, and it judges only calls made by the `qa-verifier` agent.

- **Navigation.** A `url` outside the origin allowlist is refused. A match on `QA_BLOCKED_ORIGINS` is refused even if the origin is allowed.
- **Paths.** Any path field outside `.claude/qa/` or `.claude/missions/<mission-folder>/qa/` is refused. Recognised fields are those whose names end in `path`, `paths`, `file`, `files`, `filename`, `filenames`, `dir` or `directory`. Only `sourcePath` may also read from `.claude/skills/visual-qa/`.
- **Saved files.** A tool call with `save_to_disk` set to true is refused, because the destination of that file cannot be checked.
- **Failure.** The guard fails closed. Missing `jq`, an unreadable `qa.conf`, a malformed origin entry, or input that is not JSON each cause a denial.
- **Known limits.** The guard does not see clicks, form submits, scripted navigation, server redirects, in-page `fetch`, XHR or `window.open`, inline script content, reads, or writes without a recognised path field. It does not see path fields under unrecognised names or inside nested objects. `.claude/agents/qa-verifier.md` (The Guard) sets out the rules that cover these.
- **Symlinks.** Paths are resolved lexically. A symlink already inside a QA folder is followed by whatever writes through it. This is a documented limitation, not a guarded case.
- **Server snapshots.** The Playwright MCP server writes its own automatically named output files (page snapshots, console logs, screenshots taken without a file name, and the like) to `.claude/qa/.playwright-mcp/`, relative to the directory the server starts in. The guard does not see them, and `.gitignore` keeps them out of git; they are not QA evidence.

The QA verifier's tools, from the `tools:` line in `.claude/agents/qa-verifier.md`, are `Read`, `Glob`, `Grep`, `Edit`, `Write`, `TodoWrite`, and the tools of the `playwright`, `chrome-devtools` and `claude-in-chrome` browser servers. The Playwright tools `browser_run_code_unsafe` and `browser_install` are disallowed. It holds no `Bash`.
