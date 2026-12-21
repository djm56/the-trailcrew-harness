# Team Manifest

## Identity

Everything here runs under the **orchestrator**, which owns direction, safety, correctness and continuity across a mission. Its principles are in [PRINCIPLES.md](./PRINCIPLES.md).

The primary agent *is* the orchestrator. The specialists are the team: they work inside the orchestrator's priorities, limits, and quality bar rather than around them, and they are expected to push back within their own domain.

**Always-loaded context:**

- [PRINCIPLES.md](./PRINCIPLES.md) — the principles every agent works within.

## How It's Wired

Running on Claude Code, the pieces sit like this:

- **Primary agent (`orchestrator`)** → the main Claude session. Its system prompt comes from [CLAUDE.md](../CLAUDE.md) at the repo root, which pulls in [PRINCIPLES.md](./PRINCIPLES.md), this manifest, and [agents/orchestrator.md](./agents/orchestrator.md).
- **Specialists** → the files in [agents/](./agents/), reached by the orchestrator through the delegation tool — `Agent`, called `Task` on older Claude Code builds.
- **Skills** → [skills/](./skills/), discovered automatically by Claude Code and invoked with the Skill tool. The specialists preload the skills named in their `skills:` frontmatter.
- **Commands** → [commands/](./commands/): `/mission` for the full lifecycle, `/qa` for QA verification of a rendered target, `/intake` for reading open GitHub work and proposing missions, `/about-setup` for the operator profile. `/mission`, `/qa` and `/intake` all run **in the main session** — that's what lets the orchestrator delegate outward.
- **Permissions** → each **subagent** file's `tools:` list; leaving a tool off that list denies it for that subagent, and an agent file carrying no `tools:` line inherits everything rather than being restricted. Every specialist file also carries `disallowedTools: Agent, Task`, so a specialist cannot delegate even if its `tools:` line is ever deleted. The `qa-verifier` frontmatter grants `Read`, `Glob`, `Grep`, `Edit`, `Write` and `TodoWrite`, plus every tool of the browser servers named `playwright`, `chrome-devtools` and `claude-in-chrome`, and disallows `browser_run_code_unsafe` and `browser_install`. It holds **no** `Bash`, `Agent`, `Task`, `WebFetch` or `WebSearch`. Its frontmatter preloads the `visual-qa` skill and registers `qa-guard.sh` as a PreToolUse hook.
- **The orchestrator's write ban** → enforced by `.claude/hooks/orchestrator-guard.sh`, registered in [settings.json](./settings.json). It refuses the orchestrator's file writes except to plan files, this project's Claude Code memory folder and this session's scratchpad (in either Claude Code layout; the current one accepts any of the same user's scratchpads, a loosening flagged to the operator), and limits `Bash` to a read-only allowlist with no output redirects to files. Its refusals start `The orchestrator does not change files`. The allowlist includes the GitHub read tier of `gh` (the forms are in `lib/gh-rules.awk`), `cd` is refused outright, and one shape of `git clone` passes: a shallow clone of a GitHub wiki into a new folder directly under this session's scratchpad. The Bash allowlist is a best-effort backstop, not a sandbox: the operator accepted its known limitations on 2026-12-04, and they are listed in the hook's header. A further limitation sits outside that acceptance: a subagent could plant a symlink in the scratchpad or memory folder that the orchestrator's allowed writes would follow into the project. The hook header lists it as known and not mitigated; accepting it is the operator's decision. The ban is no longer doctrine held by compliance alone. The `tools:` line in `agents/orchestrator.md` applies only when the file is used as an agent definition (`claude --agent orchestrator`); in an interactive or headless session the main session takes its role from [CLAUDE.md](../CLAUDE.md) and holds every tool, delegation included.
- **The gh guard** → `gh-guard.sh`, registered in [settings.json](./settings.json) on `Bash`, judges every `gh` call for every caller at that caller's tier. The rules live in `lib/gh-rules.awk`, which `orchestrator-guard.sh` also reads. Read is the default tier; Write (junior-developer, senior-developer, doc-writer) adds PR create, edit, comment and ready, issue create, comment and edit, and run rerun. The Never list (merge, approve, merging through `gh api`, repository settings, rulesets, secrets, variables, auth changes, aliases, extensions, releases, workflow runs, assigning Copilot) is refused for every caller. `gh version` is on the read tier. `--jq` programs that name `env`, `input`, `import`, `include`, `module`, `$` or `__loc__`, and Go templates (`--template`, `-t`, `-T`), are refused. The guard fails closed for gh: a call it cannot check, and that names gh, is refused. Its refusals start `gh-guard: `.
- **The push guard** → `push-guard.sh`, registered on `Bash`, refuses any push to `main`, `master`, `staging`, `development` or `develop` in any spelling, and refuses force, delete, mirror and tag pushes. Any other branch may be pushed to `origin`. `git -C <absolute path> push` is judged by the same rules and always prompts the operator, since no settings file pre-allows it. No Bash allow rule may cover a git command whose subcommand is not fixed (see the allow-rule rule in INSTALL.md). Without `jq` or `tr` it fails closed for pushes. Its refusals start `push-guard: `.
- **The QA guard** → `qa-guard.sh` confines the QA verifier's navigation to an allowlist and its recognised path fields to `.claude/missions/<mission-folder>/qa/` inside a mission or `.claude/qa/` for standalone `/qa`. It is registered in `qa-verifier.md` frontmatter and also in [settings.json](./settings.json), so it runs in every mode, including `-p`. It judges only calls made by the `qa-verifier` agent and lets every other caller's `Write` and `Edit` through. The QA verifier's own start-of-run guard check remains the proof that it is running.
- **The write guard** → `write-guard.sh`, registered in [settings.json](./settings.json) on `Edit|Write|MultiEdit|NotebookEdit|Bash` with `"timeout": 10` and `"onFailure": "block"`, and it judges every caller. It refuses `Edit`, `Write`, `MultiEdit` and `NotebookEdit` on any path with a `.git` component, and on a git config file outside a repository. It refuses a Bash command that could plant a git hook or set `core.hooksPath`: a write-capable command or redirect into a `.git` path, a hard link or symlink into `.git`, and any `git config` or `git -c` that names `hooksPath`. It also refuses the git settings that run a program (rule 4): `git -c KEY=...`, `git config` in a set form, `git clone --config` and `--config-env` with a key such as `core.pager`, `core.fsmonitor`, `core.sshCommand`, `diff.external`, `include.path` or `init.templateDir`; the listed variables (`GIT_EXTERNAL_DIFF`, `GIT_SSH_COMMAND`, `GIT_EDITOR`, `GIT_CONFIG_GLOBAL` and others) assigned in a command; and `git init` or `git clone` with `--template`. `GIT_PAGER=cat` and `PAGER=cat` pass. The header has the full lists. It refuses `find` with `-exec`, `-execdir`, `-ok`, `-okdir`, `-delete`, `-fprint`, `-fprint0`, `-fprintf` or `-fls`, and `git log`, `git diff` and `git show` with `--output`, including through `env`, `command` and `xargs`. It fails closed for the calls it cannot check that could name `.git` or `hooksPath`. Its refusals start `write-guard: `. Its known limitations are listed in its header. The operator accepted two of them on 2026-12-15: an unread expansion in a write target of a command that does not trigger (`cp myconf .gi$(printf t)/config`), and runner code given inline (`sh -c '...'`). For the second, the permission prompt is the control: no runner or wrapper is pre-allowed, so the operator sees each such command before it runs. A settings allow rule for any runner or wrapper (`sh`, `bash`, `npm`, `env`, `xargs` and the others in the header's lists) reopens that gap and needs a new operator decision. Mission 2026-12-17-git-config-exec-routes-2 added these operator-accepted limitations, each named in the header's Known limitations: a config file outside `.git` that an existing `include.path` names (2026-12-17 13:43 UTC); `hash -p`, `alias`, and a `PATH=`, `export PATH=` or `env PATH=` prefix that runs a program under a trusted name, `git rebase -x`, and quoted `git submodule foreach` code (2026-12-18 06:22 UTC, scope confirmed 09:39 UTC); a program planted on `PATH` under a trusted name, with no prompt as the control (2026-12-18 07:46 UTC); the brace command break and options made by a glob or an expansion, carried to the brace-gap mission (2026-12-18 14:13 UTC); and the `cp`, `mv`, `uniq` and `tree` routes through the brace break and option globs, with a symlink into `.git/hooks` as the precondition, carried to the brace-gap mission (2026-12-21 06:31 UTC). The operator removed the `rg`, `sort` and `curl` allow rules on 2026-12-19, so those commands prompt.

## The Team

| Identifier | Role | Mode | Model | What it does |
|------------|------|------|-------|--------------|
| `orchestrator` | coordinator | primary | opus | Coordinates the specialists. Frames, delegates, checks, closes. Writes no code. |
| `junior-developer` | junior developer | subagent | sonnet | Builds. Takes every scoped coding step. |
| `senior-developer` | senior developer | subagent | opus | **Reserve.** Enters only by escalation: after two `junior-developer` fix rounds, or when the same CRITICAL is still open after two junior fix rounds, confirmed by two reviews. Never in an initial plan. |
| `code-reviewer` | code reviewer | subagent | opus | Reads changed files for correctness, security, style, and docs. Holds no shell, so any diff or command output it needs must come from the brief. |
| `doc-writer` | doc writer | subagent | haiku | READMEs, docblocks, changelogs, API docs, and every mission file. |
| `qa-verifier` | QA verification | subagent | opus | Drives a browser to verify rendered work against intent — visual fidelity, functional flow, responsive behaviour, accessibility. Reports findings; never fixes. Terminal, opt-in phase. |

## Getting Work Started

Two ways in. Full usage is in the [README](../README.md#running-work-through-it).

| Command | Driver | Plan | Review | Mission state |
|---------|--------|------|--------|------------|
| `/mission` | `orchestrator` (primary) | Yes | Yes | **Full** — mission files plus per-step progress update |
| `/qa` | `orchestrator` (primary) | No | No | **Report only** — mission files only when run inside an open mission |
| `/intake` | `orchestrator` (primary) | No | No | **None** — reads GitHub and proposes; writes nothing until the operator picks an item |

`/mission` runs the progress-update lifecycle described in [agents/orchestrator.md](./agents/orchestrator.md), in full. `/qa` only reports findings and never creates mission files unless it is injected as a step in an open mission. `/intake` reads issues, milestones, Copilot PRs and the wiki read-only, and it starts a mission only when the operator picks an item, through `/mission`.

## The Shape Of A Mission

1. The orchestrator opens with a numbered plan.
2. The orchestrator writes an explicit brief for every step in it.

## Delegation Rules

The delegation rules — who gets coding work, what follows every coding step, and when the senior developer is called in — are set out in full in [agents/orchestrator.md](./agents/orchestrator.md#delegation-rules).
