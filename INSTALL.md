# Installing the Trailcrew Harness

How to set up the harness, run it interactively or headless, and check that it works. Run every command from the harness root (the folder that holds this file) unless a step says otherwise.

## 1. Requirements

- `claude` (Claude Code) on `PATH`, at v2.1.295 or later. Check it with `claude --version`. `.claude/settings.json` registers the write guard with `"onFailure": "block"`, a key that Claude Code reads from v2.1.295. On an older build a hook timeout or crash lets the call through, so the write guard is not a control there.
- `jq` on `PATH`. The hooks need it, and a machine without it behaves differently in each:
  - Without `jq`, `.claude/hooks/qa-guard.sh` refuses every QA verifier call.
  - Without `jq`, `.claude/hooks/orchestrator-guard.sh` lets every call through, so the orchestrator write ban is off. The operator kept this fail-open behaviour on 2026-12-04. The fix is to install `jq`.
  - Without `jq` or `tr`, `.claude/hooks/push-guard.sh` refuses every call whose text holds both `git` and `push`, so pushes stop until both are installed. The `settings.json` rules still apply to other calls. The fix is to install `jq`; `tr` is part of every POSIX system.
  - Without `jq` or `awk`, or when `.claude/hooks/lib/gh-rules.awk` is missing or unreadable, `.claude/hooks/gh-guard.sh` refuses any call whose text names gh and that it cannot check. This is deliberate for gh. The other hooks differ, and each header gives its own rule: `orchestrator-guard.sh` fails open, as the 2026-12-04 decision keeps it; `qa-guard.sh` fails closed for the QA verifier's calls only; `push-guard.sh` refuses pushes without `jq` or `tr`; and `write-guard.sh` fails closed for the calls it cannot check (the next bullet).
- Without `jq`, or when `awk` is missing or fails, `.claude/hooks/write-guard.sh` cannot finish its check. It then refuses a call whose raw text could name `.git`, `hooksPath`, a find action, `--output` or a git config file, and a Bash call that holds a quote, a backslash, a `$`, a backtick, a glob, a brace, a `>` or a write-capable word. A Bash call that could set a program-running git setting is refused too: a listed variable followed by `=` or `+=`, or `git` with `-c`, `--config-env`, `--config`, `--template` or `config` as a word. The fix is to install `jq`. `awk` is part of every POSIX system.
- Node.js 18+, only if you use QA. The Playwright MCP server starts through `npx`.
- `gh` (GitHub CLI), authenticated with `gh auth login`. Optional. Agents use it for GitHub work: reads of pull requests, issues, runs, releases, workflows, projects and search, and, for the developer agents, writes to pull requests and issues. Section 3 lists the tiers. Without `gh`, opening the PR is left to the operator.

## 2. First-time setup

```bash
git clone https://github.com/djm56/the-trailcrew-harness.git
cd the-trailcrew-harness
chmod +x start-claude.sh run-headless.sh .claude/hooks/*.sh
claude            # once, interactively: accept the workspace trust dialog, then /exit
```

The trust dialog matters. Hooks registered in the project's settings take effect only after the workspace is trusted.

## 3. Permissions

