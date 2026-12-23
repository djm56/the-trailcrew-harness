# The Trailcrew Harness

A multi-agent development harness: one orchestrator and its specialists.

## The Team

The team is listed in `.claude/TEAM-MANIFEST.md`:

| Identifier | Role | Mode | Model | What it does |
|------------|------|------|-------|--------------|
| `orchestrator` | coordinator | primary | opus | Coordinates the specialists. Frames, delegates, checks, closes. Writes no code. |
| `junior-developer` | junior developer | subagent | sonnet | Builds. Takes every scoped coding step. |
| `senior-developer` | senior developer | subagent | opus | **Reserve.** Enters only by escalation: after two `junior-developer` fix rounds, or when the same CRITICAL is still open after two junior fix rounds, confirmed by two reviews. Never in an initial plan. |
| `code-reviewer` | code reviewer | subagent | opus | Reads changed files for correctness, security, style, and docs. Holds no shell. |
| `doc-writer` | doc writer | subagent | haiku | READMEs, docblocks, changelogs, API docs, and every mission file. |
| `qa-verifier` | QA verification | subagent | opus | Drives a browser to verify rendered work against intent. Reports findings; never fixes. Terminal, opt-in phase. |

Each agent is defined by a file in `.claude/agents/`. The orchestrator's full operating rules are in `.claude/agents/orchestrator.md`, and that file is the reference for everything in this section.

## Running Work Through It