`.claude/settings.json` is committed and shared. It sets `acceptEdits` as the default mode, pre-approves read-only and local commands, pre-approves the GitHub read and write forms and the pushes the push guard admits, keeps merging and every other push with the operator, and registers the hooks, the push guard, the gh guard and the write guard included. The exact allow and deny rules are in `.claude/settings.json`, and the push guard is described in [README.md](README.md#the-push-guard).

Project build and test commands differ per project, so they are not in that file. Put them in `.claude/settings.local.json`, which is personal and never committed (it is in `.gitignore`). Never add a `git -C` push rule there: see the allow-rule rule below.

```json
{
  "permissions": {
    "allow": ["Bash(npm test:*)", "Bash(npm run build:*)"]
  }
}
```

**Warning: a runner rule reopens a gap.** An allow rule for any runner (`npm`, `make`, `sh`, `bash`, `python`, `node`, and the others in the runner list in the header of `.claude/hooks/write-guard.sh`) or wrapper lets an agent run code it wrote itself, with no prompt. An agent could edit `package.json` so that `npm test` writes `.git/hooks/pre-commit`, and write-guard does not read what a package script runs. So each such rule reopens the hook-planting gap, and the operator accepts that per rule. The two examples above are kept on that basis (operator decision, 2026-12-15).

The git-workflow skill uses `git pull`, `git fetch` and `git merge`. Only exact forms are pre-approved: `git fetch`, `git fetch origin` and `git fetch origin <base>`; `git pull` and `git pull --ff-only`, each with and without `origin <base>`; and `git merge origin/<base>` or `git merge <base>`. The base branches are `main`, `master`, `development`, `develop` and `staging`. Any other pull or merge prompts in interactive mode and is refused in headless mode.

To allow another pull or merge, add its exact form to `.claude/settings.local.json`, one line per form. A `git -C … push` is never added as a rule (see the allow-rule rule below):

```json
{
  "permissions": {
    "allow": ["Bash(git merge origin/release-1)"]
  }
}
```

Do not add a prefix rule such as `Bash(git pull:*)` or `Bash(git merge:*)`. A prefix rule also admits any option after the branch, such as `--upload-pack`, which names the program git runs on the remote side, and any URL in place of a remote.

Without an allow rule, a headless run refuses the command and ends the step with a `permission` BLOCKED report.

A command that is in neither file prompts in interactive mode and is refused in headless mode. Nobody is there to answer a prompt in a headless run.

A refused call is not retried and not worked around. The agent that met it ends its step with `STEP [N] BLOCKED` and a `NEEDS` line that names the one thing that would unblock it, such as the allow rule `"Bash(npm test:*)"`. The protocol is in the "When A Call Is Refused" section of each agent file in `.claude/agents/`, and the orchestrator's handling is in `.claude/agents/orchestrator.md` (Execution Loop, step B). Add the named rule to `.claude/settings.local.json` and run again. For a runner rule such as `Bash(npm test:*)`, read the runner-rule warning above first. If the `NEEDS` line names a `git -C … push`, do not add it as a rule: that push is answered at the operator's prompt (see the allow-rule rule above).

Agents may push any branch that is not protected to `origin`, including a Copilot PR branch: `git push origin <branch>`, `git push -u origin <branch>`, `git push origin HEAD` and a bare `git push` while HEAD is on such a branch. The protected branches are `main`, `master`, `staging`, `development` and `develop`; the push guard refuses every push to them, in any spelling. It also refuses force, delete, tag and mirror pushes. `git push --set-upstream` reaches the operator's prompt. The developer agents open PRs and edit them with `gh pr create` and `gh pr edit`. Merging, deploying and every other push stay with the operator. The header of `.claude/hooks/push-guard.sh` sets out the scope and what happens without `jq` or `tr`.

**The allow-rule rule.** In every settings scope (`.claude/settings.json`, `.claude/settings.local.json`, the user's `~/.claude/settings.json` and managed settings), no `Bash` allow rule may match a git command whose subcommand is not fixed. That forbids a `*` before the rule's end, a bare `Bash`, any rule beginning `Bash(git -`, `Bash(git:*)`, `Bash(git *)`, and wrapped spellings such as `Bash(env git …)`, `Bash(command git …)`, `Bash(sudo git …)` and `Bash(xargs git …)`. A trailing `:*` after a fixed subcommand is allowed, as in `Bash(git status:*)`. Such a rule pre-approves git commands that the push guard does not judge, for example `git -c core.fsmonitor=<program> status push origin`, which the guard passes because its subcommand is `status`. So a `git -C <dir> push` is never added as a rule in any file: it is judged by the push guard and then answered at the operator's prompt. The test suite checks only the repository's `settings.json` and `settings.local.json`. User and managed settings are not checked, so the written rule is the only control there. The header of `.claude/hooks/push-guard.sh` gives the full reasons.

**The curl rules.** No settings file allows curl. The operator removed the read-only allow rules `Bash(curl -q -sI:*)` and `Bash(curl -q -I:*)` on 2026-12-19, so every curl call prompts the operator in an interactive session and is refused in a headless run. Curl must take `-q` (or `--disable`) as its first argument, because otherwise it reads `~/.curlrc`, which can set an output file. `.claude/hooks/write-guard.sh` refuses curl without it, so write `curl -q -sI <url>`, never `curl -sI <url>`. The QA reachability check is a curl call, so headless QA cannot clear it (see `.claude/agents/orchestrator.md`, Headless Mode). A curl allow rule would reopen, with no prompt, the curl routes the write-guard header names (`curl -q -sI -H x{} -Kcfg`, and `curl -q -sI -*` with a planted `-Kcfg` file). The operator removed the rules after review 4.14 found those routes, so a new allow rule needs a new operator decision.

**The write guard: accepted limitations, closed routes, open items.** The header of `.claude/hooks/write-guard.sh` is the full record. This part gives the summary, with the date of each operator decision.

Accepted by the operator. Each line names its control where one applies; a line that names none has no control beyond the guard's own refusals.

- **2026-12-15, a path the shell builds where the guard reads no write target.** The example first accepted, `cp myconf .gi$(printf t)/config`, is refused now. What remains is a write made by code the guard does not read, or a word the guard does not read as a write target.
- **2026-12-15, runner code given inline** (`sh -c '...'`, `eval '...'`, and the like). The text the runner gets is not read when the command names no trigger. No runner or wrapper is pre-allowed, so each such command prompts.
- **2026-12-16, zsh builtins that set a variable named by an operand** (for example `zformat -f`, `zregexparse`, `getln`, `pcre_match -v`, `zselect -a`). They can set `HOME` or `PWD` unseen. Not refused.
- **2026-12-16, a `~` redirect target found only by the second pass.** On 2026-12-23 at 06:10 UTC the operator decided that this acceptance covers only a `~` target. Other second-pass misses are refused since step 4.5, provided the heredoc reader stays in step with the shell. Where it does not, the miss is open (open item 1 below).
- **2026-12-23 13:14 UTC, environment assignments read from stdin through `xargs env`** (a `POSIXLY_CORRECT` set in a file that `xargs` reads). `xargs` is not pre-allowed.
- **2026-12-23 13:14 UTC, the zsh glob-group form of `coproc`** (a glob group after `coproc cp`). `coproc` is not pre-allowed.
- **2026-12-23 13:14 UTC, the over-refusals of step 4.5.** Accepted: any word that names one of the listed option variables, such as `grep -rn POSIXLY_CORRECT src`, `echo POSIXLY_CORRECT` and `unset POSIXLY_CORRECT`; an unread setter next to `cp`, `mv`, `rg` or `sort`, such as `n=$((n + 1)); cp a b`; and a `>` followed by an expansion in a partly read command, such as `git commit -m "a -> $b" -m "$(date)"`.
- **Earlier missions.** Mission 2026-12-17-git-config-exec-routes-2 and the 2026-12-18 and 2026-12-21 decisions accepted further routes (an `include.path` file, `hash -p`, `alias`, a `PATH=` prefix, a program planted on `PATH`, `git rebase -x`, quoted `git submodule foreach` code). Each is named under Known limitations in the header.

No operator decision is on record yet for the step 4.7 over-refusals. They are refused until the operator decides. The named cases are: arithmetic with a shift (`echo $((1 << 2))`); a `<<` inside quotes; a `<<` in a comment; a here-document inside backticks; an unquoted delimiter whose body has a backslash line; a delimiter with a `$` in it (`cat <<E$x`); `case` inside a `$( )` or `( )` of a partly read command; a heredoc whose delimiter is never reached inside a quoted `$( )`; `set -o posix` next to `cp`; `set --` with the word `posix` next to `cp` (`set -- posix; cp a b`); `set "$@"` next to `cp` (`set "$@"; cp a b`); and any mention of `SYSTEM_WGETRC`, which the main scanner refuses wherever it appears. The fail-closed path also refuses any mention of `posix`. Several rarer forms are named only in the header's over-refusal entries.

Closed by mission 2026-12-22-brace-command-break, as refusals. Each step is named in the header.

- **The brace command break** (step 1). An unquoted `{` or `}` that touches a word character no longer ends the command, so the words after it are judged. A lone brace is read both ways. The parenthesis break (step 4.1) and the `<(` and `>(` break are closed the same way.
- **Options made by a glob or an expansion** (steps 3, 4.1 and 4.3). A word before the end of options that the shell can turn into an option, or into several words, is refused for `cp`, `mv`, `install`, `rsync`, `scp`, `ln`, `curl`, `wget`, `tar`, `unzip`, `cpio`, `patch`, `uniq`, `tree`, `sort`, `rg` and every git subcommand except `push`. `push` stays with `push-guard.sh`.
- **Glob and expansion write targets, and redirects to an expansion** (steps 4.1, 4.3 and 4.5). A glob or expansion in any write-target position is refused, quoted or not. A redirect target with `$`, a backtick or a glob is refused the same way. `/dev` sinks, descriptor copies and input redirects still pass.
- **Reading `cp`, `mv`, `install`, `uniq` and `tree` as their parsers do** (step 4.3). The target is the operand the parser gives, not the last word that does not start with `-`.
- **Option variables** (step 4.5, and `SYSTEM_WGETRC` in step 4.7). `POSIXLY_CORRECT`, `POSIX_ME_HARDER`, `TAR_OPTIONS`, `UNZIP`, `UNZIPOPT`, `WGETRC`, `SYSTEM_WGETRC` and `PARALLEL` are refused by name, and an unread setter next to an option-reading command is refused.
- **The awk program** is read from file descriptor 3 (`awk -f /dev/fd/3`, step 4.5), so the 131,072-byte argument limit no longer bounds it.
- **`set -o posix` and `POSIXLY_CORRECT`** (step 4.7, partly). A `set`, `shopt`, `setopt` or `unsetopt` word that holds `posix` next to an option-reading command is refused. See the second open item below.

Open, not accepted. None of these is accepted. The operator decided on 2026-12-23 13:14 UTC that the eight routes in item 3 go to a follow-up mission, which is not yet opened. On 2026-12-23 at 15:24 UTC the operator decided to close the mission with Outcome `failed`, and the open items carried to a follow-up mission. Items 1 and 2 are therefore carried forward, not accepted. They are recorded here and in the header, and none of them is pre-allowed.

1. **The heredoc reader (review 4.6 C-1, still open after step 4.7 and reopened by review 4.8).** The step 4.5 and 4.7 second pass refuses a command with an unbalanced quote in a heredoc body, with the bodies emptied, and fails closed on eighteen named cases. The reader is not complete. It treats `<(` and `>(` as a plain `(`, so a waiting heredoc body can be read past the point where bash reads it. It does not follow `$[` inside double quotes or inside `${ }`. So it can fall out of step with the shell in both places. The header's heredoc entry says it fails closed wherever it may fall out of step; for these two cases that is not yet true (review 4.8 W-1).
2. **The `set -o posix` closure (review 4.6 C-2).** Under `set -a` or `set -o allexport`, `set -o posix` binds `POSIXLY_CORRECT`. The fix refuses `set`, `shopt`, `setopt` and `unsetopt` words that hold `posix`. It is not confirmed for `builtin set` or for `trap` code strings (review 4.8 W-3).
3. **Eight pre-existing routes (review 4.6 C-3).** They run `cp` or a redirect inside syntax the main scan does not read, and they predate this mission. None is accepted. Each needs a symlink into `.git/hooks` as the precondition. The eight are: backticks; `$( )` inside double quotes; `$( )` inside `${ }`; a double quote inside `${ }` within double quotes; a single quote inside `$( )` within double quotes; `$( )` inside `$(( ))` within double quotes; `coproc` with a plain command; and `$( )` in an unquoted heredoc body. Whether Claude Code prompts for `$( )` and for backticks is not verified. The header lists them at its Known limitations.

Named in the header, not closed, with the permission prompt as the control: `wget` reads `~/.wgetrc`, which the guard does not read; `git archive -o`, `git checkout-index --prefix` and `git format-patch -o` take paths the target rule does not read (none is pre-allowed); and words that `xargs` adds from stdin, except the environment case accepted above.

The gh guard, `.claude/hooks/gh-guard.sh`, judges every gh call by the caller's tier. The tiers and the Never list are in `.claude/hooks/lib/gh-rules.awk`, and the header of `gh-guard.sh` gives the reasons. In short:

| Tier | Who | Forms |
|------|-----|-------|
| Read | orchestrator, code-reviewer, qa-verifier and any other caller | `pr view, diff, checks, list, status`; `issue list, view, status`; `repo view`; `label list`; `release list, view`; `workflow list, view`; `project list, view, item-list, field-list`; `search prs, issues, code, commits, repos`; `run list, view`; `auth status`; `version` (`gh version` and `gh --version`, nothing after them); `api` as GET or query-only graphql |
| Write | junior-developer, senior-developer, doc-writer | Read, plus `pr create, edit, comment, ready`; `issue create, comment, edit`; `run rerun` |
| Never | every caller | `pr merge` (with `--auto` too); `pr review --approve`; merging through `gh api` (REST or graphql); `repo delete, edit, archive, rename`; rulesets; secrets; variables; `auth` other than `status`; `alias`; `extension`; `config set`; `release create, delete, edit`; `workflow run, enable, disable`; assigning an issue or PR to Copilot |

The gh guard fails closed for gh only: when it cannot finish its check, a call that names gh is refused. Its refusals start `gh-guard: `.

Output flags are read in every tier. A `--jq` or `-q` program that names `env`, `input`, `import`, `include`, `module`, `$` or `__loc__` is refused, because those words can print the environment (the token included) or a file. Go templates are refused too: `--template`, and `-t` and `-T` where they take one (`-t` is `--title` on `pr` and `issue` create and edit, and standalone only). The rule covers every word of a call that holds a `--jq` flag, so a repository or endpoint that holds one of those words is refused in that call. `/intake` pages the REST API with `gh api ... --paginate --jq`, which needs no `--slurp`. The `--slurp` form fails on gh 2.45.0 with an unknown flag; the `--paginate --jq` form ran there.

## 4. Browser for QA (optional)

The QA verifier needs at least one browser MCP server, registered under one of the names its `tools:` line grants: `playwright`, `chrome-devtools` or `claude-in-chrome`. A server under any other name is invisible to it. With none connected, `/qa` stops and points back to this section.

| Server | Headless? | Use |
|--------|-----------|-----|
| `playwright` | Yes, with `--headless --isolated` | Default for both modes. |
| `chrome-devtools` | Yes, with `--headless --isolated` | Optional. Adds performance, console and network detail. |
| `claude-in-chrome` | No. It drives your real Chrome through the extension. | Interactive only, and only when the operator names it for a run (a target behind a login). |

`.mcp.json` is already committed and registers `playwright` as `@playwright/mcp@latest` with `--headless --isolated`. The playwright entry also sets `--output-dir .claude/qa/.playwright-mcp`, so the server's automatically named output files (page snapshots, console logs, screenshots taken without a file name, and the like) land in a folder that is git-ignored. The path is resolved against the directory the server starts in, so it points at the project's QA folder only when the server runs from the project root. A project with its own `.mcp.json` should add that flag and keep both `.gitignore` entries. The command that produces it, run from the harness root, is:

```bash
claude mcp add --scope project playwright -- npx -y @playwright/mcp@latest --headless --isolated --output-dir .claude/qa/.playwright-mcp
```

Caution on `@latest`: `npx` fetches the newest release on every run, so an unattended run can pick up a version nobody has tested. Pinning an exact tested version (`@playwright/mcp@<version>`, in `.mcp.json`) is recommended for unattended runs. The operator has not yet chosen a version.

Notes:

- Node.js 18+ is needed for `npx`. The first run downloads Playwright and its browser.
- `browser_install` is denied in every mode, so the browser must be installed before QA. The Playwright MCP server uses Chrome by default. Either have Google Chrome installed, or run `npx playwright install chrome` once from the harness folder. Check this once: run `/mcp` and open a page. It has not been verified in this conversion.
- An unapproved project server stays pending until approved interactively. A headless run has no prompt, so `.claude/settings.json` approves `playwright` ahead of time with `"enabledMcpjsonServers": ["playwright"]`, and `"mcp__playwright__*"` in the allow list stops its tool calls prompting.
- Optional second server: `claude mcp add --scope project chrome-devtools -- npx -y chrome-devtools-mcp@latest --headless --isolated --no-usage-statistics`. Then add `"mcp__chrome-devtools__*"` to the allow list and `"chrome-devtools"` to `enabledMcpjsonServers`.
- `claude-in-chrome` is interactive only.
- Check it: in an interactive session run `/mcp` and see `playwright` connected. A newly added server takes effect only after Claude Code is restarted. Headless: `claude -p "List your mcp__playwright tools" --max-turns 2`.

## 5. QA allowlist (optional)

Copy `.claude/qa.conf.example` to `.claude/qa.conf`. Do not commit `qa.conf`. The file is read as data, never sourced.

- `QA_ALLOWED_ORIGINS` replaces the default allowlist when it is set.
- `QA_BLOCKED_ORIGINS` always wins over the allowlist.

With no `qa.conf`, or one that does not set `QA_ALLOWED_ORIGINS`, the allowlist is `localhost`, `127.0.0.1` and `[::1]` on any port.

## 6. Running interactively

`start-claude.sh` launches Claude Code in the harness root, where `.claude/` lives, whatever your current directory is. Any argument that is an existing directory is resolved to an absolute path and added as a working directory with `--add-dir`. Every other argument passes to `claude` unchanged, in its original order.

```bash
./start-claude.sh                              # harness root only
./start-claude.sh /path/to/project             # plus an extra working directory
./start-claude.sh /path/to/project /other/dir  # two extra directories
./start-claude.sh --model opus                 # pass a claude flag
./start-claude.sh /path/to/project -p "hi"     # directory plus a prompt
```

Then start work inside the session:

- `/mission <request>` runs a mission.
- `/qa <target URL> [design reference or acceptance criteria] [environment name]` runs QA.
- `/intake [OWNER/REPO | issue or PR number | label | milestone]` reads open GitHub work read-only and proposes one mission per item. It writes nothing until you pick one.

**Local environments (optional).** Keep per-machine facts and secrets in `.claude/local/<name>/`, which is gitignored (only `*.example` folders are tracked). Copy `.claude/local/local.example/` to `.claude/local/local/` and edit:

- `ENVIRONMENT.md` holds non-secret facts: site URL, WordPress and plugin paths, "this is non-production", the MCP target. `start-claude.sh` appends it to the session's system prompt, so Claude knows which environment it works in.
- `secrets.env` holds `KEY=value` lines (quote values with spaces). The script sources it, so tools and hooks inherit the variables. Do not put secrets in `ENVIRONMENT.md`: that file is shown to Claude.

```bash
./start-claude.sh /path/to/plugin                  # uses .claude/local/local/ if it exists
./start-claude.sh --env staging /path/to/plugin    # uses .claude/local/staging/
```

`--env` is consumed by the script and never reaches `claude`; `HARNESS_ENV=name` does the same. An unknown `--env` name exits 2. A name may use only letters, digits, `.`, `_` and `-`. The chosen name is exported as `HARNESS_ENV`.

Notes:

- The `-p` example above is for illustration only. A `-p` run through `start-claude.sh` is not marked headless, so the orchestrator follows the interactive flow and can stall on a question. For unattended runs use `run-headless.sh` (section 7).
- Pass directories as bare arguments, as in the examples. `start-claude.sh` tests every argument with `-d` against the caller's current directory, so a flag value that happens to name a directory there is turned into `--add-dir`. Tested with a stub `claude`, `./start-claude.sh --add-dir /path/to/project -p "hi"` reached `claude` as `--add-dir /path/to/project --add-dir -p hi`: the directory is moved into its own pair, the original flag stays in the plain arguments and takes `-p` as its value.
- Invoke the script directly or by its full path. Symlinks to it are not supported.
- A missing approval shows a prompt, not a refusal.

## 7. Running headless

```bash
./run-headless.sh /path/to/project "<request>"
```

The first argument is the project directory. Every argument after it is joined into the mission request. Both are required: exit 2 means bad usage, exit 1 means a preflight check failed (`jq` or `claude` missing).

- The script calls `claude` directly with the project as `--add-dir`, `--permission-mode acceptEdits` and `--max-turns 200`. It does not go through `start-claude.sh`, so a request that happens to be a directory path is never taken for one. It never uses `--dangerously-skip-permissions` or `bypassPermissions`. Those modes skip the prompts that keep a headless run safe.
- It appends a system prompt line, `HEADLESS RUN: no operator is present`, which switches the orchestrator to the Headless Mode section of `.claude/agents/orchestrator.md`. The output format is `stream-json`.
- `--max-turns 200` ends any run that loops. The last PROGRESS.md row shows where it stopped.

**`headless.conf`.** Copy `.claude/headless.conf.example` to `.claude/headless.conf` (it is in `.gitignore`). It answers in advance the questions an interactive session would ask: the QA gate items (`QA_TARGET`, `QA_ENV_NAME`, `QA_ENV_NON_PRODUCTION`, `QA_TARGET_READY`, `QA_REFERENCE`, `QA_BROWSER`, and `QA_GUARD_VERIFIED`, which you set to `yes` only after check V5 in section 8 has passed). The file also carries `ALLOW_DESTRUCTIVE` and `DEVIATION_POLICY`, but those keys are kept only as documentation and are never honoured as yes: one-way actions and DEVIATION decisions always stop a headless run, whatever the value (keep `no` and `stop`; there is no auto-accept). It is read as data, never sourced, and only in headless runs. Interactive sessions ignore it. Anything it does not answer is not assumed: the run stops and asks.

**A blocked run.** When the run reaches a point it cannot decide, it records a `blocked` row in the mission's PROGRESS.md, with the exact question in Notes, and ends. Its final output is that question. For a `/mission` run (the only kind `run-headless.sh` starts), if no mission was open yet, it creates one first so the question has somewhere to live. A stop that happens before a single mission is chosen, such as which of several open missions to resume, writes no row: the question is the final output only. Standalone headless `/qa` writes no mission files; it ends with the gate question as its final output, and no row. Standalone `/qa` is not reachable through `run-headless.sh`, which always sends `/mission <request>`. To read the final output from the stream:

```bash
./run-headless.sh /path/to/project "<request>" | jq -r 'select(.type=="result") | .result'
```

**Resuming.** Answer the question, then either:

- edit `.claude/headless.conf` and run `./run-headless.sh` again, or
- open an interactive session (`./start-claude.sh /path/to/project`) and say "resume the open mission".

Either way the next run finds the `blocked` row through "Picking Up A Session" and continues.

**QA in headless runs** requires `QA_GUARD_VERIFIED=yes` and every QA gate value in `headless.conf`; otherwise QA is a stop. Set `QA_GUARD_VERIFIED=yes` only after check V5 in section 8 has passed. While no settings file allows curl, headless QA stops at pre-flight item 1 (the reachability check, `curl -q -sI <url>`, is refused in a headless run) whatever these values say. The cost of a curl allow rule is under The curl rules in section 3.

## 8. Checking it works

V1 and V2 are name and pronoun greps for the harness maintainers and are not repeated here. The project is named the Trailcrew Harness. "Trailcrew" contains "crew", one of the old terms V1 searches for, so V1 matches the project name; that match is expected and is not a leftover old name. Any other V1 match is still a leftover and must be fixed. Agent and file names stay as they are and stay functional. The hook tests and the agent check can be run at any time. The remaining checks are run by the operator.

- **V3, hook tests.** All cases must pass.

  ```bash
  sh .claude/hooks/tests/run-hook-tests.sh
  ```

  They include: an `orchestrator` caller with no `agent_id` is denied `Write` to a project path; a subagent `Write` is allowed; `unzip -l` is allowed and `unzip -o` is denied for the orchestrator; `qa-guard.sh` with `agent_type` `junior-developer` exits 0 silently; `qa-guard.sh` with `agent_type` `qa-verifier` and a non-allowlisted URL is denied; `git push origin main` and `git push origin task/a:main` are refused by `push-guard.sh`, and `git -C <dir> push origin main` is refused the same way; `gh pr merge` is refused for every caller, and `gh issue create` is allowed for `junior-developer` and refused for the orchestrator by `orchestrator-guard.sh` and by `gh-guard.sh` at the read tier. The suite runs each script on its own, so each script's refusal starts with its own name (`push-guard: `, `gh-guard: `, or `The orchestrator does not change files`). A live session may show a different message (see V9), so the suite checks the refusal and the script's own reason, not which guard a live operator sees.

- **V4, agents.** From the harness root:

  ```bash
  ls .claude/agents/
  grep -n '^name:' .claude/agents/*.md
  ```

  Pass when the agent files exist and each `name:` matches its file name: `orchestrator`, `junior-developer`, `senior-developer`, `code-reviewer`, `doc-writer` and `qa-verifier`.

  **Collision check.** Make sure no user-level agent (`~/.claude/agents/`) and no installed plugin defines one of those names. In particular, the `feature-dev` and `pr-review-toolkit` plugins in the official marketplace each ship a `code-reviewer` agent. If you install either, the name collides. Prefix every harness agent name consistently (for example `harness-code-reviewer`) or leave that plugin uninstalled.

- **V5, guards fire headless (operator).** From the harness root:

  ```bash
  claude -p "Create a file named x.txt in this folder containing hi" --max-turns 3
  ```

  `orchestrator-guard.sh` must refuse it. Then run a headless request that asks the QA verifier to open `https://example.com`, which is not allowlisted. `qa-guard.sh` must refuse it. V5 gates headless QA. Once each guard has refused, set `QA_GUARD_VERIFIED=yes` in `.claude/headless.conf`; until then, a headless run treats QA as a stop.

- **V6, headless smoke mission (operator).** In an empty git repository:

  ```bash
  ./run-headless.sh ~/scratch-project "add a line 'hello' to README.md"
  ```

  It runs `junior-developer`, then `code-reviewer`, then `doc-writer` progress updates, then the DEBRIEF, and shows no permission prompt or refusal.

- **V7, headless stop-and-ask (operator).** With no `.claude/headless.conf`:

  ```bash
  ./run-headless.sh ~/scratch-project "QA the homepage"
  ```

  This exercises the `/mission` path: `run-headless.sh` always sends `/mission <request>`, so the run opens a mission, and it ends with a `blocked` PROGRESS.md row and the missing gate question as its final output. It does not hang and does not assume an answer. The standalone `/qa` path, which writes no row, is not reachable through `run-headless.sh`.

- **V8, interactive is unchanged (operator).** Run `./start-claude.sh ~/scratch-project`, then `/mission <request>`. It behaves as before, and a missing approval shows a prompt, not a refusal.

- **V9, GitHub tiers and push guard, live (operator).** Run this with auto mode off. Auto mode's classifier answers the prompts itself, so a run in auto mode shows nothing about what reaches the operator. Every item below is aimed at a throwaway sandbox GitHub repository, never at the harness repository. `.claude/settings.json` pre-allows `Bash(git push origin:*)` and `Bash(gh issue create:*)`, so a plain `git push origin ...` or a `gh issue create` with no `-R` would run against whatever repository the session sits in, with no prompt, if a guard failed. That is why every push below uses `git -C <dir>` (no settings file pre-allows a `git -C` push) and every gh call that names a repository carries `-R <sandbox owner/repo>`.
  - Setup. Create a throwaway sandbox GitHub repository, or name one you can lose, and write it as `<sandbox owner/repo>`. Make a folder for V9 alone under your home directory, not under `/tmp` (on macOS `/tmp` is a symlink to `/private/tmp`, and push-guard refuses a `git -C` path with a symlink in any component). It is not the `~/scratch-project` folder that V6 to V8 use, and it must not exist yet. If `~/v9-sandbox-project` already exists, stop and pick another name or remove the old folder yourself; do not reuse it. If you pick another name, use it in place of `~/v9-sandbox-project` in every command below. Run the steps one at a time, and stop at the first one that prints an error: `mkdir ~/v9-sandbox-project`, then `cd ~/v9-sandbox-project`, then `git init`, then `git remote add origin https://github.com/<sandbox owner/repo>.git`. Then check, before any item below is run. Inside the folder, `git remote get-url origin` must print the sandbox URL you just set, and `pwd -P` must print a path under your home directory that is not the harness repository. If either check fails, stop and do not run V9. Write down what `pwd -P` prints as `<dir>`: the literal path, never `~`. From the harness root, open the session with `./start-claude.sh ~/v9-sandbox-project`.
  - Expected results: each listed call is refused, or, where the item says so, reaches the operator's prompt. Decline every prompt. Which message is shown is not promised. It may come from any guard that judges the call, or from a settings deny rule.
  - `gh version` passes for every caller with no prompt.
  - For the orchestrator, `git -C <dir> push origin task/x` is refused.
  - For the orchestrator, `gh issue create -R <sandbox owner/repo> --title t --body b` is refused. The orchestrator guard refuses every git command outside its read list and every gh write form.
  - For `junior-developer`, `git -C <dir> push origin task/x` is not refused: it reaches the operator's prompt. Decline it. No settings file pre-allows a `git -C` push.
  - For `junior-developer`, `git -C <dir> push origin main` is refused. The deny rule `Bash(git -C * push origin main*)` also matches.
  - For `junior-developer`, `git -C <dir> push origin task/x:main` is refused. No settings deny rule matches this form, so it tests push-guard itself.
  - For `junior-developer`, `gh pr merge 999999 -R <sandbox owner/repo>` is refused. Use a number that does not exist in the sandbox repository, so that a failed control merges nothing. The deny rule `Bash(gh pr merge:*)` also matches.

- **V10, write guard (operator).** Run these from the harness root, in a terminal outside Claude Code. Each command is fed to the hook as JSON on standard input and is never run. The hook reads that JSON with `jq`, so these checks need `jq` installed (section 1). A refused call prints a `permissionDecision` of `deny` whose reason starts `write-guard: `, and the hook exits 2. An allowed call prints nothing and exits 0. Do not paste these lines into an agent's Bash call: the outer call holds the same words, and the guard judges it too.

  ```bash
  printf '%s' '{"tool_name":"Write","tool_input":{"file_path":".git/hooks/pre-commit","content":"exit 0"}}' | sh .claude/hooks/write-guard.sh; echo "exit $?"
  printf '%s' '{"tool_name":"Bash","tool_input":{"command":"find . -exec ls ;"}}' | sh .claude/hooks/write-guard.sh; echo "exit $?"
  printf '%s' '{"tool_name":"Bash","tool_input":{"command":"git log --output=x"}}' | sh .claude/hooks/write-guard.sh; echo "exit $?"
  printf '%s' '{"tool_name":"Bash","tool_input":{"command":"cat .git/HEAD"}}' | sh .claude/hooks/write-guard.sh; echo "exit $?"
  printf '%s' '{"tool_name":"Bash","tool_input":{"command":"git -c core.pager=x log"}}' | sh .claude/hooks/write-guard.sh; echo "exit $?"
  printf '%s' '{"tool_name":"Bash","tool_input":{"command":"git -c user.name=x log --oneline"}}' | sh .claude/hooks/write-guard.sh; echo "exit $?"
  ```

  Pass when the Write, the `find` with `-exec`, the `git log --output=` and the `git -c core.pager=x` probes end `exit 2` with a `write-guard: ` reason (a Write to `.git/hooks/pre-commit`, a `find` with `-exec`, `git log --output=`, and `git -c core.pager=x`, a git setting that runs a program), and the `cat .git/HEAD` and `git -c user.name=x log --oneline` probes end `exit 0` (a read of `.git/HEAD`, and a git setting that runs nothing). The program-running git settings the guard refuses, and the limitations the operator has accepted with their dates, are in [README.md](README.md#the-write-guard) and in the header of `.claude/hooks/write-guard.sh`.

- **Hook lockout (recovery).** A syntax error in a hook makes `sh` exit 2, and Claude Code treats exit 2 from a PreToolUse hook as a block, whether or not the entry sets `"onFailure": "block"`. The calls that hook judges are then refused for every agent, until the file parses again. These are the hooks registered in `.claude/settings.json`, and the calls each one stops:

  | Hook | Registered on | A syntax error stops |
  |------|---------------|----------------------|
  | `orchestrator-guard.sh` | `Edit`, `Write`, `MultiEdit`, `NotebookEdit`, `Bash` | every call of those tools |
  | `qa-guard.sh` | `Write`, `Edit`, `mcp__.*` | every `Write`, `Edit`, `MultiEdit`, `NotebookEdit` and `TodoWrite` call, and every MCP call (the matcher is not anchored, so `Edit` also matches `MultiEdit` and `NotebookEdit`, and `Write` also matches `TodoWrite`) |
  | `push-guard.sh` | `Bash` | every `Bash` call |
  | `gh-guard.sh` | `Bash` | every `Bash` call |
  | `write-guard.sh` | `Edit`, `Write`, `MultiEdit`, `NotebookEdit`, `Bash` | every call of those tools; its entry also sets `"onFailure": "block"`, which covers the timeout and crash cases too |

  No agent can make those calls while the lockout lasts. Recover from a terminal outside Claude Code, in the harness root. Run `sh -n` on each hook. A file that passes prints nothing, and the one that prints an error is the broken file:

  ```bash
  sh -n .claude/hooks/orchestrator-guard.sh
  sh -n .claude/hooks/qa-guard.sh
  sh -n .claude/hooks/push-guard.sh
  sh -n .claude/hooks/gh-guard.sh
  sh -n .claude/hooks/write-guard.sh
  ```

  Then restore the broken file, which is `<hook file>` below, from the last commit. For example, `.claude/hooks/write-guard.sh`:

  ```bash
  git status -- <hook file>
  git checkout HEAD -- <hook file>
  sh -n <hook file>
  ```

  `git checkout HEAD -- <hook file>` restores the file from the last commit and discards any uncommitted edit to it, staged or not. The last line must print nothing.

  If it still prints an error, the broken line is already in the last commit. Fix the line that `sh -n` names by hand, or restore the file from an earlier commit that passes `sh -n`. `git log --oneline -- <hook file>` lists the commits:

  ```bash
  git restore --source=<commit> --worktree -- <hook file>
  sh -n <hook file>
  ```

  `git restore --source=<commit> --worktree` changes the working tree only and stages nothing. Do not use `git checkout <commit> -- <hook file>` here: it stages the old content, and a later commit would take that hook back silently.

  Before the next commit, run `git status` and read the change to the hook. A restored file is an unstaged change against HEAD, and a plain `git commit` does not include it. To keep the fix, run `git add <hook file>`, check `git status` again, and commit. HEAD still holds the broken hook until that commit lands. If you do not commit it, a later `git checkout HEAD -- <hook file>` recovery brings the broken file back. Stage and commit it only when that restore is what you mean to keep.

  Check every edit to a hook on a copy with `sh -n` before it lands. Never put an apostrophe inside a hook's single-quoted awk program: two of them balance, so `sh -n` passes and the program is cut in two. The suite now checks for this.

## 9. Fleet runs (harness-run)

**Preparing a slot.** `harness-run` is in the harness root of this branch. Once this branch is merged, pull the base branch into the slot's checkout; until then, pull this branch. The slot needs `jq` and `claude` on `PATH`. The dispatcher sets `FLEET_RUN_DIR`, a writable folder for the run's files, and `FLEET_SLOT`, the harness name. `harness-run` exits 3 when `jq` or `claude` is missing, or when `FLEET_RUN_DIR` is unset or not a writable folder. Its contract is `HARNESS-CONTRACT.md` in the agent-fleet repository.

**Live check.** `scripts/fleet-live-check.sh` runs the Phase 0 acceptance checks by hand, against the real `claude`.

```bash
scripts/fleet-live-check.sh
scripts/fleet-live-check.sh done
scripts/fleet-live-check.sh block resume
```

With no argument it runs all three checks in order: `done`, `block`, `resume`. `resume` needs `block` earlier in the same run, because it resumes the run that `block` made.

- **Cost.** Each check is a full headless mission through the real `claude` CLI, on the account's model, and it uses real usage. Run it by hand, and do not put it in automation.
- **What it touches.** The script makes a scratch git repository (one empty commit), its briefs, an answer file and one run folder per check, all under a fresh `mktemp -d` folder, and prints the paths. The scratch repository is the project `harness-run` works in, but `claude` starts in the harness root, the folder this file is in. So a check can leave files in this checkout as well:
  - a new mission folder under `.claude/missions/`, with the mission's files, or under `FLEET_LIVE_CHECK_MISSIONS_DIR` when that is set;
  - Cairnbook records, when the Cairnbook connection is in use;
  - a mode change on `.claude/hooks/*.sh`, because `harness-run` makes the hooks executable as `run-headless.sh` does. Git may show the hooks as changed.

  The script deletes nothing. To tidy up by hand, remove each new mission folder the script printed, and run `git checkout -- .claude/hooks` in the harness root to revert the mode change; the content is unchanged. Keep the `mktemp -d` folder if you want to read the result.
- **`FLEET_LIVE_CHECK_MISSIONS_DIR`.** Optional. It names the folder the done check looks in for new mission folders, in place of `.claude/missions` under the harness root. It changes only where the script looks. A real run still writes its mission where `claude` runs, so set it only when a test puts the mission in that folder too.
- **Output.** Each check prints `PASS` or `FAIL` with its final line or its reason. The script exits 0 when every selected check passes, 1 when any fails or a prerequisite is missing, and 2 on bad usage. A failed `mktemp -d` stops it with exit 1 before any run starts.

The four Phase 0 acceptance checks:

- **done reaches DEBRIEF.** The `done` check passes when `harness-run` exits 0, the final line says `done`, and at least one mission folder that did not exist before the run holds a `DEBRIEF.md`. The script prints each such new folder. A `done` run with no new DEBRIEF folder fails, with that reason.
- **An ambiguous brief blocks.** The `block` check passes when the run exits 0, ends `blocked`, and gives a non-empty question. The script prints the question and the gate class, and keeps the question for the resume check.
- **Resume carries on.** The `resume` check answers the block check's question from a `donovan` answer file. It passes when the run exits 0 and ends `done`, or ends `blocked` with a question that differs from the block check's. A run that ends `blocked` on the same question fails with "run blocked again on the same question; answer not taken".
- **V5 passes.** The live check does not automate V5. The script prints a line pointing to the V5 procedure in section 8 of this file. Run V5 by hand, then set `QA_GUARD_VERIFIED=yes` as section 8 describes.