- **The orchestrator always plans.** A mission opens with a numbered plan, and each step gets an explicit brief.
- **Delegation rules.** Who gets coding work, what follows every coding step, and when the senior developer is called in are set out in [`.claude/agents/orchestrator.md#delegation-rules`](.claude/agents/orchestrator.md#delegation-rules).
- **`qa-verifier` is an opt-in terminal phase.** It is called through `/qa` after the final coding step and its review. It is never in a plan by default.
- **`doc-writer` keeps the mission files.** It writes `BRIEF.md`, `PROGRESS.md` and `DEBRIEF.md`, and it records each step's progress before the next step starts.

Start a mission with `/mission <request>`, defined in `.claude/commands/mission.md`. Run QA with `/qa <target URL> [design reference or acceptance criteria] [environment name]`, defined in `.claude/commands/qa.md`. Read open GitHub work and choose what to take next with `/intake [OWNER/REPO | issue or PR number | label | milestone]`, defined in `.claude/commands/intake.md`. `/intake` reads issues, milestones, Copilot PRs and the wiki, proposes one mission per item, and writes nothing until you pick one.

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

- `.claude/settings.json` sets the model to `opus`, pre-approves the GitHub, git and read-only commands the guards admit, denies `Bash(sed -i:*)`, `Bash(perl -i:*)`, `gh pr merge`, and pushes to protected branches, and registers the guards described below: the orchestrator, QA, push, gh and write guards.
- The `tools:` line in each file under `.claude/agents/` decides what that subagent can use. An agent file with no `tools:` line inherits every tool.
- `.claude/qa.conf` holds the QA origin lists. See [INSTALL.md](INSTALL.md#5-qa-allowlist-optional).
- `.claude/headless.conf` (from `.claude/headless.conf.example`) answers in advance the questions a headless run would otherwise stop on. See [INSTALL.md](INSTALL.md#7-running-headless).
- `.mcp.json` registers the `playwright` MCP server. See [INSTALL.md](INSTALL.md#4-browser-for-qa-optional).
- `run-headless.sh` starts an unattended run. See [INSTALL.md](INSTALL.md#7-running-headless).

## Fleet runs (harness-run)

`harness-run` runs one `/mission` for a task that the agent-fleet dispatcher hands it. It runs headless and reports the outcome as JSON Lines on standard output. Use it when the dispatcher drives the harness; for a mission you start yourself, use `/mission` or `run-headless.sh`.

    harness-run PROJECT_DIR BRIEF_FILE TASK_ID [--answer-file FILE]

The interface it keeps is `HARNESS-CONTRACT.md` in the agent-fleet repository. The contract names the exit codes, the final line and the gate classes. Standard output holds progress events and then exactly one final line, `status` `done`, `blocked` or `failed`. The orchestrator ends its output with a marker line that `harness-run` reads. `FLEET-DONE: {...}` is written only when the mission's DEBRIEF.md `Outcome` reads `done`. `FLEET-STOP: {...}` is written on every stop that asks the operator, carrying `gate_class` `routine` or `human_required`. A run that ends with neither marker, or whose marker does not parse, is reported as failed.

Each run writes to its `FLEET_RUN_DIR`: `claude-stream.jsonl` (the raw stream), `harness-run.log` (human-readable, with every answer and its source), `state.json` (the status, question and gate class) and `brief.md` (a copy of the brief). The dispatcher sets `FLEET_RUN_DIR` and `FLEET_SLOT`.

Its offline tests use a fake `claude` and make no network call: `tests/harness-run/run-tests.sh`. Phase 0 acceptance is checked by hand with `scripts/fleet-live-check.sh`, which runs the real `claude` and costs usage. A check can leave a new mission folder and hook mode changes in this checkout, because `claude` starts in the harness root. The script deletes nothing. See [INSTALL.md](INSTALL.md#9-fleet-runs-harness-run) for the tidy-up.

## The Orchestrator Guard

`.claude/hooks/orchestrator-guard.sh` is registered in `.claude/settings.json`. It refuses the orchestrator's file writes except to plan files, this project's Claude Code memory folder and this session's scratchpad, and limits its `Bash` to a read-only allowlist with no output redirects to files. The scratchpad is accepted in both of Claude Code's layouts, under `/tmp` or `/private/tmp`: the old one (`/tmp/claude-<N>/<project>/<session-id>/scratchpad`) and the current one (`/tmp/claude-<uid>/s/<digits>/scratchpad`). Project files always go to doc-writer or junior-developer. The orchestrator's GitHub reads are the read tier of the gh rules (see [The GitHub Guard](#the-github-guard)). The orchestrator cannot use `cd` at all, so it reads with absolute paths and `git -C <path>`. The allowlist also admits one shape of `git clone`: a shallow clone of a GitHub wiki into a new folder directly under this session's scratchpad. Nothing runs inside that clone, and each clone prompts for approval. Wiki pages are read again with a fresh clone, not a pull. The Bash allowlist is a best-effort backstop, not a sandbox. The current layout is not tied to this session: nothing in the hook input names its folder, so the guard accepts any scratchpad of the same user in that layout. That loosens the rule. It is not a project write, and it is flagged to the operator as an open decision. Its known limitations are listed in the hook header, and the operator accepted them on 2026-12-04. The symlink risk in the scratchpad and memory folder is listed in the hook header as known and not mitigated; accepting it is the operator's decision.

## The Push Guard

`.claude/hooks/push-guard.sh` is registered in `.claude/settings.json` on `Bash`. It applies to every caller, the orchestrator and every subagent alike. The protected branches are `main`, `master`, `staging`, `development` and `develop`. The guard refuses a push to any of them, in any letter case and any spelling git accepts (`refs/heads/main`, `HEAD:main`, `task/x:main`). Any other branch may be pushed to `origin`, including a Copilot PR branch. The allowed forms are:

- `git push [-u|--set-upstream] origin <branch>`, or `origin <branch>:<same branch>`;
- `git push [-u|--set-upstream] origin HEAD`, while HEAD is on a branch that is not protected;
- a bare `git push`, only when the current branch tracks origin under its own name and the push settings send it there.

`git -C <absolute path> push ...` is judged with the same shape and protected-branch rules as a plain push. The path must be absolute, an existing folder inside a git work tree, with no `..`, no `//` and no symlink in it. No settings file pre-allows it, so it always reaches the operator's prompt. The allow-rule rule in [INSTALL.md](INSTALL.md#3-permissions) explains why no rule may cover it. The guard refuses force, delete, mirror, tag and prune pushes, a second refspec, a destination other than the source, `git -c`, any git option before `push` other than one `-C <dir>`, and any shell operator or quote in the command. Refusals start `push-guard: `. A push that also sends tags (`push.followTags`) is refused in every form. `settings.json` pre-allows the plain forms to `origin`, so `--set-upstream` reaches the operator's permission prompt. The allow rules cannot see the end of a command, so `git push origin feature:main` or `git push origin feature --force` would pass them; the hook reads the whole command and closes those gaps.

Without `jq` or `tr` the guard fails closed for pushes. It refuses any call whose raw text holds both `git` and `push`, so pushes stop until both are installed. The fix is to install `jq`, as [INSTALL.md](INSTALL.md#1-requirements) describes; `tr` is part of every POSIX system. The header of `.claude/hooks/push-guard.sh` lists the checks, the fail-closed path and the known limitations.

## The GitHub Guard

`.claude/hooks/gh-guard.sh` is registered in `.claude/settings.json` on `Bash`. It judges every `gh` call, for every caller, at the tier that caller holds. The rules are in one file, `.claude/hooks/lib/gh-rules.awk`, which the orchestrator guard also reads. The tiers:

| Tier | Callers | Forms |
|------|---------|-------|
| Read | orchestrator, code-reviewer, qa-verifier, and any other caller | `pr view, diff, checks, list, status`; `issue list, view, status`; `repo view`; `label list`; `release list, view`; `workflow list, view`; `project list, view, item-list, field-list`; `search prs, issues, code, commits, repos`; `run list, view`; `auth status`; `version` (`gh version` and `gh --version`); `api` as GET or query-only graphql |
| Write | junior-developer, senior-developer, doc-writer | Read, plus `pr create, edit, comment, ready`; `issue create, comment, edit`; `run rerun` |
| Never | every caller | `pr merge` (with `--auto` too); `pr review --approve`; merging through `gh api`; `repo delete, edit, archive, rename`; rulesets; secrets; variables; `auth` other than `status`; `alias`; `extension`; `config set`; `release create, delete, edit`; `workflow run, enable, disable`; assigning an issue or PR to Copilot |

Anything not in a tier's list is refused, because aliases and extensions can run any program. Output flags are read in every tier: a `--jq` or `-q` program that names `env`, `input`, `import`, `include`, `module`, `$` or `__loc__` is refused, and so are Go templates (`--template`, and `-t` and `-T` where they take one). `/intake` pages with `gh api ... --paginate --jq`, which needs no `--slurp`. Developers write PR and issue bodies in single quotes or from a file with `--body-file`; a body file named like a secret (`.env`, `*.pem`, `*.key`) is refused. The gh guard fails closed for gh only: when it cannot finish its check, a call that names gh is refused. The other hooks differ, and each header gives its own rule: `orchestrator-guard.sh` keeps the fail-open decision of 2026-12-04; `qa-guard.sh` fails closed for the QA verifier's calls only; `push-guard.sh` refuses pushes when `jq` or `tr` is missing; and `write-guard.sh` refuses the calls it cannot check that could name `.git`, `hooksPath`, a find action, `--output`, a git config file or a program-running git setting. The header of `.claude/hooks/gh-guard.sh` gives the reasons and the known limitations.

## The Write Guard

`.claude/hooks/write-guard.sh` is registered in `.claude/settings.json` on `Edit`, `Write`, `MultiEdit`, `NotebookEdit` and `Bash`. It judges every call, for every caller, the orchestrator and every specialist alike, and its refusals start `write-guard: `. It refuses the routes by which an agent could plant a git hook that the guard reads. It is a guard against accidental and casual planting, not a sandbox, in the header's own terms. The operator accepted two limitations on 2026-12-15: a path the shell builds where the guard reads no write target, in a command that does not trigger, is not refused (since mission 2026-12-22-brace-command-break, an expansion or glob in a write or redirect target is refused, so the residue is narrower; the header says what remains); and runner code given inline (`sh -c '...'`) is not read, so there the control is the permission prompt, and a settings allow rule for any runner or wrapper reopens the gap. The operator also accepted on 2026-12-16 two routes that change `HOME` or `PWD` unseen: zsh builtins that set a variable named by an operand, and a `~` redirect target found only by the second pass. On 2026-12-23 the operator confirmed that the second route covers only a `~` target, not the other missed writes. Other routes are not closed either, among them package scripts run from disk, archive extraction, and a config file outside `.git` that an existing `include.path` names. The header of `.claude/hooks/write-guard.sh` lists every known limitation. The pre-allowed git commands run repository hooks (`git commit` runs pre-commit, `git switch` and `git checkout` run post-checkout, `git merge` and `git pull` run post-merge, `git push` runs pre-push), so a planted hook runs outside every other guard.

Mission 2026-12-22-brace-command-break closed the brace command break, the glob and expansion routes into options and write targets, and the `POSIXLY_CORRECT` family of option variables, all as refusals, except the accepted xargs route below. On 2026-12-23 at 13:14 UTC the operator accepted two gaps, with the permission prompt as the control: a `POSIXLY_CORRECT` set in a file that `xargs env` reads, and the zsh glob-group form of `coproc`. The over-refusals of the step 4.5 fixes were accepted by the operator the same day; the over-refusals of the step 4.7 fixes have no recorded operator decision yet. Open items, not accepted, are the heredoc reader (review 4.6 C-1, reopened by review 4.8), the `set -o posix` closure for `builtin set` and `trap` (review 4.6 C-2, not yet confirmed), and eight pre-existing routes. [INSTALL.md](INSTALL.md#3-permissions) lists each one.

It refuses:

- `Edit`, `Write`, `MultiEdit` and `NotebookEdit` on any path with a `.git` component (`.git/hooks/*`, `.git/config`, anything inside a git directory), and on a git config file outside a repository (`.gitconfig`, `git/config`, `etc/gitconfig`). Paths are judged after `..` is resolved and symlinks are followed.
- Bash writes that could plant a hook or set `core.hooksPath`: a write-capable command or a redirect whose target has a `.git` component, a hard link or symlink into `.git`, and any `git config` or `git -c` that names `hooksPath`, in any letter case.
- `find` with `-exec`, `-execdir`, `-ok`, `-okdir`, `-delete`, `-fprint`, `-fprint0`, `-fprintf` or `-fls`, and `git log`, `git diff` or `git show` with `--output`. The wrapped spellings (`env`, `command`, `xargs`, `find -exec git`) are read too.
- Program-running git settings. `git -c KEY=...`, `git config` in any set form and scope, and `git clone --config` or `--config-env`, with a key such as `core.pager`, `core.fsmonitor`, `core.sshCommand`, `diff.external`, `include.path` or `init.templateDir`; assigning one of the variables the header lists, such as `GIT_EXTERNAL_DIFF`, `GIT_SSH_COMMAND`, `GIT_EDITOR` or `GIT_CONFIG_GLOBAL`, as a prefix, with `env` or with `export`; and `git init` or `git clone` with `--template`. `GIT_PAGER=cat` and `PAGER=cat` pass. The header's rule 4 has the full key and variable lists.
- Any Bash command it cannot read safely, when that command names `.git` or `hooksPath`. It fails closed.
- `curl` without `-q` (or `--disable`) as its first argument. Write `curl -q -sI <url>`. No settings file allows curl since 2026-12-19, so each curl call prompts the operator; the QA pre-flight check uses this form.

Plain reads still pass: `find` without those actions, `git log` and `git diff` without `--output`, `cat .git/HEAD`, `git config --get` of keys other than `hooksPath`, and `git -c` with a key that runs nothing.

The operator also accepted these limitations, each named in the header's Known limitations with its date. A config file outside `.git` that an existing `include.path` names (2026-12-17 13:43 UTC). `hash -p`, `alias`, and a `PATH=`, `export PATH=` or `env PATH=` prefix that runs a program under a trusted name; `git rebase -x`; and quoted code given to `git submodule foreach` (2026-12-18 06:22 UTC, scope confirmed 09:39 UTC). A program planted on `PATH` under a trusted name, with no prompt as the control (2026-12-18 07:46 UTC). The brace command break, and options made by a glob or an expansion, carried to a later mission (decided 2026-12-18 14:13 UTC, confirmed 2026-12-18 15:09 UTC and 2026-12-19). The `cp`, `mv`, `uniq` and `tree` routes through the brace break and option globs, with a symlink into `.git/hooks` as the precondition, carried to a later mission (2026-12-21 06:31 UTC). The operator removed the allow rules for `rg`, `sort` and `curl` on 2026-12-19, so those commands prompt.

The guard is registered with `"onFailure": "block"` and a timeout of 10 seconds. `onFailure` needs Claude Code v2.1.295 or later; on an older build a hook timeout or crash lets the call through. See [INSTALL.md](INSTALL.md#1-requirements). The guard fails closed for the calls it cannot check: when it cannot finish, it refuses a call that could name `.git`, `hooksPath`, a find action, `--output`, a git config file or a program-running git setting, or a write, and lets through plain text. Its known limitations are listed in the header of `.claude/hooks/write-guard.sh`. The settings deny rules are a second layer for the forms a pattern can express. A syntax error in the hook refuses every `Edit`, `Write`, `MultiEdit`, `NotebookEdit` and `Bash` call; [INSTALL.md](INSTALL.md#8-checking-it-works) gives the recovery.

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
