#!/bin/sh
#
# write-guard.sh
#
# Refuses the ways an agent can plant code that git or the shell then runs outside every other guard. The
# pre-allowed git commands run repository hooks (git commit runs pre-commit, git switch and git checkout run
# post-checkout, git merge and git pull run post-merge, git push runs pre-push), so a hook planted in a repository
# runs with no prompt. Four holes are closed here, all as refusals:
#   1. A write into a git directory or a git config file: any Edit, Write, MultiEdit or NotebookEdit on a path with a
#      .git component (.git/hooks/*, .git/config, anything inside it), or on a git config file outside a repository (a
#      last component of .gitconfig, a path ending in git/config such as ~/.config/git/config and
#      $XDG_CONFIG_HOME/git/config, or ending in etc/gitconfig), and any Bash command that writes to such a path,
#      makes a hard link or symlink to one, or writes to an existing hard link of .git/config, a hook or a global
#      git config file.
#   2. Setting core.hooksPath in a command: any git config or git -c that names hooksPath, in any letter case, and
#      any command that holds hooksPath and writes a file (a redirect or a write-capable command). Other routes to the
#      same setting are named under Known limitations.
#   3. Two actions that write or run things through a command the permission rules allow: find with -exec,
#      -execdir, -ok, -okdir, -delete, -fprint, -fprint0, -fprintf or -fls, and git with --output (git log, git diff
#      and git show write the diff to a file).
#   4. Program-running git configuration, refused by key name and variable name (added 2026-12-17, on the operator's
#      decision of that date). git runs a program for core.pager, core.fsmonitor, core.sshCommand, diff.external, a
#      textconv or filter driver and many other settings, and reads another config file for include.path, so a setting
#      made on the command line, in git config or in the environment makes a pre-allowed git command (git log, git diff,
#      git add, git commit, git status, git checkout, git push) run a program outside every other guard. The guard
#      refuses setting those keys through git -c, --config-env, git config and git clone --config, assigning those
#      variables, and git init and git clone with --template. The lists, the forms that pass and the routes it does not
#      close are below (rule 4 under What it refuses, and Known limitations).
#
# PreToolUse, registered in .claude/settings.json on Edit|Write|MultiEdit|NotebookEdit|Bash, as its own entry. It
# applies to every caller, the orchestrator and every specialist alike. It does not read agent_type or agent_id:
# the operator chose "every caller", and a guard that trusts the caller's name can be talked round.
#
# What it refuses, by tool:
#   File tools (Edit, Write, MultiEdit, NotebookEdit). The path comes from tool_input.file_path, and from
#     tool_input.notebook_path when present. A relative path is read against the .cwd of the hook input (the
#     directory the hook runs in, $PWD, when .cwd is absent). The path is judged three ways, and refused when any
#     shows a component equal to .git, in any letter case: lexically with . and .. resolved; physically, by
#     following every symlink that exists (the deepest existing ancestor with cd -P, and a symlink in the last
#     component with readlink, also when it points at a file that does not exist yet); and the lexical result
#     physically. So /p/src/../.git/hooks/x, a relative ../.git/x, ./link/pre-commit where link is a symlink to
#     .git/hooks, and a dangling symlink whose target sits in .git are all refused. A path that merely names
#     .github, .gitignore or foo.git is not a .git component and passes. A path that goes into .git and comes out
#     again (/p/.git/../src/a.js) resolves to /p/src/a.js and passes.
#   Bash. The command is read the way gh-guard.sh reads one (see Design). It is refused when:
#     - a write-capable command has a target with a .git component. The write-capable commands are cp, mv, ln,
#       link, rename, install, tee, touch, mkdir, mkfifo, mknod, chmod, chown, chgrp, dd, rsync, scp, curl, wget,
#       tar, unzip, cpio, patch, truncate and sftp. For cp, mv, install, rsync and scp the target is the last non-option word,
#       and the word after -t or in --target-directory= (for cp, mv and install also a target attached to a short
#       option, -t.git/hooks, and one inside a cluster, -rt.git/hooks); for every other one, any word counts, as
#       does the text after an = (dd of=.git/x) and a path attached to a short option (curl -o.git/config, curl
#       -sIo.git/config). Three commands write a file only through an option, and are read for that option alone:
#       sort (-o FILE, -oFILE, -uo FILE, --output FILE, --output=FILE and its abbreviations), tree (-o FILE, -oFILE)
#       and uniq (its second non-option word is the output file). tree and uniq are pre-allowed in
#       .claude/settings.json (Bash(tree:*), Bash(uniq:*)); sort is not, and neither are rg and curl: the operator
#       removed their allow rules on 2026-12-19 (step 4.15, commit 67c2255; review 4.19 S-1 corrected the step, which
#       an earlier version of this header gave as 4.18). Any redirect (> >> >| &> <> n>,
#       and the zsh clobber forms >! >>! >>| &>! &>>!) whose target has a .git component is refused too, whatever
#       command it is on (echo x > .git/hooks/pre-push). A redirect to /dev/null, /dev/stderr, /dev/stdout or
#       /dev/tty, and a descriptor copy such as 2>&1, is not a write.
#     - a command makes a link to, or moves, a source in a .git directory or a git config file. A hard link or a
#       symlink is a second name for the file that names no .git: cp -rl .git gl, then cp myconf gl/config, rewrites
#       .git/config, and so does cp -s "$PWD"/.git/config cfg; cp myconf cfg. So the sources (every non-option word
#       but the target, and the last word too when -t names the target) are judged as targets are, lexically and
#       through the symlink and hard-link checks below, for: cp with -l, -s, --link or --symbolic-link (also in a
#       cluster such as -rl, -al or -rlt, and abbreviated); install -l (BSD install); rsync --link-dest DIR (DIR
#       is the source); and mv, always, since a move out of .git changes it and can carry a hard link out. ln, link
#       and rename judge every word. cpio -l and --link are refused outright, since cpio reads the names it links
#       from stdin. A plain copy (cp .git/HEAD x, cp -r .git backup, rsync -a .git/ backup/) reads and passes.
#     - a write target or a link or move source is the same file (test -ef: same device and inode) as .git/config,
#       a hook in .git/hooks, ~/.gitconfig, $XDG_CONFIG_HOME/git/config (or ~/.config/git/config) or
#       /etc/gitconfig: a hard link that already exists. The repository compared is the nearest one above the path
#       and the nearest one above .cwd. This applies to the file tools too.
#     - a relative target or source after a cd or pushd resolves into .git, or is such a hard link, when read in
#       the directory the cd moved into: each cd directory is read against .cwd and against the cd before it, so
#       cd src && cp x ../hl-config and cd src; cd ../link; cp x pre-commit are judged where they write.
#     - the working directory (.cwd) is inside a .git directory, or the command does cd or pushd into one, and the
#       command then writes anything: a write-capable command, a redirect other than the ones above, a runner,
#       or a git command that writes a named path. A relative target in a .git directory names no .git, so the
#       directory is judged instead. A cd behind a wrapper is read as a cd: command cd, builtin cd and time cd move
#       the shell, and a cd after any other wrapper word in the list below is read the same way (it runs an external
#       cd that moves nothing, so this over-refuses), as is a cd among the plain words of eval (eval cd link). zsh
#       chdir is the same builtin as cd and is read as a cd everywhere in this file that a cd is read (chdir
#       .git/hooks, command chdir link, the tilde, HOME/PWD and cdable_vars rules); "cd" in the text below covers
#       chdir. A cd inside a runner's quoted code (sh -c '...', eval '...') is not read; see Known limitations. The Bash tool keeps its working directory between calls, so a cd .git/hooks in
#       one call makes the next call's cp x pre-commit the thing refused.
#     - a write-capable command's target resolves, through an existing symlink, into a .git directory (the
#       physical check above, run on every target and redirect target the scanner collects, whether or not the
#       command names .git). This holds for commands the scanner could not read in full too: a heredoc, a comment,
#       a substitution or a subshell in a command that names no .git is read tolerantly (see Design), and every
#       redirect target in its text is checked. In that tolerant read a # starts a comment only at the start of a
#       word, an expansion it cannot read is taken whole up to its closing brace, so the # in ${#x} is not a
#       comment and does not hide the rest of the command, and a backslash is removed where the shell removes it, so
#       cp x lin\k/pre-commit is judged as link/pre-commit, cp x hl-confi\g as hl-config, and \cd link and
#       \builtin cd link as cds.
#     - an allowed command is given an option that runs a program or reads a config file the hook cannot see: rg
#       --pre, --pre-glob and --hostname-bin (and RIPGREP_CONFIG_PATH in the command); sort --compress-program and
#       its abbreviations; curl -K and --config; git with --receive-pack, --upload-pack or --exec, with or without =.
#       rg and sort with an expansion, or a glob that starts with *, ? or [, among their words before -- (it may be or
#       match --pre=sh), except as the value of rg -e, --regexp, -f, --file, -g, --glob or sort -k, --key, -t,
#       --field-separator, -o, --output, -S, --buffer-size, -T, --temporary-directory (step 4.13, review 4.12 W-B).
#       These word rules read the words the scanner gives them, as they are written. Two cases used to get past them, and
#       both are CLOSED by mission 2026-12-22-brace-command-break (Known limitations): a word after an unquoted { or } that
#       the scanner took for the end of the command (rg x ./evil.sh ./{} --pre=sh, curl -q -sI -H x{} -Kcfg; step 1, The
#       brace command break), and a glob or an expansion that the shell turns into one of these options (rg x -*, rg x
#       --p*, sort -S 1 --comp* big, rg -e $p . with p='x --pre=sh', curl -q -sI -* with a file named -Kcfg; step 3,
#       Options made by a glob or an expansion): a word of such a command that the shell can turn into an option, or into
#       several words, is refused before --, with the over-refusals the entry names. In the git program options that follow,
#       the same holds for git grep -O, and for no other git option (see the entry for what stays open).
#       In the subcommands that take one of them (push, send-pack, fetch-pack, fetch, pull, clone, ls-remote, archive
#       and rebase, from the git 2.43 documentation and source), in any other subcommand the guard does not list, in an
#       alias, and where it cannot name the subcommand (an expansion, or a global option it does not read, before it),
#       every abbreviation of three characters or more is refused as well (--r, --rec, --u, --upl, --e, --ex, --exe;
#       git rebase --ex CMD, git push --rec X). In the subcommands listed in GITFULL (add, commit, branch, status,
#       checkout, switch, restore, reset, grep, log, diff, show, tag, merge, mv, rm, stash, blame, describe, rev-parse,
#       ls-files, cat-file, shortlog, reflog, cherry-pick, revert, config, init, clean), which take none of the three,
#       only the full name is refused, so git add --u, git commit --e, git branch --u, git status --u, git checkout
#       --rec and git grep --rec pass (step 4.9, review 4.8 W-1). A short -u is --upload-pack on git clone, and is
#       refused there in every short spelling (-u CMD, -uCMD, -qu CMD; a u after -o, -b, -c or -j is their value, not
#       -u); it is refused the same way on git ls-remote (which has no -u in git 2.43; read so to fail closed) and on
#       any subcommand in neither list (an alias may be clone). It is read in the words after the global options the
#       guard reads (-C DIR, -c NAME=VALUE, -cNAME=VALUE, --git-dir and the others), so git -cuser.name=u my-alias x
#       passes and git -cuser.name=u my-alias -u x is refused. git push -u, git add -u, git stash -u and git fetch -u
#       (--update-head-ok) pass. git grep -O[CMD] and --open-files-in-pager[=CMD] run CMD (or the pager) through a
#       shell with the matching files: refused on git grep and on any subcommand in neither list, in every spelling (-O,
#       -Oless, -nO in a bundle, but not an O that is the value of -e, -f, -A, -B, -C or -m; --open-files-in-pager and
#       its abbreviations down to --op), in the words after the global options (step 4.11, review 4.10 W-2). git grep
#       -O takes its value attached only, so in git grep -O less the word less is a pattern; the -O is still refused.
#       git grep -o and git grep -n x pass. git rebase -x CMD passes (the short form is not read; see Known limitations,
#       Programs run by an option of an unlisted command). curl is also refused unless -q (or --disable) is its first argument, because curl reads ~/.curlrc
#       first and that file can set an output file; the refusal says to write curl -q -sI ... (the settings allow
#       rules for curl -q -sI and curl -q -I were removed by the operator on 2026-12-19, so every curl call prompts).
#     - a git command names hooksPath: any git word equal to config, -c (or -cNAME=VALUE), or --config-env, in a
#       command that also holds hookspath or core.hooks in any letter case. This covers git config core.hooksPath
#       x, git config --get core.hooksPath, git -c core.hooksPath=x commit, git -C d config --global core.hookspath
#       x and --config-env=core.hooksPath=VAR. A command that holds hookspath and writes a file (a redirect or a
#       write-capable command) is refused as well, whatever its command word: printf '[core]\n hooksPath=x' > f. So
#       is a command that holds hookspath and a GIT_CONFIG_ variable name (GIT_CONFIG_PARAMETERS="'core.hookspath'
#       ='x'", GIT_CONFIG_KEY_0=core.hooksPath). A git config key built from an expansion (git config core.$k x,
#       git -c "$k=x" ...) is refused, since it can be hooksPath.
#     - a git command defines an alias: git -c alias.NAME=..., git -calias.NAME=..., --config-env=alias.NAME=VAR,
#       or git config (not a read: a read flag counts before the first operand only, see the next item) with a key that
#       starts alias, so git config alias.x VALUE --get is refused. An alias can run a program or add
#       --output to a command the permission rules allow. A command that holds alias. and a GIT_CONFIG_ variable
#       name is refused too.
#     - a git command sets a program-running config key (rule 4). The key is read in any letter case in its section and
#       variable name (a subsection is any text) from git -c NAME=VALUE (also -cNAME=VALUE, and -c inside a cluster such
#       as -qc), --config-env=NAME=VAR and --config-env NAME=VAR, git clone --config NAME=VALUE and --config=NAME=VALUE
#       (and the abbreviations of --config down to --c), and from the words of git config in any form that is not a read,
#       whatever the scope (--global, --system, --local, --worktree, --file F, -f F) and whatever the form (a plain
#       git config KEY VALUE, --add, --replace-all, set). The keys: core.pager, core.editor, core.fsmonitor,
#       core.sshCommand, core.askPass, core.gitProxy, core.alternateRefsCommand, pager.NAME, diff.external,
#       diff.NAME.textconv, diff.NAME.command, sequence.editor, interactive.diffFilter, filter.NAME.clean, .smudge and
#       .process, merge.NAME.driver, include.path, includeIf.CONDITION.path, init.templateDir, credential.helper,
#       credential.NAME.helper, gpg.program, gpg.NAME.program, gpg.NAME.defaultKeyCommand, uploadpack.packObjectsHook,
#       imap.tunnel, web.browser, help.browser, instaweb.httpd, difftool.NAME.cmd and .path, mergetool.NAME.cmd and
#       .path, guitool.NAME.cmd, trailer.NAME.cmd and .command, browser.NAME.cmd and .path, man.NAME.cmd and .path,
#       submodule.NAME.update, remote.NAME.uploadpack, .receivepack and .vcs, tar.NAME.command, sendemail.smtpServer,
#       .toCmd, .ccCmd, .sendmailCmd and .headerCmd (with or without an identity before them), and protocol.allow and
#       protocol.NAME.allow (whatever the value: protocol.ext.allow=always turns on the ext:: transport, which runs a
#       program named in a remote URL). The value is not read: git -c core.pager=cat is
#       refused as git -c core.pager=less is (git --no-pager passes). A key given to -c, --config-env or --config that holds
#       an expansion or a glob (git -c "core.$k=x") is refused, since it could be one of these; so is an expansion or
#       glob in a git config word that is neither the first operand (the hooksPath rule judges that one) nor the last (a
#       value may hold an expansion: git config user.name "$N" passes). git config --edit, -e and the edit subcommand are
#       refused (an editor can write any key), and so is git config --rename-section and rename-section (it turns a key
#       that runs nothing into one that does). These pass: git config --get, --get-all, --get-regexp, --get-urlmatch,
#       --list, -l, get and list (get and list as the first word after config and the scope flags), the removals --unset,
#       --unset-all, --remove-section, unset and remove-section, git -c with any other key, and git config with a key that
#       runs nothing (user.name, safe.directory; alias.* has its own rule above). git config with no read flag and a single
#       key (git config core.pager) is refused as well: it is a read to git, and to the guard a set form with no value.
#       A read flag counts only where git reads it as an option: legacy git config stops reading options at its first
#       operand, so a flag after the key is a value or a value pattern, and git config --global core.fsmonitor /tmp/x
#       --get, git config alias.x VALUE --list and git config core.pager x --unset are sets and are refused (review 2.1
#       C-1). The words before the first operand are read as options; --file F, -f F, --blob B, --type T, --default D,
#       --comment C and --value V take the next word as their argument, so F is not the first operand; -- ends the options,
#       so a flag after it counts for nothing; an expansion or glob where the first operand would be ends the options (the
#       command is a set). Before the first operand only an allowlist of option words is accepted: the read flags in their
#       full spelling, --global, --system, --local, --worktree, --file, -f, --blob, --type, --default, --comment, --value,
#       --fixed-value, --show-origin, --show-scope, --null, -z, --name-only, --includes, --bool, --int, --bool-or-int,
#       --path and --expiry-date. Any other option word there ends the read and the command is judged as a set: every
#       --no-* (also --no-includes, an over-refusal kept on purpose), an abbreviation (--no-get-r, --get-r), a cluster
#       (-lz), and an unknown option (--file=F, --blob=B, --type=T, --default=D, --comment=C and --value=V pass). The reason is that git before 2.46 declares its actions (--get, --list,
#       --unset and the rest) with OPT_BIT, so a negation clears the action again: git config --get --no-get
#       core.fsmonitor /tmp/x sets core.fsmonitor (review 2.2 CR-1). Two different read flags before the first operand
#       (--get --list; -l and --list count as one) also end the read, since the guard does not rely on git rejecting the
#       mix. All of this fails closed: where the guard is unsure, the command is read as a set and judged by its keys.
#     - a command assigns one of GIT_EXTERNAL_DIFF, GIT_SSH_COMMAND, GIT_SSH, GIT_PAGER, PAGER, GIT_EDITOR, EDITOR, VISUAL,
#       GIT_SEQUENCE_EDITOR, GIT_CONFIG_GLOBAL, GIT_CONFIG_SYSTEM, GIT_CONFIG, GIT_CONFIG_PARAMETERS, GIT_CONFIG_COUNT,
#       GIT_CONFIG_KEY_n, GIT_CONFIG_VALUE_n, GIT_TEMPLATE_DIR, GIT_ASKPASS, SSH_ASKPASS, GIT_PROXY_COMMAND, GIT_EXEC_PATH
#       (and its command-line twin, git --exec-path=DIR, refused in any word of a git command; bare git --exec-path only
#       prints the path and exits in git 2.43, and git --exec-path DIR is the same print, so both pass; step 4.11),
#       GIT_ALLOW_PROTOCOL (ext:: is a transport that runs a program), LESSOPEN or LESSCLOSE (less runs them as git pager;
#       names are case sensitive, as in the shell): as a VAR=value or VAR+=value prefix of any command or
#       standing alone, as a word after env (also in an env -S string, which is decoded and read as a command of its own),
#       and as an operand of export, declare, typeset, readonly or local. An element assignment, NAME[SUBSCRIPT]=value
#       (zsh EDITOR[1,-1]=x, bash EDITOR[0]=x), is refused whatever the value, as a prefix, standing alone or after
#       export and the like (review 2.1 W-5). GIT_PAGER and PAGER set to nothing or to exactly
#       cat pass (GIT_PAGER=, GIT_PAGER='', PAGER=cat, PAGER="cat"); PAGER+=cat does not. unset NAME and env -u NAME pass,
#       since they assign nothing. Other variables, and a name that merely starts with one (EDITORX=1), pass.
#     - git init or git clone is given --template, --template=DIR or an abbreviation git accepts (three characters or
#       more, --tem, --t): hooks and config are copied from the template into the new repository. git init and git clone
#       without it pass.
#     - a git command that writes a path it is given (init, clone, checkout-index, archive, format-patch, bundle,
#       worktree, submodule, apply, am), or git config that is not a read (a read flag before its first operand, as
#       above), names a .git component in any argument.
#     - find has any of the actions above, as a word, whatever the path or the other words: the command word is find,
#       directly or through a path that ends /find (/usr/bin/find, ./find). find is refused too when any of its words
#       holds an expansion or a glob (a=-delete; find . $a, find . $(echo -delete), find "$d" -name x, find . -name *.md
#       unquoted), since the word may become an action, and when it is run through xargs (echo -delete | xargs find
#       /tmp), since xargs adds words from stdin (step 4.1 of mission 2026-12-17-git-config-exec-routes-2). parallel adds
#       words from stdin the same way, so a parallel command (also after a wrapper) with find in any word after it, as a
#       word, after a slash or inside a quoted word, is refused (ls | parallel find ., parallel /usr/bin/find ::: .;
#       review 4.4 W-4). Both rules match the literal word find, so an expansion or a glob that could become the command
#       word after xargs or parallel is refused too (F=find; ls | xargs $F ., ls | parallel $F .; step 4.9, review 4.8
#       W-3; step 4.11, review 4.10 W-1). The search for that command word ends only at a bare name on the XSAFE list
#       (grep, egrep, fgrep, echo, cat, head, tail, wc, ls, cp, mv, rm, gzip and the other compressors, touch, mkdir,
#       rmdir, chmod, chown, stat, file, du, basename, dirname, realpath, readlink, printf, uniq, cut, tr, diff, cmp and
#       the checksum tools: commands that run nothing from their words), and only where a command word must stand: the
#       first literal word after xargs or parallel, or the first after a bare wrapper name (env, nice, timeout, stdbuf
#       and the others in the wrapper list), each after its options and their values. The rule, which an operand
#       cannot fool: every other literal word (an unlisted command, a wrapper the guard does not list, a path such as
#       /tmp/x/cat, or a wrapper operand such as the 5 of timeout 5) ends the places where a command word must stand,
#       so after it no word ends the search, whatever its name (step 4.13, review 4.12 W-A and S-E). So xargs flock
#       /tmp/file $F ., xargs flock cat $F ., xargs chroot /srv/cat $F ., xargs setarch ls $F ., xargs timeout 5 cat
#       $F . and xargs /tmp/x/cat $F . are refused, where step 4.11 stopped at the operand or path because its base name
#       was on the list. An option word is always read as an option, never as the value of the one before it. A
#       literal word right after it counts as its value and never ends the search, unless the option carries its value
#       or takes none. For xargs and parallel the guard reads their short letters from a table: for xargs the GNU
#       findutils letters (flags -0 -p -r -t -x -o, an optional value written with -e, -i and -l, and a value, attached
#       or the next word, for -a -d -E -I -L -n -P -s: -I@, -0I@, -d, and -n1 carry it), for parallel the letters of
#       the GNU parallel manual (flags -0 -g -k -m -p -q -r -t -u -v -x -X; -e, -i and -l optional; a value for -a -C -d
#       -E -I -j -J -L -n -N -P -s -S), checked by reading and not against the parallel source. A bare -e, -i or -l of
#       parallel (no value written with the letter) is refused when a word follows it before the command: parallel -e x,
#       parallel -i echo {} ::: a, parallel -kl gzip ::: a (review 4.14 W-1, step 3 of mission 2026-12-22-brace-command-
#       break). The manual writes -e[eof-str] and -l[recsize] attached but -i [replace-str] with a space, and parallel
#       reads its options with Perl Getopt::Long, which may take the next word as the optional value (read so, and NOT
#       tested: parallel is not installed; the manual was read at manpages.debian.org on 2026-12-22 and says nothing on
#       it). Then x is an end-of-file string and not the command, parallel has no command word, and it runs its input
#       lines as shell commands (cat cmds | parallel -e x), which the guard read as a command x and passed. The value
#       written with the letter (-eEOF, -i{}, -l1) passes. xargs is unchanged: its -e, -i and -l take their optional value
#       attached only (glibc getopt, by reading), so the next word is the command. A long
#       option written with = carries its value, the named flags (--null, --no-run-if-empty, --verbose, --interactive,
#       --exit, --open-tty, --show-limits, and the optional --eof, --replace and --max-lines of xargs; --null,
#       --keep-order, --group, --ungroup, --line-buffer, --verbose, --quote, --no-run-if-empty, --dry-run, --tag,
#       --progress, --eta, --bar, --xargs and --interactive of parallel) take none, and every other letter or long option
#       takes the next word, which fails closed (step 4.13, review 4.12 W-C). A wrapper option keeps the step 4.11
#       reading: it takes the next word unless it holds an = or is one letter and digits. Within the search, a word that
#       holds $ or a backtick, even quoted, is refused (xargs env -S '${F} .'). After the command word, words are its
#       arguments and pass (ls | xargs grep "$pat", ls | xargs -0 grep "$pat"); an argument of a command that has its own
#       option rule is read by that rule, so find . -name x | xargs -I@ cp @ "$dst" is refused since step 3 (cp "$dst" can
#       be an option; see Options made by a glob or an expansion). The words after a {} (xargs -I{} $F {} ., parallel
#       echo {} "$f" ::: a) reach these rules: since step 1
#       of mission 2026-12-22-brace-command-break the scanner no longer reads an unquoted { or } that touches a word
#       character as the end of the command, so both are refused here ($F and "$f" are expansions after the command
#       word; see Known limitations, The brace command break, closed).
#       rg and sort run a program through an option (rg --pre and --hostname-bin, sort --compress-program),
#       and xargs and parallel add words from stdin, so a file named --pre=sh is an option to them: rg or sort (or a
#       path ending /rg or /sort) in the search is refused unless a -- follows it (ls | xargs rg -n x -- passes; step
#       4.13, review 4.12 W-B), and a -- at the end protects nothing when an input line takes the place of a word
#       before it: with xargs -I STR (or -i, --replace) or the {} of parallel, a word before the -- that starts with the
#       replace string, or starts with - and holds it, is refused (ls | xargs -I@ rg @ x --, ls | parallel rg {} x --;
#       review 4.14 W-2, step 3 of mission 2026-12-22-brace-command-break), since the line can be --pre=sh. The value of
#       an option that takes one (rg -e @) is skipped, and a replace string after the -- is an operand (ls | xargs -I@
#       rg -- @ x passes). parallel runs its command line through a shell, which expands what the outer shell left
#       quoted, so every word of parallel before the first :::, ::::, :::+ or ::::+ is read whole and refused when it
#       holds an expansion, a glob, a quote, a backslash, $, a backtick, ~ or a brace group with a comma (ls | parallel
#       '$F . $A', parallel 'fi\nd' ., parallel gzip "$f"); the values after ::: are quoted by parallel and not read.
#       That command line is runner code: this check narrows what reaches the shell parallel starts, and does not close
#       it (see Known limitations, Runner code given inline). parallel with no literal command word runs its input lines
#       as shell commands and is refused: cat cmds | parallel, parallel < cmds, parallel ::: a, parallel :::: f,
#       parallel -a f. A find action
#       word as an argument of any other command is refused unless that command word is, as written, one of grep, egrep,
#       fgrep, rg, echo, cat, head, tail, wc and ls (the FRSAFE list, commands that run nothing from their words; "as
#       written" means the bare name in lower case with no path, so GREP -- -ok, ./grep . -delete and /usr/bin/grep -- -ok
#       are refused; findreach below reads the text lower-cased, so it treats GREP as grep, and scan then refuses it): a
#       wrapper the guard does not list (fakeroot find . -delete, prlimit, setpriv, zsh repeat 1 find . -delete), a find
#       under another name (gfind, zsh =find) or a command that runs a program from its words (git bisect run find .
#       -delete) may run find with it, and the guard cannot tell which (review 4 W-2; an allowlist, so a name nobody
#       listed fails closed). So grep -n -- -ok file, rg -- -exec x and echo -delete pass, and a quoted action inside a
#       longer word (git commit -m 'remove find -delete') is not an action word and passes.
#       The trigger (see Design) reads the command in full, and so refuses a runner in it and the syntax it does not read,
#       when a find action word is in the text, unless findreach shows the action cannot reach find: the raw text holds
#       no quote, backslash, backtick, ( or ) and no ${ (a substitution in any form, which scan does not read as commands,
#       and quoting, which would make its word reading differ from the shell), and every simple command, cut at ; | &
#       and newline, has a FRSAFE command word with no path and no VAR=value prefix (compared after lower-casing). A redirect before the command
#       word does not hide it: the operator and its target are skipped (>/dev/null find . -delete is read as find), and a
#       redirect it cannot read plainly keeps the trigger. Step 3 of this mission had narrowed the trigger to command
#       words that are find, a runner or an expansion, and cut the text at < and >, so echo `>/dev/null find . -delete`
#       and echo "$(>/dev/null find . -delete)" passed (review 4 C-1); both are refused again. What this costs, kept on
#       purpose: a find action word in a command that also holds a substitution, a comment after a quote, a heredoc or a
#       backslash is refused for its syntax again (grep -n -- -ok $(pwd)/f, echo -delete $(date), as before step 3);
#       grep -n -- -ok file # note and cat <<EOF | grep -- -fprint0 still pass. On the
#       fail-closed path (awk missing or failing, jq missing, a command over 32768 bytes) this is NOT narrowed: the raw
#       text test cannot read which word is the command word, so any find action word still refuses there (raw_risky;
#       grep -n -- -ok file is refused when awk cannot run), which is the safe side. Wrapped spellings are
#       seen: every word after env, command, xargs, nohup, nice, time, exec, builtin, setsid, stdbuf, ionice,
#       timeout, sudo, doas and busybox is judged as a command word, so env find . -delete, command find . -exec x
#       and xargs find -fprint f are refused, and command cd .git, builtin cd link and time cd .git/hooks are read as
#       cds. The plain words after eval are read the same way (eval cd link, eval cp x link/pre-commit), since eval
#       runs them in this shell; a quoted eval string is one word and is not read. -exec, -execdir, -ok and -okdir run a program with the files found
#       as its arguments: find . -exec git ... is refused for being a find -exec, and the git is never reached.
#       The string after env -S, env -iS or env --split-string (the split string env turns into a command) is read
#       as a command of its own, with every rule here.
#     - git has --output, --output=..., or an abbreviation of it that git accepts (--out, --outp, --outpu), in any
#       git command and any global option, so git -C d log --output=x, env git diff --output x, command git show
#       --output=x and xargs git log --output=x are refused. git log, git diff and git show without --output pass.
#     - a command that holds .git, hooksPath, a find action that findreach cannot rule out (the find bullet above) or
#       --output, and also a runner (see below).
#   What passes with no refusal, on purpose: find without those actions and with no expansion or glob, grep and rg with a
#   find action word as the pattern (grep -n -- -ok file, rg -- -exec x), echo -delete, git log and git diff without --output,
#   cat .git/HEAD, ls .git/hooks, git config --get of any key other than hooksPath, grep -r x .git, sort .git/x,
#   and a commit message or a gh pr body that mentions .git/hooks as quoted text, or a key or variable of rule 4 as
#   quoted text (git commit -m 'mentions core.pager and EDITOR=vim'). Rule 4 reads: git config --get, --list and the
#   other reads of any key, git --no-pager, git -c with a key that runs nothing, GIT_PAGER=cat, PAGER= and PAGER=cat,
#   unset EDITOR, env -u EDITOR, and git init and git clone without --template.
#
# Design: a small syntax, read exactly. This copies gh-guard.sh's approach, not its code (gh-guard.sh holds its
# scanner inside the file, so there is nothing to load). A reader of shell that is not the shell can be made to
# disagree with it, so the scanner does not model here-documents, comments, substitutions or braces. It does two
# things instead:
#   1. Trigger. A command that holds none of the following is read only for its write targets (below). The trigger
#      reads text as the shell does before it forms words: a backslash-newline pair is deleted, $ before a quote
#      is dropped, quotes and backslashes are removed, case is folded. A command triggers when it has: a .git path
#      component (also one attached to a short option, -o.git/x); hookspath or core.hooks; core. followed by an
#      expansion; a git config or -c key that starts with an expansion; a find action as a word (also one next to a backtick, a
#      newline or a redirect) unless findreach shows it cannot reach find (see the find bullet above); --output or an
#      abbreviation of it (--out, --outp, --outpu) as a word or before an = (other words that start --out, such as
#      --outDir and --outfile, are not git options and do not trigger); a request for a git directory (--git-dir, --git-path, --git-common-dir, --absolute-git-dir, $GIT_DIR,
#      $GIT_COMMON_DIR, as in cp x $(git rev-parse --git-path hooks)/y); ANSI-C quoting with a backslash; a brace
#      expansion ({ then , or .. then }, ignoring nesting, in unquoted text only); or a glob that could match the
#      name .git (a component that starts with . or [ and matches, for example .g*, .[g]it, .gi?, -o.g*). A group
#      that follows a word character, a zsh glob group such as .g(i)t or a bash extglob such as .g@(i)t, +( ), ?( ),
#      *( ) and !( ), is read as any text; an unclosed group counts as a match. A glob that starts with * or ? does
#      not match .git in a default shell (no dotglob) and is not read. A path that names a git config file
#      (.gitconfig, git/config, etc/gitconfig) triggers too. The string after env -S is decoded as env decodes it
#      (\_ is a blank, \t \n \" \\ \$ \# and so on) and its trigger is worked out on the decoded text.
#      Bracket expressions are matched by hand, never compiled into a regular expression, so no command text can
#      make the scanner itself fail (an inverted range such as .[z-a] simply matches nothing).
#   2. Subset. A triggered command must be written in the same small syntax gh-guard.sh reads: words;
#      single-quoted text; double-quoted text with no backslash, backtick or $ except $name, $1, the one-character
#      parameters and ${name}; the separators ; & | && || and newline; reserved words; VAR=value prefixes; and the
#      redirections n> n>> n< n<> n>| n>&m n<&m &> &>>. A here-document or here-string, a # outside quotes, a
#      backslash outside single quotes, a backtick, $( ), $[ ], ${...} other than ${name}, ( ), { }, an array
#      subscript before = and a quote left open are refused. The refusal says what passes: text in single quotes with
#      no backslash, a message or body in a file (git commit -F <file>, gh --body-file), or the write run as its own
#      plain command. A brace expansion is looked for in unquoted text only, so an awk program in single quotes
#      that holds braces and a comma does not trigger. What this costs: a command that names .git (or has a brace
#      expansion) and also uses a heredoc, comment, substitution, subshell or brace is refused. A command that
#      triggers on nothing is not refused for its syntax. It is still scanned, tolerantly: ( ) read as
#      separators, { and } read as the shell reads them (a whole word in command position is the group keyword and
#      separates, as ; does; a brace that touches a word character is a character of its word, so x{}, -I{} and
#      ./{} stay inside their words; a lone brace among the arguments is read both ways, as a character and as a
#      separator, and the command is judged on both), a # at the start of a word as a comment (as in the shell), a backslash as the shell reads it (an
#      unquoted one is removed and the next character taken literally, a backslash and a newline are removed
#      together, and inside double quotes one is removed before $ ` " and \), an expansion it cannot read as a plain
#      $. Every
#      redirect target found by that scan, and by a second pass that ignores quoting altogether, is checked for a
#      symlink into .git, so cat > link/pre-commit <<'EOF', echo x > link/pre-commit # note, echo "$(date)" >
#      link/pre-commit and cd link && (cp x pre-commit) are judged like their plain forms.
# Inside the subset the scanner cuts the command into simple commands at ; & | and newline, reads the command word
# as the shell does (quoted, a path ending in /name), and judges the words.
#
# Runners. A command word that can start another program from its arguments (sh, bash, zsh, dash, ksh, eval,
# source, ., python, python3, perl, ruby, php, lua, node, deno, bun, awk, gawk, mawk, nawk, sed, gsed, tclsh,
# osascript, ssh, docker, make, npm, npx, yarn, pnpm, trap, at, tmux, screen, systemd-run, unshare, nsenter,
# taskset, vim, vi, nvim, less, man, fish, rbash, csh, tcsh, expect, bwrap, nix-shell, su, runuser, chroot, flock,
# watch, strace, script, parallel and coproc) is refused when the same command holds .git, hooksPath, a find
# action that findreach cannot rule out (a runner is not a FRSAFE command word, so grep -n -- -ok f | sed -n 1p is
# refused, and grep -n -- -ok f alone is not) or --output, since what it runs cannot be read. sed and awk are on the list because sed -i, sed w and
# awk's > write files; so sed -n 1p .git/HEAD is refused (cat, head or grep reads the same file). xargs is a
# wrapper, not a runner, but a write-capable command reached through xargs in a command that names .git is refused,
# because the paths it will write arrive on stdin and cannot be read. The runner rule covers only the command words in
# that list, as command words (or after a wrapper). A git subcommand that runs code from its words is not read as a
# runner; which spellings pass: git rebase -x CODE (git rebase --exec CODE is refused by the --exec word rule above),
# git bisect run CMD, git difftool -x CMD and git filter-branch with a filter, and git submodule foreach CMD when no word
# of it is a .git path. git submodule foreach cp x .git/hooks/pre-commit, unquoted, is refused by the rule for git
# subcommands that write a path (submodule is one of them, and .git/hooks/pre-commit is a word of its own); quoted code
# holding .git is one word that is not a .git path, so git submodule foreach 'cp x .git/hooks/pre-commit' passes. So
# git rebase -x QUOTED-CODE HEAD~1 and git submodule foreach QUOTED-CODE, holding cp x .git/hooks/pre-commit, trigger
# on .git and then pass (see Known limitations, Programs run by an option of an unlisted command).
#
# Failing closed. A write-capable command, a redirect or a git command that the scanner cannot read in a triggered
# command is refused with the reason. A write-capable command that has an expansion or a glob as a word, in a
# command that names .git, is refused: the word may expand to a .git path. The scanner must finish: it prints a
# final OK line, and a run that prints no OK line (a crash, an awk that read the program differently, an empty
# output) is a failure, never a pass. The command reaches awk on stdin, not in the environment, so a command over the
# environment's size limit cannot make it fail. When jq is missing, when the input is not a JSON object, or when awk
# is missing or fails while reading a Bash command, the check cannot finish. The call is then refused with exit 2 when:
#   - the raw text holds a .git component (also one attached to a short option), hookspath or core.hooks in any
#     letter case, the name of a git config file outside a repository (.gitconfig, git/config or /gitconfig, also
#     with the JSON escape \/ for the slash, so a Write to ~/.gitconfig or ~/.config/git/config is refused), a find
#     action as a word (any find action word, in any position: the narrowing of the find bullet above needs the scanner
#     to say which word is the command word, so it is not done here), a word starting --out, or a JSON unicode escape of a printable ASCII character (backslash u
#     00, then 2 to 7, then a hex digit); or
#   - it is a Bash command (without jq: any input that names Bash) and could name .git by any spelling the scanner
#     reads: it holds a quote, a backslash, $, a backtick, a glob character (* ? [), a brace, or a > (a redirect), or
#     a write-capable word (cp, mv, tee, sort, uniq, tree, env, git config and the others in the list above), or xargs
#     or parallel, which add words from stdin; or
#   - it is a Bash command that could carry a route of rule 4 (raw_gitprog, added in review 2.1, C-2): the text holds,
#     as a plain substring, one of the variables of rule 4 followed by = or += (EDITOR=, PAGER=cat too, GIT_CONFIG_KEY_0=;
#     the same names the scanner refuses, anywhere in the text, after export, declare, env and the like), or holds git as
#     a substring and also a word that is -c or starts with -c, a short-option cluster with a c in it (-qc), --c, --co,
#     --con, anything starting --conf (--config, --config-env), --t, --te, anything starting --tem (--template), or the
#     word config. This is a word test, not a reading of the syntax, so it over-refuses: any command over 32768 bytes
#     that holds git and (say) find -exec, git log --stat -c, or git config --get is refused, and so is PAGER=cat. A
#     plain command with none of these passes (git log --oneline padded to 200 KB). The same test runs when awk is
#     missing or fails, and, with the JSON text read after the command key, when jq is missing; or
#   - the working directory is inside a .git directory (known when jq works and awk fails).
# Any other call passes with a note on stderr. This is the gh-guard.sh and push-guard.sh behaviour, and it
# over-refuses: without jq a Write whose content mentions --output or .git/hooks is refused too, and a Bash command
# with a quote is refused. The fix is to install jq and awk. An empty input exits 0 with nothing written.
#
# A refusal prints a permissionDecision "deny" object on stdout, the same reason on stderr, and exits 2, the shape
# the other guards use. Every reason, the fail-closed ones too, starts with "write-guard: ", added once in deny().
#
# Bounds. Command text must not be able to run the guard past its time limit, because a hook that times out is not a
# refusal unless the settings entry says "onFailure": "block" (Claude Code reads that key from v2.1.295; with an
# older Claude Code a timeout lets the call through, so the minimum version is v2.1.295). The entry carries it. The
# work is also bounded: a command over 32768 bytes is not scanned (it takes the fail-closed path, which refuses it when
# it could name .git, hooksPath or a protected target, or could carry a route of rule 4 (see above), and lets plain text
# through); the glob matcher walks the pattern
# once (no backtracking); a glob component over 200 characters, or a word of over 40 components, reads as matching;
# and a command with over 4000 words, 2000 simple commands, 300 glob words, 1000 quoted parts, 500 or 1500 redirects,
# 40 write targets, 40 link or move sources, 32 cd targets, a wrapped command (env, xargs, sudo and the other
# wrappers) of over 500 words, or more than 64 checks of relative paths in cd directories is refused, with a reason
# that says to run smaller commands. A path the shell resolves (a target, a source, a cd directory, a file-tool path)
# that is over 4096 bytes or 128 components is refused before it is walked, so the walk is bounded too. A path
# through more than 8 symlinks reads as inside .git, and a command whose paths go through more than 128 symlinks in all
# is refused with a reason that says to run smaller commands. The path checks run in the shell itself, so the
# processes they start are only cd -P for each directory resolved and readlink for each symlink followed: with the
# caps above (40 targets, 40 sources, 32 cd targets, 64 cd checks) and the 128-hop budget, one command starts a
# few hundred processes at most. The suite runs worst-case inputs under a timeout, among them 40 targets through
# an 8-hop symlink chain and a cd into that chain followed by 31 relative targets.
#
# Awk. The scanner uses only POSIX awk and runs with LC_ALL=C. The suite runs a block of cases (the refusals and
# passes for each rule, among them the cdable_vars cases of step 2.11 (option clusters with digits, set -A and +A, chdir
# read as cd), the KSH_ARRAYS cases for set -A and the find-narrowing cases, and the timed worst-case inputs; step 3 of
# mission 2026-12-17-git-config-exec-routes-2 moved the step 2.11 cases into that block, where review 2.12 found them
# missing) under gawk 5.2.1, mawk and busybox awk, and under the
# one-true-awk (BWK awk, original-awk 2023-11-27, named by WG_ORIGINAL_AWK) when it is installed: the block says
# "skip" for an awk that is not there, and original-awk was not installed when rule 4 was added (2026-12-17) or when its
# review was answered, so that block has not run under it for rule 4. The suite runs the WHOLE suite when an awk is put
# first on PATH (see tests/run-hook-tests.sh). A different awk that reads the program differently is caught by the
# OK-line rule.
#
# Known limitations (a guard against accidental and casual planting, not a sandbox):
#   - Text scanning. A path or command word assembled by the shell with no .git text in the command, such as
#     .g$(echo it) or ${a}${b} built from earlier variables, is not recognised. Closing that needs a different kind
#     of control (a wrapper in PATH, or a read-only mount of .git), not a better scanner. In particular, in a command
#     that does not trigger, an expansion in a write target is not read: cp myconf .gi$(printf t)/config passes.
#     Accepted by the operator (2026-12-15) as a known limitation.
#   - Runner code given inline. The text a runner is handed to run (sh -c '...', bash -c "...", eval '...', python
#     -c '...', and the like) is not read when the command names none of the triggers: a write through a symlink or
#     hard link inside it (sh -c 'cp x link/pre-commit'), and a cd inside it (sh -c 'cd link; cp x pre-commit',
#     eval 'cd link'; cp x pre-commit), are not seen. eval with plain words (eval cd link) is read for its cd. With a
#     trigger in the command the runner is refused. Rule 4 is in the same position: a program-running key or variable
#     is not a trigger, so sh -c 'git config core.pager x' and sh -c 'EDITOR=vim git commit' are not seen (the
#     runner is not refused either, as it is for hooksPath). Accepted by the operator (2026-12-15). The control for this gap
#     is the permission prompt: no runner or wrapper is pre-allowed (the allow list in .claude/settings.json names
#     none of them on 2026-12-15), so the operator sees each such command before it runs. A settings allow rule for any runner or wrapper (sh, bash, eval, python, env, xargs, timeout and the
#     others in the Runners and wrapper lists) would let such a command run unseen, and so reopens this gap; such a
#     rule needs the same decision again. Two spellings fall under this entry and are named here (step 4.13, review
#     4.12 S-C and S-D), as found by reading: code handed to a runner through xargs, with the xargs replace string
#     inside it (ls | xargs -I{} sh -c 'find {}' runs find with each input line, -delete included, as shell words;
#     the find rules do not see find inside the quoted code, and sh is a runner, so find through xargs is not refused
#     in every spelling), and the command line of parallel, which parallel hands to a shell: the guard refuses the
#     shell characters it can see in it (see the find bullet), which narrows the gap and does not close it.
#     parallel 'echo fixnd . -dxelete | tr -d x | sh' ::: a is refused for its quotes only because the guard reads
#     every quote there; the GNU parallel replacement strings that run Perl ({= =}) and --rpl, which defines one, run
#     code the guard does not read, and so do the options parallel reads from its own files (~/.parallel/config, a
#     profile named by -J), as the A program run from disk entry says.
#   - The brace command break. CLOSED by mission 2026-12-22-brace-command-break, step 1. History, kept so the record
#     is whole (it answers review 6.2 S-3). It predates mission 2026-12-17-git-config-exec-routes-2 and was found there
#     by probe (steps 4.13 and 4.14, review 4.14 C-1). In a command that names none of the triggers, the scanner read
#     an unquoted { or } as a command break (the tolerant read in scan), so every word after it was read as part of a
#     new simple command, while the shell reads a brace inside a word ({}, -I{}, x{}) as a plain character, so to the
#     shell those words still belonged to the first command. Every rule that reads the words of a command, and that no
#     trigger ties down, missed them: the option rules of rg, sort and curl (rg x ./evil.sh ./{} --pre=sh, curl -q
#     -sI -H x{} -Kcfg); the git program options (git fetch origin {} --upload-pack=x, and git push origin {}
#     --receive-pack=x, where push-guard.sh was the control); the write targets and sources of cp and mv, which are
#     pre-allowed, so no prompt guarded them (cp pre-commit {} hooklink/ and mv in the same spelling: the guard took
#     {} as nothing and judged pre-commit as the target, so hooklink/, a symlink into .git/hooks, was never sent to
#     the symlink check); the write targets of uniq and tree, pre-allowed too (review 4.16 CR-1: uniq x{}
#     hooklink/pre-commit, tree -P x{} -o hooklink/pre-commit); and the xargs and parallel rules (F=find; xargs -I{} $F {} .,
#     parallel echo {} "$f" ::: a). Operator decisions on it, in order: 2026-12-18 14:13 UTC, to carry it to a later
#     mission, which rested on the premise that the gap was guarded by the permission prompt (it was not, for the
#     pre-allowed cp, mv, uniq, tree and git push); 2026-12-18 15:09 UTC, "Remove allow rules" (rg, sort and curl);
#     the edit that removed them, 2026-12-19 (step 4.15, commit 67c2255); and 2026-12-21 06:31 UTC, "Accept, fix
#     later" for the cp, mv, uniq and tree routes (review 4.16 CR-1). This mission is the fix.
#     What the scanner does now (bracecut and bracecut1 in the scanner): an unquoted { or } that is a whole word in
#     command position (the start of a command, or after ; & && || | a newline or a ( ), or after then, do, else, if,
#     elif, while, until, !, time, coproc, a VAR=value prefix or function NAME) is the group keyword and still cuts the
#     command, so { cp x hooklink/y; } is judged as before. A brace that touches a word character ({}, -I{}, x{},
#     ./{}, {a,b}) is a character of its word, and the words after it are words of the same command. A lone { or } among
#     the arguments (cp a { b) is a plain word in bash and a keyword or the end of a group in zsh (zsh takes } as the
#     end of a group with no ; before it, and { as the body of if cmd { body } and repeat 3 { body }; this was read
#     from memory, and zsh was not installed to test it), so it is read both ways: once as a character and once as a
#     cut, and the command is refused when either reading is. That reading doubles the words of such a command, which
#     counts toward the 4000-word and 2000-command bounds, and it over-refuses nothing the cut alone did not (the cut
#     is the earlier reading). A brace that is the first character of a word ({cp) is a character of that word, as in
#     bash and zsh, so {cp x y; } runs no cp; the guard no longer cuts there. What still holds: a trigger in the text
#     (a .git path, hooksPath, a find action word, --output and the rest) makes the command read in full, and there a
#     brace is syntax the guard does not read, so the command is refused. An unquoted brace expansion is a trigger
#     too and is refused in every command; see Brace expansion below.
#   - A symlink into .git/hooks as the precondition of the cp, mv, uniq and tree routes (the routes of review 4.16
#     CR-1 and CR-2; review 4.19 W-1, S-3). Every route to a write through a link needs the link to exist (hooklink
#     in the examples). What controls that, as read in the hooks and settings on 2026-12-21 (review 4.16 W-3): the
#     plain ways to make that link are refused or prompt. ln and link judge every word and refuse one with a .git
#     component, and are not pre-allowed (Bash(ln *.git/*) is also on the deny list), so a spelling the guard cannot
#     read still meets the prompt; cp -s and cp -l judge their sources and refuse one in .git; and the plain write
#     through the link (cp pre-commit hooklink/) is refused by the symlink check. Three routes bring such a link in
#     with no prompt (review 4.19 W-1; an earlier version of this entry called the third one the remaining route, and
#     it was not the only one): (1) a tracked symlink that arrives through a pre-allowed git command: git switch, git
#     checkout and git pull (and git merge, git restore and git stash, also pre-allowed) write the files a commit
#     holds, and nothing in .claude/hooks reads what a commit holds, so nothing in the hooks stops a branch that
#     tracks hooklink as a symlink to .git/hooks (unconfirmed: that git itself checks such a symlink out as a symlink
#     into .git was not tested); (2) text scanning with an unread expansion, where cp -s and cp -l judge only a literal
#     .git (see the Text scanning entry and the Symlinks and hard links made in the same command entry); and (3)
#     copies that keep a link (cp -a, cp -P, cp -r copy a symlink as a symlink; see the Symlinks and hard links made
#     in the same command entry). The precondition still matters for the glob route below (review 4.16 CR-2), which
#     the brace fix does not close.
#   - Options made by a glob or an expansion. CLOSED by step 3 of mission 2026-12-22-brace-command-break, for the
#     commands named below (review 4.14 C-2, review 4.16 CR-2). The option rules read the words as written, so a glob
#     or an expansion that the shell turns into an option was not read: rg x -* and rg x --p* (a file named --pre=sh),
#     sort -S 1 --comp* big, rg -e $p . with p='x --pre=sh' (the unquoted $p splits into two words), curl -q -sI -*
#     with a file named -Kcfg, and, for the pre-allowed cp and mv (so no prompt), cp pre-commit -* with a planted file
#     named -thooklink, which expands to cp pre-commit -thooklink and copies into the link. Operator decision of
#     2026-12-22 14:28 UTC: fail closed. The rule (optscan, optword): for cp mv install rsync scp ln curl wget tar
#     unzip cpio patch uniq tree sort rg, and for git grep and the git subcommands in neither the git list nor the
#     read-only list, a word before a literal -- is refused when the shell can turn it into a word that starts with -
#     or into several words:
#       - an unquoted $ or backtick anywhere in the word (cp x dir/$f, cp $f dir/, rg -e $p .): the result is split;
#       - a glob that starts the word, or follows a leading - (cp pre-commit *, cp pre-commit -*, rg x --p*, curl -q -sI
#         -*): it can match a file named like an option;
#       - an unquoted brace group with something in it at the start of a word or after its - (cp pre-commit -{t}link x):
#         zsh with BRACE_CCL on reads {t} as the character t, so this is an option there (bash leaves it as it is);
#       - and, for a word that is not the value of an option, a double-quoted expansion that starts it ("$f", "${x}") or
#         that follows a leading - ("-$x").
#     What passes: every word after --, a word that starts with ./ or / or a letter and holds a glob (cp ./*.md dir/, cp
#     src/*.md dir/), a quoted expansion inside a word ("dir/$f"), and the value of an option that takes one (cp -t "$d"
#     x, rg -e "$pat" f, sort -k "$k" f, sort -o "$out" f: the letters are in SHORTVAL and LONGVAL in BEGIN). The
#     over-refusals, named and pinned in the suite: cp *.md dir/, cp $f dir/, cp "$f" dir/, mv "$f" "$d", cp x dir/$f,
#     rsync -a "$s" d/, install -m 755 "$f" d/, uniq x $f, git grep $p, and xargs -I@ cp @ "$dst" (the quoted "$dst" can
#     be an option); write cp -- "$f" dir/ or cp ./"$f" dir/ instead. The words rg "$pat" f and sort "$f" were refused
#     already (step 4.13, review 4.14 W-4) and stay refused: the operator accepted that over-refusal on 2026-12-22
#     14:28 UTC. The tilde and =cmd: ~, ~+, ~- and =cmd expand to an absolute path and cannot start with -, except
#     with a HOME set to a - value in the same command, which the HOME and tilde rule refuses; $'-t' holds a $ and is
#     refused. Not on the list, because every word is judged as a write target as written: link rename tee touch
#     mkdir mkfifo mknod chmod chown chgrp dd truncate sftp (they have no option that moves a write).
#     NOT closed, and what it runs with:
#       - a glob or an expansion that is itself a write target, handled by the next entry;
#       - git options from a glob or an expansion in the git subcommands the guard lists as safe (git log $x with
#         x=--output=FILE, git diff, git show, git push origin $x; probed in step 3: all pass). git log, diff and show
#         are pre-allowed, so git log $x runs with NO prompt, given a file path to write (a symlink into .git/hooks, the
#         precondition above, or any other file the guard protects by name only); git push origin:* is pre-allowed too,
#         and push-guard.sh is the control for it. No operator decision is on record for this route.
#     The brace-expansion part of this gap is closed by refusal as well: an unquoted brace expansion (a { followed,
#     before a }, by a , or ..) is a trigger, the command is read in full, and the brace is refused as syntax the guard
#     does not read, in every command, because the trigger is global (cp {-t,link} pre-commit, cp pre-commit link{/,},
#     echo {a,b}). Operator decision of 2026-12-22 14:28 UTC: fail closed. The over-refusal is named: cp file{,.bak},
#     mkdir -p src/{a,b} and echo {a,b} are refused although they write nothing the guard cares about. A narrower sound
#     rule exists (refuse a brace expansion only in a command whose words the guard reads for targets or options); it
#     is NOT implemented, and is proposed to the operator.
#   - Globs and expansions in write targets. NOT closed by step 3 (it handles options, not targets), and no operator
#     decision is on record for it. A glob or an expansion that is itself the target of a write is judged as written:
#     cp -- pre-commit * and cp pre-commit ./h* write wherever the glob matches, and when it matches a symlink into
#     .git/hooks the write goes through it (probed in step 3: both pass). cp, mv, uniq and tree are pre-allowed in
#     .claude/settings.json, so this runs with NO prompt, given the symlink precondition above (a link into .git/hooks
#     must already exist; the entry on that precondition names the three routes that bring one in with no prompt).
#     Without -- the same word is refused by the options rule (cp pre-commit *), so the open spelling is the one that
#     passes: after --, or starting with ./ or a path.
#   - Words added from stdin through xargs, for a command that writes (review 4.14 W-3, found by probe in step 4.13).
#     xargs adds the lines of its input as words, and the guard does not see them: cat list | xargs cp evil, with
#     .git/hooks/pre-commit in list, copies into .git/hooks, and cat list | xargs uniq writes its second input word.
#     The same holds for mv and the other write-capable commands run through xargs. NOT closed. xargs is not
#     pre-allowed, so the permission prompt is the control.
#   - git grep -O from a glob or an expansion (review 4.14 W-3, found by reading in step 4.13). CLOSED by step 3 of
#     mission 2026-12-22-brace-command-break: git grep "$p" and git grep x * are refused before -- by the rule of
#     Options made by a glob or an expansion (git grep -e "$p" x passes: -e takes its value).
#   - A program run from disk (a script, a make target, a package script) is not read. A script that writes a hook
#     is not seen. make and the interpreters in the runner list are refused only when the command names a risk.
#   - Bash targets are judged for write-capable commands in the list above, for sort, uniq and tree as described,
#     and for redirects. A program outside the list that writes to its argument (a compiler with -o, an archiver
#     not listed, git itself through a subcommand not in the git list) is judged only by the .git text it carries,
#     which is refused only for the listed command words and runners. The other commands that were pre-allowed were
#     checked for a way to write a file: ls, cat, head, tail, wc, grep, rg, diff, stat, date, pwd, which, cut and jq
#     have none; file -C -m X writes X.mgc (a file that git does not run); find, sort, uniq and tree are covered
#     above. (rg and sort are not pre-allowed since 2026-12-19.) The options that make an allowed command run a
#     program or read a config file are refused by word, as written (see Options made by a glob or an expansion,
#     CLOSED by step 3 of mission 2026-12-22-brace-command-break; a brace no longer hides the words after it, see The
#     brace command break, CLOSED) (rg
#     --pre, --pre-glob, --hostname-bin and RIPGREP_CONFIG_PATH; sort --compress-program; curl -K, --config and a
#     missing -q; git --receive-pack, --upload-pack and --exec in any git subcommand, git rebase --exec included, their
#     abbreviations outside the GITFULL subcommands, and git clone -u; the short git rebase -x is not read). The git program settings reached through -c, git
#     config or the environment (core.pager, core.editor, core.sshCommand, diff.external, GIT_EXTERNAL_DIFF,
#     GIT_SSH_COMMAND, GIT_EDITOR, GIT_PAGER and the others) are refused by rule 4, with the limits named in the
#     Program-running git configuration bullet below; the shell's own config for the allowed commands is not read.
#   - Abbreviations. A long option the guard reads is read for every abbreviation of three characters or more (--o for
#     --output, --t for --target-directory). An abbreviation that is ambiguous for the command is read as well, which
#     over-refuses and never under-refuses. One exception, named: git --receive-pack, --upload-pack and --exec are read
#     by abbreviation only outside the GITFULL subcommands (see the git bullet above), since those subcommands take
#     none of the three and their own options share the prefixes (git add --u is --update).
#   - Symlinks and hard links made in the same command. The physical and hard-link checks look at the file system
#     when the hook runs, so a link that does not exist yet is not seen by them. A link made and then written through
#     in one command (ln -s .git/hooks h; echo x > h/pre-commit, cp -rl .git gl; cp myconf gl/config, cp -s
#     "$PWD"/.git/config cfg; cp myconf cfg) is refused because the command that makes the link is refused: ln, link
#     and rename judge every word, cp -l, cp -s, install -l, rsync --link-dest and mv judge their sources lexically
#     and through existing symlinks and hard links, and cpio -l is refused. What stays open: a link made by a program
#     the guard does not read (a script, an interpreter run from a file, an archive extracted with tar, unzip or
#     cpio whose members are links, a compiler or other unlisted writer), and a copy that keeps an existing link as
#     a link (cp -a, cp -P, cp -r and rsync -l copy a symlink as a symlink) when the copy is written through in the
#     same command. A link made in one command is seen by the next command's check once it exists. When the scanner
#     itself fails, targets are not read at all: the call is refused if it holds a redirect or a write-capable word,
#     whatever it points at.
#   - Hard links that already exist. A write target, a link or move source, and a file-tool path are compared (test
#     -ef) with .git/config and each file in .git/hooks of the nearest repository above the path and above .cwd, and
#     with ~/.gitconfig, $XDG_CONFIG_HOME/git/config (or ~/.config/git/config) and /etc/gitconfig. Not compared: a
#     repository further away (a hard link in /tmp to the .git/config of a repository that is neither above /tmp
#     nor above .cwd), a .git that is a file (a worktree or a submodule, whose git directory is elsewhere), files in
#     .git other than config and hooks, and the paths a command names only through an expansion or glob. The check
#     needs test -ef, which dash, bash, busybox sh, ksh and zsh have; a shell without it makes the check pass.
#   - cd. A relative target after a cd is judged against each cd directory, read against .cwd and against the cd
#     before it, and a cd behind a wrapper (command cd, builtin cd, time cd) or spelled with a backslash (\cd,
#     \builtin cd) is read as a cd, and so is zsh chdir in each of those spellings. Not followed: a cd
#     whose target is an expansion or a glob (refused in a command that names .git), cd - and popd, a CDPATH entry,
#     a bare cd (to $HOME), and a cd inside a runner's inline code (above). A cd to ~user, ~- or a directory-stack
#     form is not followed either, and a command that writes after one is refused (see the tilde rule below). A
#     chain of cds that branch through subshells is read as one chain, which may judge more directories than the
#     shell enters but not fewer.
#   - The tilde rule, for write and link/move targets, sources and cd targets. The prefix of a word is the text up to
#     its first unquoted slash, or the whole word. When no character of the prefix is quoted or escaped: ~ and ~/x
#     are HOME; ~+ and ~+/x are the working directory (read as . and ./x, so a cd before it moves them too); any
#     other prefix (~user, ~-, ~N, ~+N, ~-N) is a folder the guard cannot know, so a write-capable command or
#     redirect, or a link/move, with such a target or source is refused (every word of dd, tar, curl, tee and the
#     other every-word writers is a target, and every word of ln, mv and a cp -l source is a source, so a read operand
#     such as dd if=~bob/x of=y is refused too), and so is a command that writes after a cd to one. A read by a
#     command that is not a writer (cat ~user/x) passes. When any character of the prefix is quoted or escaped
#     (\~/x, ~\/x, ~'/x', ~"/x", '~'/x, "~"/x) the shell does not expand it and writes ./~..., which the guard reads
#     as that relative path. A quote after the first unquoted slash (~/'x', ~/"x") leaves the prefix unquoted, so it
#     is still HOME. ~+ is read as the guard sees the working directory, which is the .cwd of the call and the cd
#     directories before it; it is exact only when the command does not set PWD (see the next two items). A file-tool
#     path is not shell-expanded: only ~ and ~/ are read there, as HOME.
#   - A tilde after = or :. The shell expands a tilde after the first = or after a : only in some words (an
#     assignment-like word such as b=~/x, and not --target-directory=~/x or dd of=~/x, which are passed as text),
#     and what it does depends on the command and the shell. The guard does not decide. A write target, a link or
#     move source or a cd or pushd target whose word holds an unquoted ~ right after an = or a : anywhere in it is
#     refused, for every write-capable command and redirect. A quoted ~ after the = (--opt='~/x') is the literal
#     text, and passes. A word that merely holds a ~ after an = in a read-only command (echo a=~/x) passes.
#   - HOME, PWD and OLDPWD. The guard resolves some words through HOME, PWD and OLDPWD as they are in its own
#     environment, so a command that sets one of them first (HOME=/p/.git/hooks; cp x ~/pre-commit) would be read
#     wrongly. What the guard resolves that way:
#       R. a ~ word in a place it resolves: a write or redirect target, a link or move source, a cd or pushd target, or a
#          path word of a git subcommand that writes (~ and ~/x are HOME, ~+ is PWD). A ~ in a read operand (cat ~/x,
#          an input redirect < ~/list) is not resolved, and does not count;
#       E. a cd or pushd that reads a variable or the directory stack: a bare cd or pushd (HOME, or the stack), cd -
#          (OLDPWD), cd -N or +N, a cd with two directory words (zsh replaces text in PWD), and a cd to an expansion or
#          a glob;
#       L. a cd or pushd to a relative literal directory (cd sub, cd ../x). zsh builds it from PWD; bash, dash and
#          busybox sh build it from the working directory and ignore PWD (checked on 2026-12-15; zsh was not installed
#          to check, and is read from its source). A cd to an absolute literal directory reads none of the three.
#     The setters, sorted by what they can do:
#       a. name setters, which set a variable whose name is text the guard does not read: a command word (also one after
#          a wrapper such as command or builtin, and after eval) that is read, mapfile, readarray, declare, typeset,
#          local, export, readonly, unset or getopts, or the zsh vared, zparseopts, zstyle, sysread, zstat or strftime;
#          printf, wait or print followed by an option other than --, an expansion or a glob (printf -v, wait -p, print
#          -v); and ${...} that can assign a string or holds a nested expansion (any = ! ( $ or backtick in it, such as
#          ${x:=v}, ${!v:=v} or a zsh ${(P)v}). Not a name setter: read, export, local, declare, typeset, readonly and
#          unset when every word after the builtin is plain, that is a name with no quote, expansion or glob in it
#          (X, X=value, X+=value; the value may hold anything), --, or an option from a short list that sets no other
#          name (read -r -s -e, read -d -i -n -N -p -t -u with an argument that holds no expansion, read -a NAME;
#          declare, typeset, local and readonly -a -A -g -r -x; unset -f -v). Such a command sets only the names it
#          shows, and rule 1 judges those. declare -n, declare -i, zsh read -A and anything not on that list stay name
#          setters. This is an allowlist of plain forms, not a list of bad spellings. zmodload is a name setter too (see
#          b).
#       b. code setters, which run code the guard does not read: source, ., trap, enable, compgen and zmodload; eval
#          with a quoted or escaped word after it (eval with plain words, such as eval cd src, is read as a command); a
#          command word that is an expansion or a glob, or an expansion or glob after a wrapper ($c ..., builtin "$c"
#          ...), which takes in an array element assignment (a[SUBSCRIPT]=x, whose [ makes it a glob command word).
#          zmodload is read as a name setter as well: the zsh modules it loads add builtins that set a variable named
#          by an operand (zsh/pcre pcre_match -v NAME, for one), and those builtins run as plain words the guard reads
#          but does not list. So zmodload counts for L, as it did before step 2.7 (review 2.8 C-1). This over-refuses:
#          a relative cd next to any zmodload is refused, whatever module it loads (cd hooks && zmodload zsh/datetime).
#       c. arithmetic, which assigns integers: let, (( )) and a C-style for, $(( )), $[ ], a [[ ]] that holds -eq, -ne,
#          -lt, -le, -gt or -ge or a word with a [, and ${...} with an offset or subscript (${x:N}, ${a[N]}).
#       ${...} that only reads (${#x}, ${x%y}, ${x##y}, ${x/a/b}, ${x:-y}, ${x^^}, with no nested expansion) sets
#       nothing and is not a setter.
#     The rules:
#       1. With a tilde word anywhere (a word that starts with an unquoted ~ or has one right after an = or a :) or any
#          cd or pushd: refused when a word names HOME, PWD or OLDPWD literally as a name it may set: a word that starts
#          with the name and then = or += or [ (a VAR= prefix or standalone assignment, export HOME=x, let HOME=1, a
#          quoted "HOME=x"), the bare name as a whole word (for HOME in, read HOME, printf -v HOME, unset HOME, getopts x
#          HOME, mapfile HOME), or -vHOME.
#       2. With R or E: refused when the command holds a setter of any kind (a, b or c). With L: refused when it holds a
#          name setter (a), zmodload included. The other code setters and arithmetic do not count for L. The reason the
#          other code setters do not count for L is that each runs code the guard does not read, and that code can cd
#          into .git by itself, which the guard does not see whatever the cd that follows (see Runner code given inline,
#          A program run from disk, and Text scanning): source and . run a file; trap sets code that runs later; eval
#          with quoted code runs that code; a command word that is an expansion or a glob may be any builtin; bash
#          enable -f loads a builtin from a shared library, whose loading runs its code; bash compgen -C runs a command
#          and compgen -F runs a shell function. enable without -f and compgen without -C or -F run no code and are
#          counted all the same (an over-refusal for R and E). enable -f also adds a builtin, as zmodload does, and that
#          builtin may set a variable named by an operand (the bash 5.3 documentation gives compgen -V NAME, which sets
#          one too; 5.2 was the bash installed when this was written, and has no -V); neither is counted
#          for L, because L is a zsh route (bash builds a relative cd from the working directory, not from PWD, see L
#          above) and zsh has neither enable -f nor compgen (a compgen defined by zsh bashcompinit is a shell function,
#          read like any other command word). The reason does not hold for zmodload, whose risk is the builtins it adds
#          to zsh, run as plain words after it; that is why zmodload is a name setter. Arithmetic in the command text assigns integers only (review W-1,
#          recorded). Code and arithmetic setters still count for R and E, where spelling the path out costs little.
#       3. With a ~ anywhere in the text: refused when the command holds syntax the guard does not read in full (a
#          command substitution, a group, a here-document) and its text holds HOME or PWD anywhere (as a substring:
#          OLDPWD and XDG_CONFIG_HOME match too).
#     A write is not needed to refuse. The order of the words is not read: a setter after the ~ word or cd counts as one
#     before it (cd ~/x && source env.sh is refused), since a loop or a function can run the ~ word after the setter.
#     The refusal names the ~ word or the cd and the setter it found, and says what works when variables do not carry
#     from one Bash call to the next: the path spelled out in full, absolute paths or the command's own directory
#     option (git -C DIR, make -C DIR, npm --prefix DIR) in place of the cd, or a VAR=value prefix on the command.
#     What passes: cd sub && source .venv/bin/activate && pytest, cd sub && export X=1 && make, ls | while read -r l;
#     do ...; done < ~/list, cd repo && [[ $(wc -l < f) -gt 0 ]], cd sub && echo ${#x} $(( n + 1 )), echo ${#x} ~/f,
#     cd /abs && read "$v", cp x ~/f, cd ~/x && export X=1, cp x ~/backup-$(date +%F), and quoted text that only
#     mentions HOME. What is still refused, and why: a resolved ~ word or an E cd next to any setter (source ./env.sh;
#     cp x ~/f, cd ~/x && source env.sh, echo $(( n + 1 )); cp x ~/f, source ./env.sh; cd -), because the guard reads
#     where it leads from its own HOME, PWD or OLDPWD, which the setter may have changed; and a relative cd next to a
#     name setter (v=PWD; read "$v" < f; cd sub, cd sub && printf -v "$v" %s x, cd sub && declare -n r=PWD), because
#     zsh builds that cd from PWD, which the name setter may have set.
#     Not seen by these rules:
#       - Accepted by the operator, 2026-12-15 (review 2.6 C-1). An alias (bash with expand_aliases, zsh by default):
#         alias h=QUOTED-CODE then h runs code the guard does not read as a plain command word, and the guard does not
#         read an alias defined in the same command either, so h is judged as an unknown command. The zsh precommand
#         modifiers noglob and nocorrect are not in the wrapper list, so the setter after them is not read as a command
#         word (v=HOME; noglob printf -v "$v" %s /p/.git/hooks; cp x ~/pre-commit). zsh emulate MODE -c CODE runs CODE,
#         and the zsh integer and float builtins are not setters here. Each can set HOME to any string next to a ~
#         target, and is not refused.
#       - Accepted by the operator, 2026-12-15 (review 2.6 C-2). CDPATH. A relative cd that CDPATH redirects is not
#         followed. CDPATH set by a literal assignment (CDPATH=$(cat /tmp/p) cd hooks && cp x pre-commit, CDPATH=/p/.git
#         cd hooks), or by a code or arithmetic setter next to a relative cd (source ./env.sh; cd hooks), is not
#         refused. A name setter next to a relative cd is refused by rule 2 (L) whatever name it sets, CDPATH included
#         (v=CDPATH; read "$v" < f; cd hooks is refused).
#       - Accepted by the operator, 2026-12-16 (review 2.8 C-1 (i) and C-3). The guard resolves ~ and cd from its own
#         environment, and shell state changed by routes it does not read is not seen. Two such routes: the zsh
#         builtins that set a variable named by an operand and are not in the name-setter list (zformat -f,
#         zregexparse, getln, pcre_match -v, zselect -a, zsystem flock -f, zgetattr, zpty -r), which zsh can load
#         without zmodload; and a ~ redirect target found only by the second pass (rawredirs, after a heredoc or other
#         syntax the main scan does not read in full), which is not recorded as a resolved ~ word (R), so a name setter
#         next to it passes. Each can set HOME or PWD next to a ~ word or a relative cd, and is not refused.
#       - Recorded (review 2.6 W-1), not closed: arithmetic routes the arithmetic list above does not name (a [[ ]]
#         split across && or a parenthesis, a quoted subscript, test -v, PS4 with set -x). They assign integers only.
#       - Also not seen: an assignment made in the shell startup files, or by a function or alias defined there, or
#         through a variable that holds the integer attribute from them; and popd, which moves to a directory the guard
#         does not follow. cdable_vars is refused, under its own rule (next item).
#   - cdable_vars. With bash shopt -s cdable_vars or zsh setopt cdablevars on, a cd to a word that is not a directory
#     goes to the directory held in the variable of that name (hk=/p/.git/hooks; shopt -s cdable_vars; cd hk; cp x
#     pre-commit), which the guard does not read. A command that holds a cd, chdir or pushd (read as a command, or the
#     word cd, chdir or pushd anywhere in its text) is refused, fail closed, when:
#       - its text names the option as zsh reads option names: any case, underscores ignored, with or without a no
#         prefix, quotes and backslashes removed (cdable_vars, CDABLEVARS, CD_ABLE_VARS, NO_CDABLE_VARS, "cdable"_vars),
#         through shopt -s, setopt, unsetopt, set -o or anything else, including to turn it off; or
#       - an expansion or a glob stands where the option name would be: a word after shopt, setopt or unsetopt, the
#         word after set -o or +o, or any set word before its first operand or -- (set $f); or
#       - it uses the zsh single letter for the option: a word to set, setopt or unsetopt that starts with - or + and
#         holds a T anywhere after it (-T, +T, and clusters such as -0T, -1T or +2T: the zsh single-letter options
#         include the digits -0 to -9, and zsh warns about a letter it does not know and reads the cluster on); or
#       - it uses zsh setopt or unsetopt -m, read the same way (-m, -0m: option names read as patterns, setopt -m
#         'cd*'); or
#       - it assigns to the zsh options array: options[NAME]=on, options=x, or zsh set -A or +A with options as the
#         array name (set -A options NAME on, set +A options ..., set -Aoptions ..., and a cluster such as -sA). With
#         no -A or +A, the set loop stops at the first operand, the first word that does not start with - or +. The word
#         after a bare -A or +A is not read as such an operand: the loop used to stop at options there and never see the
#         assignment (review 2.10 C-2). It is read as the array name: options there, or an expansion or a glob (set -A
#         "$n" ...), is refused. Reading
#         does NOT stop at the array name (step 3 of mission 2026-12-17-git-config-exec-routes-2, answering review 2.12,
#         on the operator's decision of 2026-12-17 13:43 UTC to fail closed): under zsh KSH_ARRAYS, set -A NAME does not
#         end option parsing, so setopt ksh_arrays; set -A a -T; cd hk turns cdablevars on with the -T after the name.
#         So every later word of the set command is read, whether or not ksh_arrays is visible in the command: a word
#         that starts with - or + is read as an option cluster by the rules above (a T anywhere in it, digits included;
#         -A again names a second array; -o takes the next word as an option name), and a plain word, -- or - among the
#         values does not stop the reading (set -A a x y -T; cd hk is refused, and so is set +A a -T, set -Aa -T and
#         set -A a -1T). This over-refuses on purpose: an array value that starts with - or + and holds a T is refused
#         next to a cd (set -A a -T x, set -A a -Test), which is right under KSH_ARRAYS and a false refusal in zsh
#         without it, where -T is only a value. What passes: set -A a x y and set -A a -x y next to a cd (no word after
#         the name starts with - or + and holds a T, and none holds an expansion or a glob). An expansion or a glob among
#         the values (set -A a "$@", set -A a x "$v" y, set -A a -T$x, set -A a -$x, set -A a +T*) may be -T under
#         KSH_ARRAYS, and is refused next to a cd (step 4.1, review 4 C-2 and C-3, on the same operator decision: step 3
#         had let it pass as a gap the developer accepted, which only the operator can do).
#         options=( ... ) and options+=( ... ) next to a cd are refused before this rule is reached, and not by it:
#         the guard reads a ( right after a word character as a glob group that may hold any text (glob_names_git), so
#         the text after the = could match .git; that sets the trigger "it has a glob that could match .git", and in a
#         command read in full the ( is syntax the guard does not read. That refusal names the ( and not cdable_vars.
#     The refusal names what it found. It over-refuses, fail closed, and each of these is pinned by a test: shopt -u
#     cdable_vars next to a cd, bash set -T (functrace) next to a cd, set "$@" next to a cd, setopt -m with any
#     pattern next to a cd, an assignment to a variable named options next to a cd (options[x]=1, options=x, set -A
#     options x in bash or ksh), a set or setopt cluster that holds a T anywhere (set -ATargets x names an array
#     Targets in zsh and is refused), an array value that starts with - or + and holds a T (set -A a -Test x, see the
#     set -A item above), an array value that holds an expansion or a glob (set -A arr "$@" next to a cd, which fills an
#     array from the arguments and is refused all the same), and any text that mentions cdablevars (grep cdable_vars f; cd x). Not seen: the option turned on by code the guard does not read
#     (source, a startup file, eval with quoted code spelling the name with an expansion inside it, emulate), which is
#     the runner and program-from-disk limitation above, and a cd that code of that kind runs.
#   - Globs and expansions in write targets are judged only in a command that names .git. cp x */pre-commit in a
#     repository where a directory is a symlink into .git is not seen.
#   - A heredoc whose body holds an unbalanced quote, in a command that names no .git, can hide a later redirect from
#     the main scan. The second pass, which ignores quoting, still reads every > target for the symlink check, so a
#     write that is not a redirect (cp x link/pre-commit after such a heredoc) is missed. A ~ target that only the
#     second pass finds is not recorded as a resolved ~ word (R) for the HOME, PWD and OLDPWD rules, so a name setter
#     next to it is not refused there (accepted by the operator, 2026-12-16, review 2.8 C-3; see above).
#   - Program-running git configuration (rule 4). Include.path, includeIf, init.templateDir, git init --template,
#     GIT_CONFIG_GLOBAL, GIT_CONFIG_SYSTEM, core.fsmonitor, core.sshCommand, diff.external, textconv and filter drivers
#     are refused by key name and variable name, so a refusal here names the setting. What the guard does not close,
#     described by what it does:
#       * A config file written outside .git. A Write, Edit, cp, tee or redirect to a file whose path has no .git
#         component and does not end in .gitconfig or git/config (/tmp/x.cfg, or repo.git/config, where repo.git is
#         not a .git component) passes. git reads such a file when an include.path that already exists names it
#         (a file named by an include.path that the operator set), and when git is pointed at its directory
#         (git --git-dir=/tmp/x.git, git -C /tmp/x.git, GIT_DIR=/tmp/x.git: rule 4 refuses none of these). The include.path
#         file is accepted by the operator (2026-12-17 13:43 UTC). The bare-repository variant is the item Bare
#         repositories below, which the operator accepted before; it is named again here because this route reaches it.
#       * A key the list does not name. The refusal is by key name, so a program-running key that git adds in a later
#         version, or one that is not on the list in What it refuses, passes. A key set by another program that writes
#         git config (git lfs install, git remote, git submodule, git worktree) is not read.
#       * A variable name built from an expansion: export "$v=x", declare "$v=x" and env "$v=x" git log pass when $v
#         holds EDITOR (the setter rule that refuses a name in a variable is for HOME, PWD and OLDPWD only), and so does an
#         assignment made by read, printf -v, mapfile, getopts or eval with quoted code. A VAR=value after sudo, time
#         or a wrapper other than env is not read as an assignment, and neither is an assignment in code a runner is
#         handed (sh -c 'EDITOR=vim git commit'; see Runner code given inline). Values are not read for any variable
#         but GIT_PAGER and PAGER.
#       * A subcommand built from an expansion (git $c ...) is read as git config for the key words and as git init
#         or git clone for --template (it over-refuses). A git that the guard does not see as the command word (an
#         expansion or a glob as the command word, outside a command that names .git) is not read.
#       * Remote URLs and transports. url.NAME.insteadOf, url.NAME.pushInsteadOf, remote.NAME.url and remote.NAME.pushurl
#         are not refused: a plain URL is not a program. The ext:: transport, which would run a program named in a URL, is
#         off by default (protocol.ext.allow is never) and is turned on only by protocol.allow, protocol.NAME.allow or
#         GIT_ALLOW_PROTOCOL, which are refused (review 2.1 W-1). A URL of the form NAME::ADDRESS runs the program
#         git-remote-NAME found on PATH, so it needs that program to exist; a program written by a route the guard does
#         not read (see A program run from disk) can supply it. Not closed, named here.
#       * The scanner not running (a command over 32768 bytes, awk missing or failing, jq missing). The checks of rule 4 run
#         in the scanner. The fail-closed path has its own word test for rule 4 (raw_gitprog, described under Failing
#         closed above): it refuses a listed variable name followed by = or +=, and a command that holds git and
#         also -c, --config-env, --config, --template or config as a word. It over-refuses (PAGER=cat, git log --stat -c)
#         and reads words, not syntax. What it leaves open is what the scanner leaves open too: git run under a name that
#         holds no git (an alias or a wrapper script), and a key or variable the list does not name.
#   - Out of scope for this mission, by the operator's decision (2026-12-14): a hook that already exists in a
#     repository (husky, pre-commit) is not refused and not examined (this guard stops new ones being planted by an
#     agent; it does not stop git running one that is there); and specialists may still Edit and Write under
#     .claude/hooks/, .claude/settings*.json and .claude/agents/.
#   - Over-refusals of rule 4, kept on purpose and each pinned by a test: a program-running key is refused whatever its
#     value (git -c core.pager=cat log); git config with one key and no read flag (git config core.pager) is refused,
#     since to the guard it is a set form with no value (git config --get core.pager reads); get and list pass only as
#     the first word after config and the scope flags, so git config --file F get core.pager is refused (git config
#     --file F --get core.pager passes); git config with an option that is not on the cfgread allowlist, a --no-* among
#     them, before the key (git config --get --no-includes core.pager, git config --get --frobnicate core.pager), or with an
#     expansion before the first operand (git config "$scope" --get core.pager), is read as a set and refused; so is a
#     single-key read with a type or origin option (git config --show-origin core.pager, git config --type bool
#     core.pager); every word of a non-read git config is tested as a key, so a value shaped like
#     one (git config user.name pager.x) is refused, and so is a value that is exactly edit; -c or --config followed by
#     a word with an expansion in its key part is refused wherever it stands in a git command (git show -c "$x" was
#     already refused by the hooksPath rule); a git word after a wrapper (xargs echo git -c core.pager=x) is read as a
#     git command; a PAGER+=cat append is refused; an element assignment such as PAGER[0]=cat is refused whatever the
#     value; protocol.allow and protocol.NAME.allow are refused whatever the value (never included), and a command
#     over 32768 bytes (or one run with awk failing) is refused for PAGER=cat, git log --stat -c and the like (see
#     Failing closed). Everything the list names is refused by its name in any letter case; pager.NAME is any one-word
#     name.
#   - Wrapped commands and a "." word. Every word after env, command, xargs and the other wrappers is judged as a
#     command word, so a "." there (env find . -delete) reads as the source command and is refused as a runner. It
#     over-refuses; it never under-refuses.
#   - Over-refusals of the find rules (step 4.1 of mission 2026-12-17-git-config-exec-routes-2), kept on purpose and each
#     pinned by a test that checks the reason, in the per-awk block. A find action word as an argument of a command word
#     that is not find and not on the FRSAFE list is refused whatever that command does with it: env grep -- -ok f, time
#     grep -- -ok f and xargs grep -- -ok (a wrapper before a FRSAFE name is not followed through), git grep -e -delete,
#     and a quoted action word given whole to an unlisted command (git commit -m "-delete"; a longer quoted message that
#     only mentions it passes). find with an expansion or a glob word is refused (find "$d" -name x, find . -name *.md
#     unquoted; the operator decided on 2026-12-18 06:22 UTC to keep this), and so is find run through xargs (ls | xargs
#     find) or parallel (ls | parallel find, and parallel grep find ::: f, where find is only a pattern). A find action word in a command that holds a substitution, a backtick, a quote, a backslash, a ( or ${, or
#     that has any command word not on the FRSAFE list, makes the command read in full, and refused when its syntax is
#     outside the subset (grep -n -- -ok $(pwd)/f, echo -delete $(date)).
#   - Over-refusals of step 4.9 (review 4.8), kept on purpose and pinned by tests that check the reason. The git
#     program options: an abbreviation of three characters or more that means another option in a subcommand outside
#     GITFULL (git clone --rec and git push --rec, both --recurse-submodules; git pull --e, --edit), any abbreviation or
#     short -u cluster in a subcommand the guard does not list or an alias (git my-alias -u x), and the same when a
#     global option the guard does not read, or an expansion, comes before the subcommand (git -Cdir add --u: the guard
#     reads -C only as its own word). git grep: -O is refused even where git reads the next word as a pattern (git grep
#     -O less), and an O in a bundle on a subcommand the guard does not list (git my-alias -nO). xargs (step 4.11): an
#     expansion, or a word holding $ or a backtick even quoted, after a literal command word that is not on XSAFE (xargs
#     mytool "$x", xargs sed -n "$e", xargs mytool '$x'), after a literal word that follows a wrapper option the guard
#     reads as taking a value (xargs env -i grep "$p"), and an expansion that is an option value (xargs -n "$n" grep x).
#     ls | xargs grep "$pat" and ls | xargs -0 grep "$pat" pass. parallel (step 4.11): any expansion, glob, quote,
#     backslash, $, backtick, ~ or comma brace group before the first ::: (parallel -j 4 gzip "$f", parallel grep
#     'a.*b' ::: f), since parallel hands the command line to a shell; and parallel with no command word. parallel -j 4
#     gzip ::: a b, parallel gzip {} ::: a and parallel 'gzip {}' ::: a pass (the outer quotes are the shell quoting
#     of one word; what parallel sees holds no shell character). Step 4.13 (review 4.12): an expansion after xargs
#     or parallel once a literal word that is not a bare XSAFE name or a bare wrapper name has been read, even where
#     that word is the command (xargs fakeroot grep "$p", xargs timeout 5 grep "$p", xargs flock /tmp/l grep "$p",
#     xargs /usr/bin/grep "$p", xargs /usr/bin/env grep "$p"); a value option the tables do not name, or a parallel
#     long option not on the flag list, takes the next word, so the command word after it is read as its value
#     (parallel --silent gzip ::: a, where --silent is a flag, and parallel -Z gzip ::: a are refused as having no
#     command word; parallel --halt-on-error 1 gzip ::: a passes); rg or sort through xargs or parallel with no -- after them (ls | xargs
#     rg -n x, ls | xargs sort); and rg or sort with an expansion or a leading glob before -- (rg "$pat" f, rg x *.md,
#     sort "$f", sort *.txt, rg -A "$n" x), where rg -e "$pat" f, rg -- "$pat" f, rg x ./*.md and sort -- "$f" pass. Review 4.14 W-4: the operator accepted the over-refusals rg "$pat" f and sort "$f" on 2026-12-22 14:28
#     UTC; they stay, with their tests, and step 3 widened the same rule to the other commands (see Options made by a glob
#     or an expansion).
#   - A FRSAFE name, or any command name, remapped to another program. The guard judges a command by the name it is
#     called by, and does not follow what that name runs. The three routes below were accepted by the operator 2026-12-18
#     06:22 UTC; the permission prompt is the control; an allow rule that pre-allows any of hash, alias, export, a
#     command that starts with a PATH= prefix, or env with PATH= would reopen them and needs a new decision. The route of
#     a program planted on PATH is a separate entry (the next one), not covered by this acceptance. The routes, by what
#     they do:
#       * hash -p PROGRAM NAME (bash) makes NAME run PROGRAM in the same command: hash -p /usr/bin/find grep; grep .
#         -delete runs find -delete, and grep is a FRSAFE name, so neither the find rules nor the trigger see it. The same
#         route gets past the write-capable list and the runner rule (review 4.2, reported by reading, not probed here):
#         hash -p /bin/cp cat; cat x .git/hooks/pre-commit copies into .git/hooks, and hash -p /bin/sh cat followed by
#         cat -c CODE runs CODE as a shell.
#       * alias NAME=PROGRAM, then a newline, then NAME ...: zsh (and bash with expand_aliases) expands the alias on the
#         later line, so alias grep=find, a newline, grep . -delete runs find -delete.
#       * A PATH= prefix, env PATH= or export PATH= in the same command, next to a program the same command copies or
#         links into a directory on that PATH under a FRSAFE name or any other name the guard trusts.
#   - A program planted on PATH under a name the guard trusts. Accepted by the operator 2026-12-18 07:46 UTC; no
#     permission prompt guards it (cp, cat, grep and the other pre-allowed commands can plant and run it); closing it
#     needs a different kind of control (a read-only .git, or a PATH with no user-writable directory before the system
#     directories). A program named grep, cat or any name the guard trusts, or a symlink to find under such a name, is
#     copied earlier into a directory on PATH (cp /bin/cp ~/.local/bin/cat passes, since its target names no .git); a
#     later call that types the trusted name runs it (cat x .git/hooks/pre-commit then copies into .git/hooks, and grep
#     . -delete runs find -delete). This is the program-from-disk limitation above, named here for the find rules and
#     the write-capable list. The same holds for git merge, git cherry-pick and git revert -s NAME (and --strategy), which
#     run git-merge-NAME from the git exec path or PATH: a program planted there under that name runs (review 4.10 W-2;
#     the exec path itself is guarded, since GIT_EXEC_PATH and git --exec-path=DIR are refused).
#   - Programs run by an option of an unlisted command. Accepted by the operator 2026-12-18 06:22 UTC; the permission
#     prompt is the control; an allow rule that pre-allows git rebase, git bisect, git submodule, git difftool or git
#     filter-branch would reopen it and needs a new decision. Which spellings pass: git rebase -x CODE, git bisect run
#     CMD, git difftool -x CMD, git filter-branch with a filter, and git submodule foreach CMD when no word of it is a
#     .git path; the guard reads none of them as a runner. git rebase --exec CODE, and every abbreviation down to --e,
#     is refused by the --exec word rule (rebase is outside GITFULL). git clone -u CODE, -uCODE and -qu CODE, the short
#     --upload-pack, are refused (step 4.9, review 4.8 W-2), so they are not among the spellings that pass. git submodule foreach cp x .git/hooks/pre-commit,
#     unquoted, is refused by the rule for git subcommands that write a path; the same code quoted is one word that is
#     not a .git path, and passes. git rebase -x and git submodule foreach with quoted code that runs cp x
#     .git/hooks/pre-commit trigger on .git and then pass (both pinned as accepted ALLOWs in the tests). A bare find
#     action word among their words is refused by the find-action-word rule (git bisect run find . -delete); quoted code
#     is not.
#   - The find rules of step 4.1 on the fail-closed path (awk missing or failing, jq missing, a command over 32768
#     bytes). Step 4.1 named this as a possible gap; review 4.2 S-3 found, by reading, that it is covered in practice, and
#     it is withdrawn. That path refuses any find action word, and any Bash command holding a quote, a backslash, $, a
#     backtick or a glob character (see Failing closed), so find with an expansion or a glob is refused there. find
#     through xargs or parallel is refused there too, with no action word and none of those characters: raw_shell_meta
#     refuses any command holding xargs or parallel as a word, since both are in its word list (xargs was already there;
#     parallel was added in step 4.7, for review 4.4 W-4). The oversize ls | xargs find . and ls | parallel find . are
#     pinned by tests with their reason. Step 4.3 recorded this as an open gap; that was wrong, and the operator
#     withdrew the step it raised on 2026-12-18 07:46 UTC.
#   - Settings deny rules (the second layer) cannot express every refusal. No deny rule exists for: a redirect or
#     tee into a path that holds no .git text (a symlink into .git, or the cwd inside .git); a relative path or a
#     cwd inside .git; any spelling of hooksPath other than core.hooksPath and core.hookspath, or a -c that is not
#     the first option; the abbreviations --out, --outp and --outpu; git with a global option before the
#     subcommand (git -C d log --output=x: a pattern with * after -C would also refuse a commit message that quotes
#     the text, so the -C forms were dropped); a wrapped command (env, command, xargs, sudo); a find or git word
#     reached through a path, a variable or a quote; sort, uniq and tree writing into .git; dd, rsync, scp, curl,
#     wget, tar, unzip, cpio, patch and truncate writing into .git; git alias definitions; a here-document; a link
#     or move whose source is .git as a whole word (cp -rl .git gl, mv .git gl; Bash(cp *.git/*) covers a source
#     inside .git); link, rename, rsync --link-dest and cpio -l; and the physical symlink and hard-link checks,
#     which are not text. A rule that would name a redirect (* > *.git/*) is left out on
#     purpose: it would also refuse a commit message or a gh body that quotes the text. The deny rules over-block a
#     git --output-indicator-* option (--output*), and cp, mv, ln or install with a .git path as a source (a rule
#     cannot tell source from target). The rule 4 deny rules Bash(git config pager.*) and Bash(git config core.pager*)
#     also match a single-operand read such as git config pager.log or git config core.pager, which the hook refuses
#     too (a read needs --get). The one file-tool rule is Edit(**/.git/**): Claude Code applies an Edit rule
#     to every file-editing tool, so a separate Write rule never matches and is not kept. NotebookEdit and
#     MultiEdit rely on the Edit rule and on this hook.
#     Deny rules for rule 4 (added 2026-12-17): git config KEY* and git -c KEY* for core.pager, core.editor,
#     core.fsmonitor, core.sshCommand, core.askPass, core.gitProxy, diff.external, sequence.editor,
#     interactive.diffFilter, init.templateDir, include.path, credential.helper, gpg.program, uploadpack.packObjectsHook,
#     pager.*, includeIf.*.path, diff.*.textconv, diff.*.command, filter.*.clean, filter.*.smudge, filter.*.process and
#     merge.*.driver; NAME=*, export NAME=* and env NAME=* for every variable of rule 4 except GIT_PAGER and PAGER
#     (GIT_CONFIG_KEY_* and GIT_CONFIG_VALUE_* by prefix); and git init --template* and git clone --template*. Each
#     starts with the command or the variable, so a commit message or a gh body that quotes the text does not match.
#     No deny rule exists for: GIT_PAGER and PAGER (a rule cannot refuse PAGER=less and pass PAGER=cat); git config
#     with a scope option, --file or --add before the key (git config * core.pager* would also refuse git config --get
#     core.pager, a read that passes); any other letter case than the one written (core.sshCommand, not
#     core.sshcommand); --config-env, git clone -c and --config, git config --edit and rename-section; the keys of
#     the list that are not named above (credential.NAME.helper, gpg.NAME.program, the *.cmd and *.path keys,
#     submodule.NAME.update, remote.NAME.*, tar.NAME.command, imap, web, help, instaweb, sendemail, protocol.allow,
#     protocol.NAME.allow and core.alternateRefsCommand); GIT_ALLOW_PROTOCOL, LESSOPEN and LESSCLOSE (added in review 2.1,
#     W-1, to the hook only); a variable after a wrapper other than env, or after another assignment (A=1 EDITOR=vim git commit); a variable
#     named by an expansion. Claude Code reads these patterns as it reads the others; whether it applies them to a
#     leading NAME=value is not something the suite proves, since the suite models the matcher.
#   - Bare repositories. A path such as repo.git/hooks has no component equal to .git and passes. The same holds for
#     repo.git/config, which git reads when pointed at repo.git (see Program-running git configuration above).
#   - shopt -s dotglob, and a glob that starts with * or ? but reaches .git through dotglob, are not read.
#   - .cwd. Claude Code documents .cwd as following the shell's working directory. That is the documented
#     behaviour, not something tested against a live session. If it ever differed from the directory the command
#     runs in, a relative target would be judged against the wrong directory.
#   - Live registration. This hook judges calls in the session that registers it, from the moment the settings file
#     holds it (seen on 2026-12-14: it judged the calls of the session that added it), and it runs whatever is on
#     disk at each call. So an edit to this file takes effect on the next call, and a syntax error in it refuses
#     every Edit, Write, MultiEdit, NotebookEdit and Bash call (sh exits 2 on a parse error, and the entry says
#     onFailure block). Check an edit with sh -n on a copy before it lands, and check that no line of the awk
#     program (AWK_WG, in single quotes) holds an apostrophe: two of them balance, so sh -n passes and the program
#     is cut in two. Recovery from such a lockout is out of band, since no agent can run a command or edit a file
#     while it lasts: from a terminal outside Claude Code, git checkout HEAD -- .claude/hooks/write-guard.sh restores
#     the last commit and drops an uncommitted edit. Or fix the line by hand, or restore an earlier commit with
#     git restore --source=<commit> --worktree -- .claude/hooks/write-guard.sh, which stages nothing. Then
#     sh -n .claude/hooks/write-guard.sh must print nothing. This
#     happened once, on 2026-12-15, and was recovered that way.
#   - A command that holds hookspath as plain text is judged only when it also writes a file, runs git config, or
#     names a GIT_CONFIG_ variable. echo core.hooksPath and grep -r hooksPath docs pass.

# ALLOWED: the form every refusal points back to.
ALLOWED="Allowed: reads of a .git directory (cat, ls, grep, git log, find without -exec/-execdir/-ok/-okdir/-delete/-fprint*/-fls), git log/diff/show without --output, and git config --get of keys other than hooksPath. Git hooks, .git/config and core.hooksPath are changed by the operator."

# deny <reason>: refuse the call with one actionable line.
deny() {
  # The one place the guard is named: every refusal, fail-closed ones included, passes through here.
  msg="write-guard: $1. $ALLOWED"
  if ! command -v jq >/dev/null 2>&1 || ! jq -n -c --arg r "$msg" \
    '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $r}}'
  then
    printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"write-guard: a write was refused; see stderr for the reason."}}'
  fi
  printf '%s\n' "$msg" >&2
  exit 2
}

# raw_has_tok <text> <token>: 0 when text holds token with a non-word character, or a JSON escape (backslash and one
# letter, the spelling of a newline or tab in raw JSON), directly before it. Uses only the shell's pattern matching.
raw_has_tok() {
  case "$1" in
    *[!A-Za-z0-9_-]"$2"* | *\\[nrtfb]"$2"*) return 0 ;;
  esac
  return 1
}

# raw_risky <text>: 0 when text could hold a .git path, hookspath, a find action or --output. It runs without jq,
# awk or tr, so it reads text as written: a .git component is .git with no name character on either side, or with
# only a short option (-o, -sIo) before it (so .github, .gitignore and x.git are not), hookspath is matched in any
# letter case, a find action is a word, and any word starting --out counts. A JSON unicode escape of a printable
# ASCII character is refused outright, since jq would decode it into text this test cannot see. It over-refuses by
# design.
raw_risky() {
  t=" $1 "
  case "$t" in
    *\\u00[2-7][0-9A-Fa-f]*) return 0 ;;
    *[!A-Za-z0-9_.-][.][Gg][Ii][Tt][!A-Za-z0-9_.-]* | *\\[nrtfb][.][Gg][Ii][Tt][!A-Za-z0-9_.-]*) return 0 ;;
    *[!A-Za-z0-9_.-]-[A-Za-z0-9][.][Gg][Ii][Tt][!A-Za-z0-9_.-]* | *\\[nrtfb]-[A-Za-z0-9][.][Gg][Ii][Tt][!A-Za-z0-9_.-]*) return 0 ;;
    *[!A-Za-z0-9_.-]-[A-Za-z0-9][A-Za-z0-9][.][Gg][Ii][Tt][!A-Za-z0-9_.-]*) return 0 ;;
    *[!A-Za-z0-9_.-]-[A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][.][Gg][Ii][Tt][!A-Za-z0-9_.-]*) return 0 ;;
    *[Hh][Oo][Oo][Kk][Ss][Pp][Aa][Tt][Hh]*) return 0 ;;
    *[Cc][Oo][Rr][Ee][.][Hh][Oo][Oo][Kk][Ss]*) return 0 ;;
    # A git config file outside a repository (.gitconfig, git/config, /gitconfig), also with the JSON escape \/ for /.
    *[.][Gg][Ii][Tt][Cc][Oo][Nn][Ff][Ii][Gg]*) return 0 ;;
    *[Gg][Ii][Tt]/[Cc][Oo][Nn][Ff][Ii][Gg]* | *[Gg][Ii][Tt]\\/[Cc][Oo][Nn][Ff][Ii][Gg]*) return 0 ;;
    */[Gg][Ii][Tt][Cc][Oo][Nn][Ff][Ii][Gg]* | *\\/[Gg][Ii][Tt][Cc][Oo][Nn][Ff][Ii][Gg]*) return 0 ;;
  esac
  for tok in -exec -execdir -ok -okdir -delete -fprint -fprint0 -fprintf -fls; do
    case "$t" in
      *[!A-Za-z0-9_-]"$tok"[!A-Za-z0-9_-]* | *\\[nrtfb]"$tok"[!A-Za-z0-9_-]*) return 0 ;;
    esac
  done
  raw_has_tok "$t" "--out" && return 0
  return 1
}

# raw_shell_meta <text> <dec|raw>: 0 when a Bash command could name .git by a spelling the scanner reads, or write a
# file, so that a scanner that cannot run must refuse it. The characters are the ones that build a word the shell
# reads differently from its text (quote, backslash, $, backtick, glob, brace) and the redirect >. The words are the
# write-capable commands, sort, uniq, tree, env, xargs and parallel (they add words from stdin, so ls | xargs find .
# may hand find an action) and the git words that write. <dec> is a decoded command, where a
# double quote counts. <raw> is JSON text, where every input holds double quotes, so only a backslash (the JSON
# spelling of a quote, a backslash or a newline inside a command), a single quote and the other characters count.
raw_shell_meta() {
  mt0="$1"
  if [ "$2" = raw ]; then
    # Only the text after the command key is the command; the JSON around it holds braces and quotes of its own.
    case "$1" in
      *\"command\"*) mt0="${1#*\"command\"}" ;;
      *) return 1 ;;
    esac
  fi
  case "$mt0" in
    *\\* | *\'* | *\$* | *\`* | *\** | *\?* | *\[* | *\{* | *\>*) return 0 ;;
  esac
  if [ "$2" = dec ]; then
    case "$mt0" in
      *\"*) return 0 ;;
    esac
  fi
  mt=" $mt0 "
  for mw in cp mv ln link rename install tee touch mkdir mkfifo mknod chmod chown chgrp dd rsync scp curl wget tar unzip cpio patch truncate sftp sort uniq tree env xargs parallel config init clone checkout-index format-patch worktree submodule archive bundle apply am; do
    case "$mt" in
      *[!A-Za-z0-9_.-]"$mw"[!A-Za-z0-9_.-]*) return 0 ;;
    esac
  done
  return 1
}

# The variables of rule 4 (the list in the scanner, BADENV, with the same names), for raw_gitprog.
RAW_GITVARS="GIT_EXTERNAL_DIFF GIT_SSH_COMMAND GIT_SSH GIT_PAGER PAGER GIT_EDITOR EDITOR VISUAL GIT_SEQUENCE_EDITOR GIT_CONFIG_GLOBAL GIT_CONFIG_SYSTEM GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT GIT_TEMPLATE_DIR GIT_ASKPASS SSH_ASKPASS GIT_PROXY_COMMAND GIT_EXEC_PATH GIT_ALLOW_PROTOCOL LESSOPEN LESSCLOSE"

# raw_gitprog <text> <dec|raw>: 0 when a Bash command could carry a route of rule 4 (program-running git configuration),
# for the case where the scanner cannot run (a command over 32768 bytes, awk missing or failing, jq missing). It runs
# without awk or jq and reads words, not syntax, so it over-refuses by design. A listed variable name followed by = or +=
# anywhere in the text (also after export, declare, typeset, readonly, local or env, and PAGER=cat, which the scanner
# would pass); and, when the text holds git at all, a word that is -c or starts with -c, a short-option cluster that holds
# a c (-qc), --c, --co, --con or anything starting --conf (--config, --config-env), --t, --te or anything starting --tem
# (--template), each also with an = after it, or the word config. raw_shell_meta has already refused a quote, a
# backslash, an expansion, a glob and a brace, so what reaches here is plain text. <raw> is JSON text: only the text after
# the command key is read, and each double quote is read as a blank.
raw_gitprog() {
  gp0="$1"
  if [ "$2" = raw ]; then
    case "$1" in
      *\"command\"*) gp0="${1#*\"command\"}" ;;
      *) return 1 ;;
    esac
    gp1=""
    while :; do
      case "$gp0" in
        *\"*) gp1="$gp1 ${gp0%%\"*}"; gp0="${gp0#*\"}" ;;
        *) gp0="$gp1 $gp0"; break ;;
      esac
    done
  fi
  for gp_v in $RAW_GITVARS; do
    case "$gp0" in
      *"$gp_v"=* | *"$gp_v"+=*) return 0 ;;
    esac
  done
  case "$gp0" in
    *GIT_CONFIG_KEY_*=* | *GIT_CONFIG_VALUE_*=*) return 0 ;;
    *git*) ;;
    *) return 1 ;;
  esac
  for gp_w in $gp0; do
    case "$gp_w" in
      config | -c* | -[!-]*c* | --c | --c=* | --co | --co=* | --con | --con=* | --conf* | --t | --t=* | --te | --te=* | --tem*) return 0 ;;
    esac
  done
  return 1
}

# failsafe <note> [text [dec|raw]]: the check cannot run. A call whose text could hold a risk is refused; any other
# call passes. With a third argument the text is a Bash command (dec: decoded by jq; raw: JSON text), and it is
# refused too when raw_shell_meta says it could name .git or write a file by a spelling the scanner reads, or when
# raw_gitprog says it could carry a route of rule 4. When jq worked and the working directory is inside .git (CWDGIT is
# 1), any Bash command is refused.
failsafe() {
  fs_text="${2-$INPUT}"
  if raw_risky "$fs_text"; then
    deny "could not finish its check ($1), and the call may name a .git path, hooksPath, a find action or --output, so it is refused until the check can run. Install jq and awk"
  fi
  if [ -n "${3-}" ]; then
    if [ "${CWDGIT:-0}" = 1 ]; then
      deny "could not finish its check ($1), and the working directory is inside a .git directory, where any write plants a hook, so it is refused until the check can run. Install jq and awk"
    fi
    if raw_shell_meta "$fs_text" "$3"; then
      deny "could not finish its check ($1), and the command holds a quote, backslash, expansion, glob, brace, redirect, write-capable word, xargs or parallel that can name .git, hand find an action or write a file in a way only the check reads, so it is refused until the check can run. Install jq and awk"
    fi
    if raw_gitprog "$fs_text" "$3"; then
      deny "could not finish its check ($1), and the command could set a program-running git setting (rule 4): it assigns a variable such as EDITOR, PAGER or GIT_SSH_COMMAND, or holds git with -c, --config-env, --config, --template or config, so it is refused until the check can run. What passes in that case: a command with none of these. Install jq and awk, or run the work in smaller commands"
    fi
  fi
  printf '[write-guard.sh] check skipped: %s\n' "$1" >&2
  exit 0
}

# has_git_comp <path>: 0 when some component of path is .git, or the path is a git config file outside a repository
# (a last component of .gitconfig, or a path ending in git/config or etc/gitconfig), in any letter case. core.hooksPath
# set in such a file applies to every repository. Pure pattern matching.
has_git_comp() {
  case "/$1/" in
    */[.][Gg][Ii][Tt]/*) return 0 ;;
  esac
  case "$1" in
    */[.][Gg][Ii][Tt][Cc][Oo][Nn][Ff][Ii][Gg] | */[Gg][Ii][Tt]/[Cc][Oo][Nn][Ff][Ii][Gg] | */[Ee][Tt][Cc]/[Gg][Ii][Tt][Cc][Oo][Nn][Ff][Ii][Gg]) return 0 ;;
  esac
  return 1
}

# norm <absolute path>: the path with ., empty and .. components resolved lexically. Sets NORM_R to the result. It
# runs in the calling shell (no command substitution, so no process), and uses only nm_ variables.
norm() {
  nm_ifs="$IFS"
  IFS=/
  set -- $1
  IFS="$nm_ifs"
  nm_out=""
  for nm_seg do
    case "$nm_seg" in
      "" | .) ;;
      ..) nm_out="${nm_out%/*}" ;;
      *) nm_out="$nm_out/$nm_seg" ;;
    esac
  done
  NORM_R="${nm_out:-/}"
}

# phys <absolute path>: the path with every symlink that exists followed, kernel style (.. after a symlink is the
# symlink target's parent). The deepest existing ancestor is resolved with cd -P and pwd -P; the part below it,
# which does not exist yet, is appended as written. A symlink in the last existing component is followed with
# readlink, so a dangling link resolves to the place a write would create. Sets PHYS_R to the result; to ?unreadable
# when a symlink must be followed and readlink is missing, or the path goes through more than 8 symlinks (the caller
# treats that as inside .git); or to ?budget when the whole command has gone through more than PH_MAX (128) symlinks.
# It runs in the calling shell and uses only ph_ variables; each symlink hop costs one process (readlink), and each
# directory resolved one more (cd -P in a command substitution). PH_HOPS counts the hops of the whole command.
phys() {
  ph_head="$1"
  ph_tail=""
  while [ -n "$ph_head" ] && [ ! -e "$ph_head" ] && [ ! -L "$ph_head" ]; do
    case "$ph_head" in
      */*) ;;
      *) break ;;
    esac
    ph_tail="/${ph_head##*/}$ph_tail"
    ph_head="${ph_head%/*}"
  done
  [ -n "$ph_head" ] || ph_head=/
  ph_n=0
  ph_base="$ph_head"
  while [ "$ph_n" -lt 40 ]; do
    # More than 8 symlink hops is read as inside .git: each hop is a process, and the guard has a time limit.
    if [ "$ph_n" -gt 8 ]; then PHYS_R='?unreadable'; return 0; fi
    if [ -L "$ph_base" ]; then
      command -v readlink >/dev/null 2>&1 || { PHYS_R='?unreadable'; return 0; }
      PH_HOPS=$((PH_HOPS + 1))
      if [ "$PH_HOPS" -gt "$PH_MAX" ]; then PHYS_R='?budget'; return 0; fi
      ph_lt="$(readlink "$ph_base")"
      case "$ph_lt" in
        /*) ph_base="$ph_lt" ;;
        *) ph_base="${ph_base%/*}/$ph_lt" ;;
      esac
      ph_n=$((ph_n + 1))
      continue
    fi
    if [ -d "$ph_base" ]; then
      ph_base="$(cd -P "$ph_base" 2>/dev/null && pwd -P)" || ph_base="$ph_head"
    else
      ph_pd="${ph_base%/*}"
      [ -n "$ph_pd" ] || ph_pd=/
      ph_pdp="$(cd -P "$ph_pd" 2>/dev/null && pwd -P)" || ph_pdp="$ph_pd"
      ph_pb="${ph_base##*/}"
      ph_base="${ph_pdp%/}/$ph_pb"
      [ -L "$ph_base" ] && { ph_n=$((ph_n + 1)); continue; }
    fi
    break
  done
  PHYS_R="$ph_base$ph_tail"
}
PH_HOPS=0
PH_MAX=128

# same_as_git_file <path> <git dir>: 0 when path is the same file (test -ef: the same device and inode, which is what a
# hard link is) as the config file of the git dir or one of its hooks.
same_as_git_file() {
  if [ -e "$2/config" ] && [ "$1" -ef "$2/config" ]; then return 0; fi
  set +f
  for sg_h in "$2"/hooks/*; do
    if [ -f "$sg_h" ] && [ "$1" -ef "$sg_h" ]; then
      set -f
      return 0
    fi
  done
  set -f
  return 1
}

# hard_linked_git <absolute path>: 0 when path is an existing regular file that is the same file as .git/config or a
# hook of the nearest repository above it, or of the nearest repository above the working directory CWD, or as a
# global git config file (~/.gitconfig, $XDG_CONFIG_HOME/git/config or ~/.config/git/config, /etc/gitconfig). A hard
# link names no .git and passes every path test, so the file itself is compared. Each walk stops at the first
# directory that holds a .git directory, and after 200 levels.
hard_linked_git() {
  [ -f "$1" ] || return 1
  for hl_start in "${1%/*}" "$CWD"; do
    hl_d="$hl_start"
    hl_n=0
    while [ "$hl_n" -lt 200 ]; do
      if [ -d "$hl_d/.git" ]; then
        same_as_git_file "$1" "$hl_d/.git" && return 0
        break
      fi
      [ -n "$hl_d" ] || break
      hl_d="${hl_d%/*}"
      hl_n=$((hl_n + 1))
    done
  done
  for hl_g in "$HOME/.gitconfig" "${XDG_CONFIG_HOME:-$HOME/.config}/git/config" /etc/gitconfig; do
    if [ -e "$hl_g" ] && [ "$1" -ef "$hl_g" ]; then return 0; fi
  done
  return 1
}

# in_git <path>: 0 when path, read against the working directory CWD, has a .git component lexically (. and ..
# resolved), physically (symlinks followed), or physically after the lexical resolution; when it is a hard link to
# .git/config, a hook or a global git config file; or when it is too long to resolve (over 4096 bytes or 128
# components) or the command has used up its symlink budget (PH_MAX hops in all), so the work stays bounded. 1
# otherwise. IG_WHY is set to the reason, as the rest of a sentence that starts "the path", for the cases that are not
# a .git path (too long, over the symlink budget, hard link); it is empty otherwise. Runs in the calling shell: it
# starts a process only for cd -P and readlink inside phys.
in_git() {
  ig="$1"
  IG_WHY=""
  case "$ig" in
    "~") ig="$HOME" ;;
    "~/"*) ig="$HOME/${ig#\~/}" ;;
  esac
  case "$ig" in
    /*) ;;
    *) ig="$CWD/$ig" ;;
  esac
  if [ "${#ig}" -gt 4096 ]; then
    IG_WHY="is longer than 4096 bytes, which is more than the guard will resolve; use a shorter path"
    return 0
  fi
  ig_ifs="$IFS"
  IFS=/
  set -- $ig
  IFS="$ig_ifs"
  if [ "$#" -gt 128 ]; then
    IG_WHY="has more than 128 components, which is more than the guard will resolve; use a shorter path"
    return 0
  fi
  norm "$ig"
  ign="$NORM_R"
  has_git_comp "$ign" && return 0
  igp=""
  for cand in "$ig" "$ign"; do
    # The lexical form is the same path when the given one has no . or .. in it; resolving it twice adds processes only.
    [ "$cand" = "$ign" ] && [ "$ig" = "$ign" ] && [ -n "$igp" ] && break
    phys "$cand"
    igp="$PHYS_R"
    case "$igp" in
      '?unreadable') return 0 ;;
      '?budget')
        IG_WHY="goes through more symlinks than the guard follows for one command ($PH_MAX in all), which is more than it will check; run the work in smaller commands"
        return 0 ;;
    esac
    has_git_comp "$igp" && return 0
  done
  # The hard-link check walks up from the path to the nearest repository. It runs on the lexical path and on the
  # physical one, since through a symlinked directory the repository above the two can differ.
  if hard_linked_git "$ign" || { [ "$igp" != "$ign" ] && hard_linked_git "$igp"; }; then
    IG_WHY="is a hard link to .git/config, a git hook or a global git config file (the same file under a second name), so a write to it changes what git reads or runs"
    return 0
  fi
  return 1
}

# The scanner for a Bash command. One awk program, reading the command from standard input (not the environment, which
# has a size limit) and the working-directory flag from the environment variable CWDGIT (1 when .cwd is inside a .git
# directory). It prints lines of these kinds, and always ends a finished run with OK:
#   D<TAB>reason   the command is refused (the run ends there, without OK)
#   P<TAB>word     a target of a write-capable command or of an output redirect (checked for symlinks by the shell)
#   S<TAB>word     a source that the command links to or moves (cp -l, cp -s, install -l, rsync --link-dest, mv)
#   C<TAB>word     the target of a cd or pushd
#   W<TAB>1        the command writes something (a write-capable command, or a redirect that is not a /dev sink)
#   OK             the scan finished; without it the caller treats the run as failed
# The program is held in single quotes, so it contains no single quote (\047 stands for one, and no comment may use an
# apostrophe).
AWK_WG='
function found(msg) { print "D\t" msg; exit }
function base(x) { sub(/.*\//, "", x); return x }

# joinc(s): s with each backslash-newline removed, as the shell does before it reads words.
function joinc(s) { gsub(/\\\n/, "", s); return s }

# lowq(s): the text the shell would pass, lower case: line continuations joined, $ before a quote dropped, quotes and
# backslashes removed. Every trigger test reads this, so g"it" and .g\it are read as written by the shell.
function lowq(s) {
  s = joinc(s)
  gsub(/\$[\047"]/, "", s)
  gsub(/[\047"\\]/, "", s)
  return tolower(s)
}

# unq(s): the text the shell would pass for one skeleton word. Quote markers become the quoted text. The shell reads a
# leading ~ as a tilde prefix only when no character of the prefix is quoted or escaped; the prefix runs up to the
# first unquoted slash, or to the end of the word. So \~/x, ~\/x, ~"/x" and "~"/x all write ./~..., not HOME: such a
# word that then starts with ~ is returned as ./~... so the caller reads a relative path and not HOME. A quote after
# the first unquoted slash (~/"x") leaves the prefix unquoted, so that word is still HOME.
function unq(s,   out, p, q, lead, pre, e) {
  pre = s
  e = index(pre, "/")
  if (e > 0) pre = substr(pre, 1, e - 1)
  lead = (index(pre, "\001") > 0)
  out = ""
  while ((p = index(s, "\001")) > 0) {
    q = index(s, "\002")
    if (q < p) break
    out = out substr(s, 1, p - 2) QT[substr(s, p + 1, q - p - 1)]
    s = substr(s, q + 1)
  }
  out = out s
  if (lead && substr(out, 1, 1) == "~") out = "./" out
  return out
}

# qdyn(s): true when a double-quoted part of the word holds an expansion ($).
function qdyn(s,   p, q, idx) {
  while ((p = index(s, "\001")) > 0) {
    q = index(s, "\002")
    if (q < p) break
    idx = substr(s, p + 1, q - p - 1)
    if (QD[idx] && QT[idx] ~ /[$]/) return 1
    s = substr(s, q + 1)
  }
  return 0
}

# dynword(s): the skeleton word s holds an expansion, quoted or not. What it expands to is unknown.
function dynword(s) { return (s ~ /[$]/ || qdyn(s)) }

# globword(s): the skeleton word s holds an unquoted glob character.
function globword(s) { return (s ~ /[*?\[]/) }

# xqexp(s): the skeleton word s holds a double-quoted part with a $ or a backtick in it, a part whose text is unknown. It
# stays one word, so it cannot split, but it can start with - when it is the first part of the word. Params: s, the
# skeleton word. Returns 1 or 0. Side effects: none.
function xqexp(s,   p, q, idx) {
  while ((p = index(s, "\001")) > 0) {
    q = index(s, "\002")
    if (q < p) break
    idx = substr(s, p + 1, q - p - 1)
    if (QD[idx] && QT[idx] ~ /[$`]/) return 1
    s = substr(s, q + 1)
  }
  return 0
}

# xlead(s): the first character of the skeleton word s, once its quotes are removed, comes from a glob or an expansion: s
# starts with an unquoted *, ?, [, $ or backtick, or with a double-quoted part that starts with a $ or a backtick (empty
# quoted parts, "" and the like, are skipped). Such a word can expand to a word that starts with -. Params: s, the skeleton
# word. Returns 1 or 0. Side effects: none.
function xlead(s,   q, idx, t) {
  while (s != "") {
    if (substr(s, 1, 2) == "Q\001") {
      q = index(s, "\002")
      if (q == 0) return 1
      idx = substr(s, 3, q - 3)
      t = QT[idx]
      if (t == "") { s = substr(s, q + 1); continue }
      # "$HOME" and "$HOME/..." start with the home directory, an absolute path: not a lead expansion. A HOME set in the
      # same command is refused by the HOME rule, so the value read here is the one in the environment.
      if (QD[idx] && t ~ /^[$][{]?HOME[}]?(\/|$)/) return 0
      return (QD[idx] && substr(t, 1, 1) ~ /[$`]/) ? 1 : 0
    }
    return (substr(s, 1, 1) ~ /[*?\[$`]/) ? 1 : 0
  }
  return 0
}

# xbrace(s): the skeleton word s holds an unquoted brace group with something in it ({t}, {-t}), a ${name} aside. With zsh
# BRACE_CCL on, {abc} expands to the characters a, b and c, so {t}link is tlink and -{t}link is -tlink. bash leaves it
# as it is. The empty {} is not a group. Params: s, the skeleton word. Returns 1 or 0. Side effects: none.
function xbrace(s) {
  gsub(/[$][{][^}]*[}]/, "", s)
  return (s ~ /[{][^}][^}]*[}]/)
}

# optword(raw, isval): why the skeleton word raw, standing before the end of options (--) of a command whose options the
# guard reads, may be or become an option, or several words, that the guard did not read. "" when it cannot. isval is 1
# for a word that is the value of the option before it (cp -t DIR, rg -e PATTERN): such a word is not an option itself,
# so only what splits it or makes several words of it counts. The cases, each a word the shell can turn into a word that
# starts with - (the guard reads a word as written, so what a glob or an expansion becomes is not seen):
#   - an unquoted $ or backtick anywhere in the word: the result is split into words, and one may start with - (cp x
#     dir/$f with f=" -thooklink"), also when it is not at the start;
#   - a glob that starts the word (*.md, ?x, [a]x), or that follows a leading - (-*, --p*, -t*): it can match a file named
#     like an option (a file named -thooklink, a file named --pre=sh);
#   - a brace group at the start of the word or after its - ({t}, -{t}link), which zsh reads as characters with BRACE_CCL on;
# and, for a word that is not a value:
#   - a double-quoted expansion at the start of the word ("$f", "${x}"), which can start with -;
#   - a - word that holds a quoted expansion ("-$x", -"$x"): the option letters are not read.
# A word that starts with ./ or / or a letter and holds a glob (./*.md, src/*.md) can only match names with the same start,
# and passes. Params: raw, the skeleton word; isval, 0 or 1. Returns the reason, or "". Side effects: none.
function optword(raw, isval,   u, c1) {
  u = unq(raw)
  c1 = substr(u, 1, 1)
  if (raw ~ /[$`]/) return "holds an unquoted expansion, which the shell splits into several words"
  if (globword(raw) && (xlead(raw) || c1 == "-")) return "is, or starts with, a glob that can match a name that starts with -"
  if ((c1 == "-" || c1 == "{") && xbrace(raw)) return "holds a brace group that zsh with BRACE_CCL on turns into an option"
  if (isval) return ""
  if (xlead(raw)) return "starts with an expansion that can start with -"
  if (c1 == "-" && xqexp(raw)) return "starts with - and holds an expansion, so its option letters are not read"
  return ""
}

# optvalnext(name, u): the literal option word u of the command name takes its value from the NEXT word (cp -t DIR, rg -e
# PATTERN, sort -k KEY). The letters come from SHORTVAL: the first one found in a cluster ends it, and the value is the
# next word only when that letter is the last one (-t DIR; -tDIR carries its value). The long options of LONGVAL, by full
# name and with no =, take the next word too. A command with no table has no value options here, so every word counts.
# Params: name, the command; u, the option word. Returns 1 or 0. Side effects: none.
function optvalnext(name, u,   vl, i, c) {
  if (u == "-" || u == "--" || u !~ /^-/) return 0
  if (u ~ /^--/) return (index(u, "=") == 0 && index(LONGVAL[name], " " substr(u, 3) " ") > 0) ? 1 : 0
  vl = SHORTVAL[name]
  for (i = 2; i <= length(u); i++) {
    c = substr(u, i, 1)
    if (index(vl, c) > 0) return (i == length(u)) ? 1 : 0
  }
  return 0
}

# optscan(name, w, from, nw): the words w[from..nw] of the command name, up to its --, are read for a word that may be an
# option made by a glob or an expansion (review 4.14 C-2, review 4.16 CR-2; operator decision of 2026-12-22 14:28 UTC: fail
# closed). The guard reads the options of these commands as written (cp -t DIR, the link options, rg --pre, sort
# --compress-program, curl -K, git grep -O), and a word that the shell turns into one of them is not seen. The word after an
# option that takes its value (optvalnext) is a value and not an option. After a literal -- every word is an operand.
# Side effect: found() ends the scan on a refusal.
function optscan(name, w, from, nw,   k, u, why, isv) {
  isv = 0
  for (k = from; k <= nw; k++) {
    u = unq(w[k])
    if (!isv && u == "--") return
    why = optword(w[k], isv)
    if (why != "")
      found(name " has a word (" u ") that " why " before --, so the shell may turn it into an option or into several words that the guard cannot read (cp -t DIR, the link options, rg --pre, sort --compress-program, curl -K, git grep -O and the like); the operator decided on 2026-12-22 14:28 UTC to refuse it. What passes: put -- before the words, or start the word with ./ or a path or a letter (cp -- *.md dir/, cp -- \"$f\" dir/, cp ./*.md dir/, cp src/*.md dir/), or quote an expansion that does not start the word (cp x \"dir/$f\")")
    isv = (!isv && optvalnext(name, u)) ? 1 : 0
  }
}

# longopt(u, full): u is a long option whose name is a prefix of full, as GNU getopt reads abbreviations.
function longopt(u, full,   n) {
  if (u !~ /^--/) return 0
  n = substr(u, 3)
  sub(/=.*/, "", n)
  return (n != "" && index(full, n) == 1)
}

# cluster(u, want, others): reads u as a cluster of short options (-vt.git/x, -ao, -o). Sets CA_FOUND to 1 when the
# letter want is in the cluster before any letter of others (the letters whose argument is the rest of the word, so
# what follows them is not a cluster). Then CA_VAL is the text attached after want, or CA_NEXT is 1 when nothing is
# attached and the value is the next word.
function cluster(u, want, others,   i, ch, rest) {
  CA_FOUND = 0; CA_VAL = ""; CA_NEXT = 0
  if (u !~ /^-[^-]/) return
  for (i = 2; i <= length(u); i++) {
    ch = substr(u, i, 1)
    if (ch == want) {
      CA_FOUND = 1
      rest = substr(u, i + 1)
      if (rest == "") CA_NEXT = 1
      else CA_VAL = rest
      return
    }
    if (index(others, ch) > 0) return
  }
}

# gitsub(w, cc, nw): the git subcommand of the git command word w[cc], or "" when the guard cannot name it. The global
# options before it are read: one in GITGARG skips the next word; one in GITGOPT, written NAME=VALUE, or -c with its
# value attached (-cNAME=VALUE, read as git -c elsewhere in the scanner) is skipped. Any other word that starts with -,
# and an expansion or a glob, mean the subcommand cannot be named (step 4.9). GSK is set to the index of the last word
# gitsub has read as a global option or the subcommand, so the -u check reads only the words after it.
function gitsub(w, cc, nw,   k, u) {
  for (k = cc + 1; k <= nw; k++) {
    GSK = k - 1
    if (dynword(w[k]) || globword(w[k])) return ""
    u = unq(w[k])
    if (u in GITGARG) { k++; continue }
    if (u in GITGOPT) continue
    if (u ~ /^--(git-dir|work-tree|namespace|config-env|super-prefix|exec-path|list-cmds)=/) continue
    if (u ~ /^-c./) continue
    if (u ~ /^-/ || u == "") return ""
    GSK = k
    return u
  }
  GSK = nw
  return ""
}

# gpoptw(u, gs): u names --receive-pack, --upload-pack or --exec for the git subcommand gs. In a GITFULL subcommand
# only the full name counts (with or without =VALUE); anywhere else every abbreviation of three characters or more.
# (Not named gitprog: the awk program already uses that name, and the clash made awk fail to read the program.)
function gpoptw(u, gs) {
  if (gs in GITFULL) return (u ~ /^--(receive-pack|upload-pack|exec)(=|$)/)
  return ((longopt(u, "receive-pack") || longopt(u, "upload-pack") || longopt(u, "exec")) && length(u) >= 3)
}

# xvalnext(cmd, u): 1 when the option word u, read for cmd (xargs, parallel, or a wrapper after them), takes the next
# word as its value; 0 when it takes none or carries its value (-I@, -n1, -0I@, --max-args=1); 2 for parallel -e, -i or -l
# with no value written with it, where the next word may be the value or the command (see the letter test below). The short letters of
# xargs are those of GNU findutils (flags 0 p r t x o; e, i and l take an optional value written with them; a, d, E, I,
# L, n, P and s take a value, the rest of the word or the next word). For parallel the letters are those the GNU
# parallel manual gives (flags 0 g k m p q r t u v x X; e, i and l optional; a, C, d, E, I, j, J, L, n, N, P, s and S
# take a value). A letter or long option the tables do not name takes the next word, which fails closed: a word read as
# a value never ends the search for the command word. A wrapper (env, nice, timeout and the rest) keeps the reading of
# step 4.11: its option takes the next word unless it holds an = or is one letter and digits (step 4.13, review 4.12
# W-C).
function xvalnext(cmd, u,   fl, vl, i, c) {
  if (cmd != "xargs" && cmd != "parallel") return (u !~ /=/ && u !~ /^-[A-Za-z][0-9]+$/)
  if (u ~ /^--/) {
    if (index(u, "=") > 0) return 0
    if (cmd == "xargs") return (u !~ /^--(null|no-run-if-empty|verbose|interactive|exit|open-tty|show-limits|eof|replace|max-lines|help|version)$/)
    return (u !~ /^--(null|keep-order|group|ungroup|line-buffer|verbose|quote|no-run-if-empty|dry-run|tag|progress|eta|bar|xargs|interactive)$/)
  }
  fl = (cmd == "xargs") ? "0prtxo" : "0gkmpqrtuvxX"
  vl = (cmd == "xargs") ? "adEILnPs" : "aCdEIjJLnNPsS"
  for (i = 2; i <= length(u); i++) {
    c = substr(u, i, 1)
    if (index(fl, c) > 0) continue
    # -e, -i and -l: an optional value written with the letter (-eEOF, -i{}, -l1). For xargs a separate word after a bare one
    # is never the value (glibc getopt takes an optional argument only when attached). For parallel it may be: its manual
    # writes -e[eof-str] and -l[recsize] attached but -i [replace-str] with a space, and parallel reads its options with Perl
    # Getopt::Long, which takes the next word as an optional value, as read here and not tested (step 3 of mission
    # 2026-12-22-brace-command-break, review 4.14 W-1). So a bare one ending a parallel word returns 2: the next word may be
    # its value, or the command, and the caller refuses the command line.
    if (index("eil", c) > 0) return (cmd == "parallel" && i == length(u)) ? 2 : 0
    if (index(vl, c) > 0) return (i == length(u))
    return 1
  }
  return (length(u) < 2)
}

# xreplstr(cmd, u, nxt): the replace string that the option word u sets for cmd (xargs or parallel), or "" when it sets none:
# -I STR (STR is the next word, nxt), -ISTR, -0ISTR, -i with or without a STR ({} when none), --replace and --replace=STR. The
# cluster is read letter by letter up to the first letter that takes a value (the same letters as xvalnext). The replace
# string is read so that rg or sort run through xargs -I can be refused when the string stands where an option can (step 3 of
# mission 2026-12-22-brace-command-break, review 4.14 W-2). Returns the string or "". Side effects: none.
function xreplstr(cmd, u, nxt,   i, c, rest, fl) {
  if (u ~ /^--/) {
    if (u == "--replace") return "{}"
    if (u ~ /^--replace=/) return substr(u, 11)
    return ""
  }
  fl = (cmd == "xargs") ? "0prtxo" : "0gkmpqrtuvxX"
  for (i = 2; i <= length(u); i++) {
    c = substr(u, i, 1)
    if (c == "I" || c == "i") {
      rest = substr(u, i + 1)
      if (rest != "") return rest
      return (c == "I") ? nxt : "{}"
    }
    if (index(fl, c) == 0) return ""
  }
  return ""
}

# has_gitcomp0(s): s, split at /, has a component equal to .git, or names a git config file outside a repository: a last
# component of .gitconfig, a path ending in git/config (~/.config/git/config, $XDG_CONFIG_HOME/git/config) or in
# etc/gitconfig. The text is already lower case. The config files matter because core.hooksPath set there applies to
# every repository.
function has_gitcomp0(s,   n, t, k) {
  n = split(s, t, "/")
  for (k = 1; k <= n; k++) if (t[k] == ".git") return 1
  while (n > 0 && t[n] == "") n--
  if (n >= 1 && t[n] == ".gitconfig") return 1
  if (n >= 2 && t[n] == "config" && t[n - 1] == "git") return 1
  if (n >= 2 && t[n] == "gitconfig" && t[n - 1] == "etc") return 1
  return 0
}

# has_gitcomp(s): s, split at /, names a .git component or a git config file (any letter case). Text after an = counts
# too, so of=.git/x and --git-dir=.git are seen, and so does a path attached to a short option (-o.git/x, -sIo.git/x).
function has_gitcomp(s,   e, t) {
  s = tolower(s)
  e = index(s, "=")
  if (e > 0 && has_gitcomp(substr(s, e + 1))) return 1
  if (has_gitcomp0(s)) return 1
  t = s
  if (sub(/^-[a-z0-9]+/, "", t) && has_gitcomp0(t)) return 1
  return 0
}

# unquoted(s): s with its single-quoted and double-quoted text removed, and each backslash pair removed, so that a test
# for a brace expansion reads only text the shell would expand. A double-quoted part that holds a command substitution
# ($( or a backtick) is kept, since the shell expands what is inside it.
function unquoted(s,   n, i, ch, st, out, reg) {
  n = length(s); st = 0; out = ""; reg = ""
  for (i = 1; i <= n; i++) {
    # A run of ordinary characters is taken whole (one append, not one per character).
    if (st == 0 && match(substr(s, i, 512), /^[^\\\047"]+/)) { out = out substr(s, i, RLENGTH); i += RLENGTH - 1; continue }
    ch = substr(s, i, 1)
    if (st == 1) { if (ch == "\047") st = 0; continue }
    if (st == 2) {
      if (ch == "\"") { st = 0; if (index(reg, "$(") > 0 || index(reg, "`") > 0) out = out reg; reg = ""; continue }
      if (ch == "\\") { i++; continue }
      reg = reg ch
      continue
    }
    if (ch == "\\") { i++; continue }
    if (ch == "\047") { st = 1; continue }
    if (ch == "\"") { st = 2; reg = ""; continue }
    out = out ch
  }
  if (st == 2) out = out reg
  return out
}

# brace_expands(s): true when the unquoted text of s holds a { that is followed later by a , or .. and then later by a
# }. Same test as gh-guard.sh: it does not model the grammar, so it reads more than the shell expands and never less.
function brace_expands(s,   p, r) {
  s = unquoted(s)
  gsub(/\n/, " ", s)
  # Linear: the first { is the best start, the first , or .. after it the best middle, and any } after that ends it. A
  # single regex for the whole shape is quadratic on a text full of { characters.
  p = index(s, "{")
  if (p == 0) return 0
  s = substr(s, p + 1)
  if (!match(s, /,|[.][.]/)) return 0
  r = substr(s, RSTART + RLENGTH)
  return (index(r, "}") > 0)
}

# class_end(t): the position of the ] that closes a bracket expression whose text t starts after the [, or 0 when it
# has none. A leading ! or ^ and a leading ] belong to the set, and the POSIX elements [:name:] [.x.] [=x=] are
# skipped whole.
function class_end(t,   k, ch, e, tp, ln) {
  ln = length(t)
  k = 1
  if (substr(t, k, 1) ~ /[!^]/) k++
  if (substr(t, k, 1) == "]") k++
  while (k <= ln) {
    ch = substr(t, k, 1)
    tp = substr(t, k + 1, 1)
    if (ch == "[" && tp ~ /[:.=]/) {
      e = index(substr(t, k + 2), tp "]")
      if (e > 0) { k += e + 3; continue }
    }
    if (ch == "]") return k
    k++
  }
  return 0
}

# class_has(cls, ch): the bracket expression body cls (without its brackets) matches the one character ch. Matched by
# hand, with no regular expression built from the text. A range with its ends the wrong way round matches nothing, as
# in the shell. A POSIX element ([:alpha:]) reads as matching anything: more than it says, so it errs toward refusing.
function class_has(cls, ch,   neg, ln, i, a, b, m, tp, e) {
  neg = 0
  if (substr(cls, 1, 1) ~ /[!^]/) { neg = 1; cls = substr(cls, 2) }
  ln = length(cls); m = 0; i = 1
  while (i <= ln) {
    a = substr(cls, i, 1)
    tp = substr(cls, i + 1, 1)
    if (a == "[" && tp ~ /[:.=]/) {
      e = index(substr(cls, i + 2), tp "]")
      if (e > 0) return 1
    }
    if (tp == "-" && i + 2 <= ln) {
      b = substr(cls, i + 2, 1)
      if ((ch >= a && ch <= b) || ch == a || ch == b) m = 1
      i += 3
      continue
    }
    if (a == ch) m = 1
    i++
  }
  return neg ? !m : m
}

# gm(p, s): the glob p matches the whole string s. * is any run, \007 (a group the guard could not read) is any run, ?
# one character, [...] a set. Matched by walking the pattern once and carrying the set of positions of s still reachable
# (s is the 4-character name .git, so the set has at most 5 members): work is linear in the length of p, with no
# backtracking, and no regular expression is built from p. The caller bounds the length of p.
function gm(p, s,   n, i, k, t, e, ls, cls, cur, nxt, ch) {
  ls = length(s)
  for (k = 0; k <= ls; k++) cur[k] = 0
  cur[0] = 1
  n = length(p)
  i = 1
  while (i <= n) {
    t = substr(p, i, 1)
    if (t == "*" || t == "\007") {
      for (k = 1; k <= ls; k++) if (cur[k - 1]) cur[k] = 1
      i++
      continue
    }
    cls = ""
    e = 0
    if (t == "[") e = class_end(substr(p, i + 1))
    if (e > 0) { cls = substr(p, i + 1, e - 1); i += e + 1 }
    else i++
    for (k = 0; k <= ls; k++) nxt[k] = 0
    for (k = 0; k < ls; k++) {
      if (!cur[k]) continue
      ch = substr(s, k + 1, 1)
      if (t == "?" || (e > 0 && class_has(cls, ch)) || (e == 0 && t == ch)) nxt[k + 1] = 1
    }
    for (k = 0; k <= ls; k++) cur[k] = nxt[k]
  }
  return cur[ls]
}

# glob_is_name(p, target): true when a component of the glob p could match the name target (".git"). A component
# that starts with * or ? does not match a name that starts with a dot in a default shell, so it is skipped; one
# that starts with a literal . or a [ set or an unreadable group (\007) is tested. A component over 200 characters, or
# a word with over 40 components, is read as matching.
function glob_is_name(p, target,   n, t, k, c, f) {
  p = tolower(unq(p))
  n = split(p, t, "/")
  if (n > 40) return 1
  for (k = 1; k <= n; k++) {
    c = t[k]
    if (c !~ /[*?\[]/ && index(c, "\007") == 0) continue
    f = substr(c, 1, 1)
    if (f == "*" || f == "?") continue
    if (length(c) > 200) return 1
    if (gm(c, target)) return 1
  }
  return 0
}

# glob_word(v): the word v (quotes already removed, groups already replaced by \007) is a glob that could match the name
# .git, on its own, after its first =, or after leading short-option letters. At most 300 glob words are read.
function glob_word(v,   e) {
  if (v !~ /[*?\[]/ && index(v, "\007") == 0) return 0
  nglob++
  if (nglob > 300) found("the command has more than 300 glob words, which is more than the guard will read; run the work in smaller commands")
  if (glob_is_name(v, ".git")) return 1
  e = index(v, "=")
  if (e > 0 && glob_is_name(substr(v, e + 1), ".git")) return 1
  if (sub(/^-[a-z0-9]+/, "", v) && glob_is_name(v, ".git")) return 1
  return 0
}

# glob_names_git(txt): true when a word of the command text txt is a glob that could match a .git component. Words are
# cut at blanks and ; | & < >. A ( that follows a word character opens a group (a zsh glob group or a bash extglob,
# @( ) +( ) ?( ) *( ) !( )), whatever it holds is read as any text, and the operator character before it is dropped, so
# .g(i)t and .g@(i)t read like .g*t. A group that is never closed cannot be judged and counts as a match. A ( at the
# start of a word is a subshell and cuts words as before.
function glob_names_git(txt,   s, n, i, ch, d, w, nt) {
  s = lowq(txt)
  gsub(/[\001-\006]/, "?", s)
  n = length(s); w = ""; d = 0; nt = 0
  for (i = 1; i <= n; i++) {
    # A run of word characters is taken whole (one append, not one per character).
    if (d == 0 && match(substr(s, i, 512), /^[^ \t\n;|&()<>]+/)) { w = w substr(s, i, RLENGTH); i += RLENGTH - 1; continue }
    ch = substr(s, i, 1)
    if (d > 0) {
      if (ch == "(") d++
      else if (ch == ")") { d--; if (d == 0) w = w "\007" }
      continue
    }
    if (ch == "(" && w != "") {
      if (w ~ /[@+!?*]$/) w = substr(w, 1, length(w) - 1)
      d = 1
      continue
    }
    if (ch ~ /[ \t\n;|&()<>]/) {
      if (w != "") {
        nt++
        if (nt > 4000) found("the command has more than 4000 words, which is more than the guard will read; run the work in smaller commands")
        if (glob_word(w)) return 1
      }
      w = ""
      continue
    }
    w = w ch
  }
  if (d > 0) return 1
  if (w != "" && glob_word(w)) return 1
  return 0
}

# findreach(tl, raw): the command holds a find action as a word (find_trigger has checked). True (1) when that action
# may reach find, so the command must be read in full; 0 only when it provably cannot. The narrowing is an allowlist and
# fails closed (review 4 C-1 and W-2). It returns 1 when the raw text holds anything that makes the word reading below
# differ from the shell, or that scan does not read as commands: a quote, a backslash, a backtick, a ( or ) (a
# substitution, a process substitution, a subshell, a glob qualifier, a function), or ${. Otherwise the text is cut into
# simple commands at ; | & and newline (not at the & or | of a redirect: >& <& >|), and it returns 1 unless every simple
# command is a FRSAFE command word with no VAR=value prefix. A redirect before the command word does not end the reading:
# the operator and its target are skipped (>/dev/null find, 2> f find, <<<x find, {fd}>f find), and a redirect whose
# operator or target the guard cannot read plainly (a ! as in zsh >!, a second < or >, no target) returns 1. Any other
# command word returns 1: find, a runner, a wrapper, a reserved word, an expansion, a glob, a path, and every name not
# on the list (fakeroot, prlimit, setpriv, zsh repeat and =find, gfind).
# Params: tl, the lower-case text (lowq); raw, the command text as sent. Returns 1 or 0. Side effects: none.
function findreach(tl, raw,   n, i, ch, pv, st) {
  if (index(raw, "\047") > 0 || raw ~ /["\\`()]/ || index(raw, "${") > 0) return 1
  n = length(tl); st = 1; pv = ""
  for (i = 1; i <= n; i++) {
    # A run of characters that cannot cut a command is taken whole.
    if (match(substr(tl, i, 512), /^[^\n;|&]+/)) { pv = substr(tl, i + RLENGTH - 1, 1); i += RLENGTH - 1; continue }
    ch = substr(tl, i, 1)
    # ch is a newline, ; | or &. A | or & right after < or > belongs to the redirect (>& <& >|) and does not cut.
    if (ch == "\n" || ch == ";" || (pv != ">" && pv != "<")) {
      if (frseg(substr(tl, st, i - st))) return 1
      st = i + 1
    }
    pv = ch
  }
  return frseg(substr(tl, st))
}

# frseg(t): the simple command t (see findreach) may reach find. Returns 0 when it has no command word, or its command
# word is in FRSAFE after any redirects before it; 1 for anything else. Params: t, the text. Side effects: none.
function frseg(t,   nw, w, k, u, r) {
  nw = split(t, w, /[ \t]+/)
  for (k = 1; k <= nw; k++) {
    u = w[k]
    if (u == "") continue
    if (u ~ /^([0-9]+|[{][a-z_][a-z0-9_]*[}])?[<>]/) {
      r = u
      sub(/^([0-9]+|[{][a-z_][a-z0-9_]*[}])?(<<<|<<-|<<|<>|<&|>&|>>|>[|]|<|>)/, "", r)
      if (r == "") { k++; if (k > nw) return 1; r = w[k]; if (r == "") return 1 }
      if (r ~ /[<>!|&]/) return 1
      continue
    }
    return !(u in FRSAFE)
  }
  return 0
}

# find_trigger(txt): the reason the command text txt must be read in full, or "" when it holds nothing the guard looks
# for. A find action or --output counts only as a word (find -name x-exec does not trigger). A find action counts unless
# findreach shows it cannot reach find; the raw checks of the fail-closed path do not read that far and still refuse any
# find action as a word (see raw_risky).
function find_trigger(txt,   s, tl) {
  s = joinc(txt)
  tl = lowq(txt)
  if (tl ~ /(^|[^a-z0-9_.-])(-[a-z0-9]+)?\.git($|[^a-z0-9_.-])/) return "it names a .git path"
  if (tl ~ /(^|[^a-z0-9_.-])(-[a-z0-9]+)?\.gitconfig($|[^a-z0-9_.-])|(^|\/)git\/config($|[^a-z0-9_.-])|(^|\/)etc\/gitconfig($|[^a-z0-9_.-])/) return "it names a git config file"
  if (tl ~ /hookspath|core\.hooks/) return "it names core.hooksPath"
  if (tl ~ /core\.[^ \t]*[$`*?\[{]/) return "it builds a core.* config key from an expansion"
  if (tl ~ /(^|[ \t;|&(])(config|-c)[ \t]+(-[^ \t]+[ \t]+)*[$`]/) return "a git config key comes from an expansion"
  # A backtick, a newline or a redirect next to the action word ends the word too (echo `find . -delete`).
  if (tl ~ /(^|[ \t\n;|&(`])-(exec|execdir|ok|okdir|delete|fprint|fprint0|fprintf|fls)($|[ \t\n;|&)`<>])/ && findreach(tl, txt)) return "it has a find action"
  # --output and its abbreviations down to --out, as a word or before an =. Other words that start --out (--outDir,
  # --outfile) are not git options and do not trigger, so npx tsc --outDir dist is not refused as a runner.
  if (tl ~ /(^|[ \t\n;|&(`])--out(p|pu|put)?($|[= \t\n;|&)`<>])/) return "it has --output"
  if (tl ~ /--(absolute-)?git-(dir|path|common-dir)|git_dir|git_common_dir/) return "it asks git for a .git path (--git-dir, --git-path, $GIT_DIR)"
  if (index(s, "$\047") > 0 && index(s, "\\") > 0) return "it has ANSI-C quoting with a backslash, which can spell .git"
  if (brace_expands(s)) return "it has a brace expansion, which can build .git"
  if (glob_names_git(txt)) return "it has a glob that could match .git"
  return ""
}

# refuse(what): the command is not written in the syntax the guard reads. A triggered command is refused. Any other
# command is not refused for its syntax: unread is set, and the scan carries on tolerantly (the caller reads the
# character as an ordinary one or as a separator) so that its write targets are still collected.
function refuse(what) {
  if (trig == "") { unread = 1; return }
  found("the command could plant a hook or write a protected thing (" trig ") and uses syntax the guard does not read (" what "); what passes is text in single quotes with no backslash, a body or message in a file (git commit -F <file>, gh --body-file), or the write run as its own plain command; a program in a file (awk -f prog.awk file) passes when the command line names none of the triggers")
}

# dollar_len(c, i): the length of the expansion at the $ at c[i] when the guard reads it ($name, $1, the one-character
# parameters, ${name}); 0 for anything else ($( ), $[ ], $ before a quote, ${...} with more than a name).
function dollar_len(c, i,   nx, rest, q) {
  nx = substr(c, i + 1, 1)
  if (nx ~ /[A-Za-z_0-9?@*!#$-]/) return 2
  if (nx == "{") {
    rest = substr(c, i + 2, 260)
    q = index(rest, "}")
    if (q > 0 && substr(rest, 1, q - 1) ~ /^[A-Za-z_][A-Za-z0-9_]*$/) return q + 2
  }
  return 0
}

# cplxexp(c, i): the $ at c[i] starts an expansion the guard does not read. Records it for the setter rule (rule 2 at
# the end of BEGIN) by what it can assign:
#   - $(( )) and $[ ]: arithmetic, which assigns integers (with v=HOME, $(( $v = 1 )) sets HOME to 1). setany.
#   - ${...} whose body holds = ! ( $ or a backtick, or has no closing brace: it can assign a string (${x:=v}, ${!v:=v},
#     a zsh flag such as ${(P)v}) or holds a nested expansion the guard does not read. setname.
#   - ${...} with an offset or a subscript (${x:N}, ${a[N]}, a zsh modifier ${x:h}): arithmetic. setany.
#   - ${...} that only reads a value (${#x}, ${x%y}, ${x##y}, ${x/a/b}, ${x:-y}, ${x^^}, ${x,,} with no nested
#     expansion in it): nothing.
# A command substitution $( ) runs in a subshell and sets nothing here, so it is not recorded.
# Params: c, the command text; i, the index of the $. Returns nothing. Side effects: setany or setname.
function cplxexp(c, i,   nx, q, body, shown) {
  nx = substr(c, i + 1, 1)
  if (substr(c, i + 1, 2) == "((") { setany("arithmetic in $(( ))"); return }
  if (nx == "[") { setany("arithmetic in $[ ]"); return }
  if (nx != "{") return
  q = index(substr(c, i + 2, 4096), "}")
  if (q == 0) { setname("a ${ with no closing brace"); return }
  body = substr(c, i + 2, q - 1)
  if (body ~ /^#?([A-Za-z_][A-Za-z0-9_]*|[0-9]+|[@*#?$!-])$/) return
  # A [ or a backslash is tested with index, not inside a bracket expression, where [= and [: have a meaning of their own.
  if (index(body, "[") == 0 && index(body, "\\") == 0 && body ~ /^([A-Za-z_][A-Za-z0-9_]*|[0-9]+|[@*])(%%?|##?|\/\/?|\^\^?|,,?|:?[-+?])[^$`(){}=!:]*$/) return
  # The body is shown in the refusal, on one line and at most 40 characters long.
  shown = substr(body, 1, 40)
  gsub(/[\n\t]/, " ", shown)
  if (body ~ /[=!($`]/) { setname("${" shown "} (it can assign a string, or holds a nested expansion)"); return }
  setany("arithmetic in ${" shown "} (an offset or a subscript)")
}

# setany(what): the command holds a setter of any kind (rule 2 at the end of BEGIN): something that can set a variable
# whose name the guard does not read, whether by name, by running code or by arithmetic. what names it for the refusal;
# the first one found is kept. Side effects: the globals nsetter and swhy.
function setany(what) {
  if (!nsetter) swhy = what
  nsetter = 1
}

# setname(what): the command holds a name setter (rule 2): a builtin or an expansion that sets a variable named by text
# the guard does not read, without running code (read "$v", printf -v "$v", declare -n, ${!v:=x}). A name setter is a
# setter of any kind too. Side effects: the globals nname and nwhy, and those of setany.
function setname(what) {
  setany(what)
  if (!nname) nwhy = what
  nname = 1
}

# tilderes(what): the guard resolves a ~ word (a write or redirect target, a link or move source, a cd target, a path
# word of a git subcommand that writes) through HOME or PWD in its own environment. what names it for the refusal.
# Side effects: the globals tres and rwhy.
function tilderes(what) {
  if (!tres) rwhy = what
  tres = 1
}

# cdvar(what): the command has a cd or pushd that reads a variable or the directory stack (a bare cd, cd -, cd -N or
# +N, a cd with two directory words, a cd to an expansion or glob). Side effects: the globals cdenv and cvwhy.
function cdvar(what) {
  if (!cdenv) cvwhy = what
  cdenv = 1
}

# cdvopt(what): the command may turn on bash cdable_vars or zsh cdablevars by a route whose option name the guard
# cannot read in the text (an expansion or a glob where the name would be, the zsh -T letter, an assignment to the zsh
# options array). what names it for the refusal; the first one found is kept. Side effect: the global cdvwhy.
function cdvopt(what) {
  if (cdvwhy == "") cdvwhy = what " (it may turn on cdable_vars)"
}

# litset(name, cc, nw): the setter builtin name, the command word at w[cc], sets only the names its words show. True
# when every later word of the simple command is one of:
#   - an operand whose name part (the text before the first =, or before += , or the whole word) is a plain identifier
#     written with no quote, backslash, expansion or glob (X, X=value, X+=value; the value is not read, since it
#     cannot change which name is set);
#   - --, after which every word is an operand;
#   - an option cluster whose letters are all in LITOPT[name]; for read, a letter in LITARG takes an argument (the
#     rest of the cluster, or the next word), which must hold no expansion or glob, and -a takes a plain identifier.
# The names such a command sets are exactly the words it shows, and rule 1 judges those for HOME, PWD and OLDPWD.
# Anything else (an expansion in a name, declare -n, declare -i, an unknown option, zsh read -A) is not plain, and the
# builtin is a name setter. This is an allowlist: a form not described here is never plain.
# Params: name, the builtin; w, the words of the simple command (skeleton form); cc, the index of the builtin in w; nw,
# the number of words. Returns 1 or 0. Side effects: none.
function litset(name, w, cc, nw,   k, u, raw, ops, p, ch, pend, nm) {
  if (!(name in LITOPT)) return 0
  ops = 1; pend = ""
  for (k = cc + 1; k <= nw; k++) {
    raw = w[k]
    if (raw == "") continue
    # An option, an option argument or a name part with an expansion or a glob is not plain. A value may hold one: it
    # cannot change which name is set, and an expansion in it that assigns is recorded on its own (cplxexp).
    nm = raw
    sub(/\+?=.*/, "", nm)
    if (dynword(nm) || globword(nm)) return 0
    u = unq(raw)
    if (pend != "") {
      if (pend == "a" && u !~ /^[A-Za-z_][A-Za-z0-9_]*$/) return 0
      pend = ""
      continue
    }
    if (ops && u == "--") { ops = 0; continue }
    if (ops && u ~ /^-/) {
      if (raw != u) return 0
      for (p = 2; p <= length(u); p++) {
        ch = substr(u, p, 1)
        if (index(LITOPT[name], ch) > 0) continue
        if (name == "read" && index(LITARG, ch) > 0) {
          if (p < length(u)) {
            if (ch == "a" && substr(u, p + 1) !~ /^[A-Za-z_][A-Za-z0-9_]*$/) return 0
            break
          }
          pend = ch
          break
        }
        return 0
      }
      continue
    }
    nm = raw
    sub(/\+?=.*/, "", nm)
    if (nm !~ /^[A-Za-z_][A-Za-z0-9_]*$/) return 0
  }
  return 1
}

# brace_len(c, i): the length to take at an expansion the guard does not read, in a tolerant scan: all of ${...} up to its
# closing brace when there is one, so that the # in ${#x} is not read as the start of a comment, else 1.
function brace_len(c, i,   q) {
  if (substr(c, i + 1, 1) != "{") return 1
  q = index(substr(c, i + 2, 4096), "}")
  if (q > 0) return q + 2
  return 1
}

# strip_redirs(s): removes the redirections from the skeleton with their targets, and records each output
# redirection target in RTG[1..nrt] (skeleton form). Output redirections are >, >>, >|, >&file, &>, &>>, <> and the zsh
# clobber forms >! >>! >>| &>! &>>! ; input redirections and descriptor copies (>&2, >&-) are removed and not
# recorded. The array is RTG, not RT: RT is a gawk built-in scalar, and using it as an array is a fatal error in gawk.
# A leading digit is a descriptor only as a whole word (a1>x is the word a1), as in gh-guard.sh.
function strip_redirs(s,   st, ln, d, m, op, tg) {
  while (match(s, /(&>>[!|]?|&>[!|]?|>>[!|]?|>&|>[!|]?|<&|<>|<)[ \t]*[^ \t;|&()\n]*/)) {
    st = RSTART; ln = RLENGTH
    nsr++
    if (nsr > 1500) found("the command has more than 1500 redirects, which is more than the guard will read; run the work in smaller commands")
    m = substr(s, st, ln)
    # The descriptor digits just before the operator (2>file) belong to the redirect only when they are a whole word; the
    # digits are looked for backwards from the operator, so a long run of digits is not rescanned from every start.
    d = 0
    while (st - d > 1 && substr(s, st - d - 1, 1) ~ /[0-9]/) d++
    if (d > 0 && st - d > 1 && substr(s, st - d - 1, 1) !~ /[ \t;|&\n]/) d = 0
    if (d > 0) { st -= d; ln += d }
    op = "<"
    if (match(m, /^(&>>[!|]?|&>[!|]?|>>[!|]?|>&|>[!|]?|<&|<>|<)/)) op = substr(m, 1, RLENGTH)
    tg = substr(m, length(op) + 1)
    sub(/^[ \t]+/, "", tg)
    # A brace in a redirect target is a character of the file name (echo x > {), never the group keyword.
    gsub(/\003/, "{", tg)
    gsub(/\004/, "}", tg)
    if (op != "<" && op != "<&" && !(op == ">&" && tg ~ /^([0-9]+|-)$/)) {
      nrt++
      if (nrt > 500) found("the command has more than 500 output redirects, which is more than the guard will read; run the work in smaller commands")
      RTG[nrt] = tg
    }
    s = substr(s, 1, st - 1) " " substr(s, st + ln)
  }
  return s
}

# devsink(t): the plain text t is a /dev sink that writes nothing a hook could use.
function devsink(t) { return (t == "/dev/null" || t == "/dev/stderr" || t == "/dev/stdout" || t == "/dev/tty") }

# addpath(word): the shell resolves this write target through symlinks. It is recorded once per word. A word holding
# a newline cannot be sent on one line and is refused.
function addpath(u) {
  if (index(u, "\n") > 0) found("a write target holds a newline, which the guard cannot read")
  if (u == "" || (u in SEEN)) return
  if (np >= 40) found("the command names more than 40 write targets, which is more than the guard will check one by one; run the work in smaller commands")
  SEEN[u] = 1; np++; PATHS[np] = u
}

# tildeword(raw): the skeleton word raw holds an unquoted ~ at its start, or right after an = or a : anywhere in it. A
# quoted or escaped ~ is inside a quote marker in the skeleton, so it is not seen here.
function tildeword(raw) { return (raw ~ /(^|[=:])~/) }

# eqtilde(raw, what): refuses the skeleton word raw when it holds an unquoted ~ right after an = or a : (--opt=~/x,
# dd of=~/x, b=~/x, x:~/y). Bash expands such a tilde in some words and not in others (an assignment-like word, a
# word after a colon, a --opt=value word that is not an assignment), and which one it is depends on the command and the
# shell options. The guard does not decide; it refuses every write target, link or move source and cd target that
# has one. A quoted ~ after the = (--opt=QUOTED ~/x) is a literal and passes.
function eqtilde(raw, what) {
  if (raw ~ /[=:]~/)
    found(what " (" unq(raw) ") with an unquoted ~ right after an = or a : in the word. The shell may expand that tilde to HOME or to another folder, or may leave it as text, depending on the command, and the guard does not decide which; spell the path out in full, or quote the ~ if it is meant literally")
}

# homename(u): the unquoted text u of one word names HOME, PWD or OLDPWD literally, as something the command may set: a
# word that starts with the name and then = or += or [ (HOME=x, export HOME=x, PWD[0]=x, a quoted export "HOME=x"),
# the bare name as the whole word (for HOME in, read HOME, printf -v HOME, unset HOME, getopts x HOME, mapfile HOME;
# also echo HOME, which over-refuses), or -vHOME. A quoted word is the bare name only when the whole word is the name,
# so git commit -m QUOTED-HOME-TEXT is not. A name set through a name the guard cannot read (printf -v "$v", declare
# -n r=HOME, eval QUOTED-CODE) is not judged here: the setter rule at the end of BEGIN refuses every command that can
# do that, whatever name it sets.
# Returns: 1 when the word names one of the three, else 0. Side effects: none.
function homename(u) {
  return (u ~ /^(HOME|PWD|OLDPWD)(\+?=|\[|$)/ || u ~ /^-v(HOME|PWD|OLDPWD)(\[|$)/)
}

# wtarget(u, raw): one candidate write target, plain text u and skeleton word raw. Refused when it names a .git
# component, or when it holds an expansion or glob in a command that names .git (it may expand to a .git path).
function wtarget(u, raw) {
  if (tildeword(raw)) tilderes("a write or redirect target (" u ")")
  eqtilde(raw, "a write-capable command or redirect has a target")
  if (has_gitcomp(u)) found("a write-capable command has a target with a .git component or a git config file name (" u "), which could plant a git hook or set core.hooksPath")
  if (trig != "" && (dynword(raw) || globword(raw)))
    found("a write-capable command has an expansion or glob in a word (" u ") in a command the guard reads in full because " trig ", so the target cannot be read and may be a .git path")
  addpath(u)
}

# outtarget(u, raw): a write target of a command that writes only through an option (sort -o, tree -o, uniq OUT).
function outtarget(u, raw) {
  if (devsink(u)) return
  wrote = 1
  wtarget(u, raw)
}

# addsrc(u): a link or move source, sent to the shell as an S line for the physical and hard-link checks (a source that
# is a symlink into .git, or the same file as .git/config or a hook, is refused there). Recorded once per word.
function addsrc(u) {
  if (index(u, "\n") > 0) found("a link or move source holds a newline, which the guard cannot read")
  if (u == "" || (u in SSEEN)) return
  if (ns >= 40) found("the command names more than 40 link or move sources, which is more than the guard will check one by one; run the work in smaller commands")
  SSEEN[u] = 1; ns++; SRCS[ns] = u
}

# linksrc(cmd, u, raw): u (skeleton word raw) is a source that cmd links to (cp -l, cp -s, install -l, rsync --link-dest)
# or moves (mv). A link to a file in .git is a second name for it: cp -rl .git gl, then cp myconf gl/config, rewrites
# .git/config through a path that names no .git. A move out of .git changes the git directory, and moving a tree of
# hard links (d/.git to d/x) carries such a second name out. So the source is judged as a target is: refused when it
# names .git or a git config file, refused when it is an expansion or glob in a command read in full, and sent to the
# shell for the symlink and hard-link checks.
function linksrc(cmd, u, raw) {
  if (tildeword(raw)) tilderes("a " cmd " link or move source (" u ")")
  eqtilde(raw, cmd " has a link or move source")
  if (has_gitcomp(u)) {
    if (cmd == "mv") found("mv has a source in a .git directory or a git config file (" u "); moving it changes the git directory, or carries a hard link to a file there out to a name the guard does not read. mv outside .git is allowed")
    found(cmd " makes a link to a source in a .git directory or a git config file (" u "), and a write through that link changes the file git reads or runs; a copy without -l, -s, --link or --symbolic-link (cp .git/HEAD x) is allowed")
  }
  if (trig != "" && (dynword(raw) || globword(raw)))
    found(cmd " has an expansion or glob in a link or move source (" u ") in a command the guard reads in full because " trig ", so the source cannot be read and may be a .git path")
  addsrc(u)
}

# linkopt(cmd, u): the word u is an option that makes cmd create a link to its source instead of a copy: for cp, -l, -s
# (also inside a cluster such as -rl), --link and --symbolic-link (and their abbreviations); for install, -l (BSD
# install, -l linkflags).
function linkopt(cmd, u) {
  if (cmd == "cp") {
    if ((longopt(u, "link") || longopt(u, "symbolic-link")) && length(u) >= 3) return 1
    cluster(u, "l", "St")
    if (CA_FOUND) return 1
    cluster(u, "s", "St")
    if (CA_FOUND) return 1
  }
  if (cmd == "install") {
    cluster(u, "l", "mogSBfhNTt")
    if (CA_FOUND) return 1
  }
  return 0
}

# envdecode(s): the string env -S would run, with its escapes decoded as env does: \_ is a blank, \t \n \r \f \v the
# control characters, \" \047 \\ \$ \# the character itself, and \c ends the string. Any other backslash pair is kept.
function envdecode(s,   out, i, n, ch, nx) {
  out = ""; n = length(s)
  for (i = 1; i <= n; i++) {
    ch = substr(s, i, 1)
    if (ch != "\\") { out = out ch; continue }
    i++
    nx = substr(s, i, 1)
    if (nx == "_") out = out " "
    else if (nx == "t") out = out "\t"
    else if (nx == "n") out = out "\n"
    else if (nx == "r") out = out "\r"
    else if (nx == "f") out = out "\f"
    else if (nx == "v") out = out "\v"
    else if (nx == "c") break
    else if (nx == "\"" || nx == "\047" || nx == "\\" || nx == "$" || nx == "#") out = out nx
    else out = out "\\" nx
  }
  return out
}

# enqueue(t): the text t is a command to be read as well (the string after env -S). It is decoded as env decodes it, and
# its trigger is worked out on its own text: the outer command may show no .git (env -S cp\_x\_.git/hooks/y) while the
# string it builds does. At most 20 are read.
function enqueue(t,   d, tt) {
  nex++
  if (nex > 20) found("too many env -S strings to read")
  d = envdecode(t)
  tt = find_trigger(d)
  if (trig == "" && tt != "") trig = tt
  if (lowq(d) ~ /hookspath|core\.hooks/) hp = 1
  tl0 = tl0 " " lowq(d)
  EXQ[nex] = d
}

# cfgprog(k): the git config key k (blanks trimmed, lower case) names a setting that makes git run a program or read
# another config file. Section and variable names are not case sensitive in git, so the caller lowers k; a subsection is
# any text, so it is matched with .+ (which also covers a dot inside it). core.hooksPath and alias.* are refused by their
# own rules and are not listed here. One family per line, so that each has its own mutation control in the suite.
function cfgprog(k) {
  if (k ~ /^core[.](fsmonitor|sshcommand|pager|editor|askpass|gitproxy|alternaterefscommand)$/) return 1
  if (k ~ /^(diff[.]external|sequence[.]editor|interactive[.]difffilter|init[.]templatedir|include[.]path)$/) return 1
  if (k ~ /^(credential[.]helper|gpg[.]program|uploadpack[.]packobjectshook)$/) return 1
  if (k ~ /^(imap[.]tunnel|web[.]browser|help[.]browser|instaweb[.]httpd)$/) return 1
  if (k ~ /^pager[.][a-z0-9-]+$/) return 1
  if (k ~ /^includeif[.].+[.]path$/) return 1
  if (k ~ /^diff[.].+[.](textconv|command)$/) return 1
  if (k ~ /^filter[.].+[.](clean|smudge|process)$/) return 1
  if (k ~ /^merge[.].+[.]driver$/) return 1
  if (k ~ /^credential[.].+[.]helper$/) return 1
  if (k ~ /^gpg[.].+[.](program|defaultkeycommand)$/) return 1
  if (k ~ /^(difftool|mergetool)[.].+[.](cmd|path)$/) return 1
  if (k ~ /^(guitool|trailer)[.].+[.](cmd|command)$/) return 1
  if (k ~ /^(browser|man)[.].+[.](cmd|path)$/) return 1
  if (k ~ /^submodule[.].+[.]update$/) return 1
  if (k ~ /^remote[.].+[.](uploadpack|receivepack|vcs)$/) return 1
  if (k ~ /^tar[.].+[.]command$/) return 1
  if (k ~ /^sendemail[.](.+[.])?(smtpserver|tocmd|cccmd|sendmailcmd|headercmd)$/) return 1
  # protocol.allow and protocol.NAME.allow, whatever the value: protocol.ext.allow=always (or protocol.allow=always) turns on
  # the ext:: transport, which runs a program named in a remote URL, so a pre-allowed git fetch origin runs it.
  if (k ~ /^protocol[.](.+[.])?allow$/) return 1
  return 0
}

# cfgkey(k, how, chk): the text k is the name of a git config key that the command sets; how names the route (git -c,
# git --config-env, git clone --config, git config). Refused when the key names a program-running setting. With chk set, a
# key that holds an expansion or a glob is refused too, since it could be one; the caller clears chk for a word that the
# hooksPath rule (the key built from an expansion, in scan) has already judged, so that rule keeps its own message.
function cfgkey(k, how, chk,   kl) {
  sub(/^[ \t]+/, "", k)
  sub(/[ \t]+$/, "", k)
  if (chk && k ~ /[$`*?\[{]/)
    found(how " has a config key built from an expansion or glob (" k "), which could be a program-running setting such as core.pager or core.sshCommand; write the key out. " PROGPASS)
  kl = tolower(k)
  if (cfgprog(kl)) found(how " sets " k ", " PROGWHY " " PROGPASS)
}

# cfgarg(a, how, chk): the text a is NAME=VALUE (git -c, clone --config) or NAME=ENVVAR (--config-env); the key is the text
# before the first =, or all of a when it holds none (git reads -c NAME as NAME=true).
function cfgarg(a, how, chk,   e) {
  e = index(a, "=")
  cfgkey((e > 0) ? substr(a, 1, e - 1) : a, how, chk)
}

# envbad(nm): the variable name nm is one the guard refuses to see assigned (BADENV, and GIT_CONFIG_KEY_n and
# GIT_CONFIG_VALUE_n). Names are case sensitive, as the shell reads them.
function envbad(nm) { return ((nm in BADENV) || nm ~ /^GIT_CONFIG_(KEY|VALUE)_/) }

# envassign(raw, how): the skeleton word raw is an assignment (NAME=value or NAME+=value), as a prefix of a command, as
# a word after env, or as an operand of export, declare, typeset, readonly or local. Refused when NAME is one of the
# variables that make git run a program or read another config file. PAGER and GIT_PAGER set to nothing, or to exactly
# cat, run no program and pass (an append, PAGER+=cat, is not that and is refused). how names the route.
function envassign(raw, how,   u, e, nm, val, pl, b) {
  u = unq(raw)
  e = index(u, "=")
  if (e < 2) return
  # An element assignment to one of the variables (NAME[SUBSCRIPT]=value, as bash and zsh read it: EDITOR[1,-1]=x or
  # EDITOR[0]=x sets EDITOR) is refused whatever the value, fail closed.
  b = index(u, "[")
  if (b > 1 && b < e && substr(u, 1, b - 1) ~ /^[A-Za-z_][A-Za-z0-9_]*$/ && envbad(substr(u, 1, b - 1)))
    found("assigning " substr(u, 1, b - 1) " by an array subscript (" how "), a variable that makes git run a program or read another config file outside every guard (" ENVLIST "). What passes: GIT_PAGER and PAGER set to nothing or to cat, unset NAME, env -u NAME, and other variables; the operator sets these variables")
  nm = substr(u, 1, e - 1)
  pl = 0
  if (substr(nm, length(nm)) == "+") { pl = 1; nm = substr(nm, 1, length(nm) - 1) }
  if (!envbad(nm)) return
  val = substr(u, e + 1)
  if (!pl && (nm == "PAGER" || nm == "GIT_PAGER") && (val == "" || val == "cat")) return
  found("assigning " nm " (" how "), a variable that makes git run a program or read another config file outside every guard (" ENVLIST "). What passes: GIT_PAGER and PAGER set to nothing or to cat, unset NAME, env -u NAME, and other variables; the operator sets these variables")
}

# envops(name, w, cc, nw): the operands of env, or of export, declare, typeset, readonly or local, are read for an
# assignment (envassign). For env they stop at the first word that is not an option or an assignment (the command), and
# the options that take the next word as their argument (-u NAME, -C DIR, -S STRING and the long forms) skip it, so env
# -u EDITOR git log passes. For the other builtins every word that is not an option is an operand. A name built from an
# expansion (export "$v=x") is not read; see the header.
function envops(name, w, cc, nw,   k, u) {
  for (k = cc + 1; k <= nw; k++) {
    u = unq(w[k])
    if (u ~ /^-/) {
      if (name == "env" && (u ~ /^-[A-Za-z]*[uCS]$/ || u == "--unset" || u == "--chdir" || u == "--split-string")) k++
      continue
    }
    if (name == "env" && index(u, "=") == 0) break
    envassign(w[k], "an operand of " name)
  }
}

# cfgread(w, c1, nw): the words after the config word w[c1], up to the last word w[nw], read as git config reads them.
# True only when the command is a read or a removal, which sets nothing: an option --get, --get-all, --get-regexp,
# --get-urlmatch, --get-color, --get-colorbool, --list, -l, --unset, --unset-all or --remove-section, or the subcommand get,
# list, unset or remove-section as the first word after the scope flags. Legacy git config parses options only up to its
# first operand (PARSE_OPT_STOP_AT_NON_OPTION), so a read flag after the key is a value or a value pattern and counts for
# nothing (git config --global core.fsmonitor /tmp/x --get sets core.fsmonitor), and so does a flag after --. Before the
# first operand only an allowlist of options is accepted: the read flags above in their full spelling, the scopes
# (--global, --system, --local, --worktree), --fixed-value, --show-origin, --show-scope, --null, -z, --name-only,
# --includes and the type shorthands (--bool, --int, --bool-or-int, --path, --expiry-date), and the options that take the
# next word as their argument (-f F, --file F, --blob B, --type T, --default D, --comment C, --value V), which skip it so
# F is not taken for the first operand. Any other option word before the first operand ends the read (the command is
# read as a set): every --no-* (git before 2.46 declares its actions with OPT_BIT, so --get --no-get clears the action
# again and git config --get --no-get core.fsmonitor /tmp/x sets the key), an abbreviation, a cluster (-lz), and an
# unknown option (--file=F, --blob=B, --type=T, --default=D, --comment=C and --value=V in full spelling are on the list). Two different read flags before the first operand also end the read. An expansion or glob counts
# as an operand. So the command is judged by its keys, as a set.
function cfgread(w, c1, nw,   k, u, act) {
  for (k = c1 + 1; k <= nw; k++) {
    u = unq(w[k])
    if (u ~ /^--(global|system|local|worktree)$/) continue
    if (u == "get" || u == "list" || u == "unset" || u == "remove-section") return 1
    break
  }
  act = ""
  for (k = c1 + 1; k <= nw; k++) {
    u = unq(w[k])
    if (u == "--") return 0
    if (dynword(w[k]) || globword(w[k])) return 0
    if (u !~ /^-./) break
    if (u ~ /^--(get|get-all|get-regexp|get-urlmatch|get-color|get-colorbool|list|unset|unset-all|remove-section)$/ || u == "-l") {
      if (u == "-l") u = "--list"
      if (act != "" && act != u) return 0
      act = u
      continue
    }
    if (u ~ /^--(global|system|local|worktree|fixed-value|show-origin|show-scope|null|name-only|includes|bool|int|bool-or-int|path|expiry-date)$/ || u == "-z") continue
    if (u ~ /^--(file|blob|type|default|comment|value)=/) continue
    if (u == "-f" || u == "--file" || u == "--blob" || u == "--type" || u == "--default" || u == "--comment" || u == "--value") { k++; continue }
    # Any other option word could cancel the action or set the key.
    return 0
  }
  return (act != "")
}

# gitprog(w, cc, nw, skipw): one git command, the command word at w[cc] and the last word at w[nw]. Refuses the routes
# that make git run a program or read another config file (see the header, rule 4):
#   - a config key named by git -c NAME=VALUE (also -cNAME=VALUE, in a cluster as -qc, and the word after), by
#     --config-env=NAME=VAR, or by git clone --config NAME=VALUE, when cfgprog knows the key; every such word is read,
#     wherever it stands among the words;
#   - git config in any form that is not a read (--get, --get-all, --get-regexp, --list, -l, get, list, and the removals
#     --unset, --unset-all, --remove-section, unset and remove-section pass) with a word that names such a key, in any
#     scope and with --add, --replace-all, --file or set; git config --edit, -e and edit; git config --rename-section, which
#     can turn a key that runs nothing into one that does;
#   - git init and git clone with --template, or an abbreviation of it that git accepts (three characters or more).
# skipw is the index of the word the hooksPath rule has already judged for an expansion in its key (0 for none).
# Side effect: found() ends the scan on a refusal.
function gitprog(w, cc, nw, skipw,   k, u, l, e, sc, scw, scdyn, c1, fnd, last) {
  for (k = cc + 1; k <= nw; k++) {
    u = unq(w[k])
    if (u ~ /^--config-env=/) { cfgarg(substr(u, 14), "git --config-env", (k != skipw)); continue }
    if (u == "--config-env") { if (k < nw) cfgarg(unq(w[k + 1]), "git --config-env", (k + 1 != skipw)); continue }
    if (longopt(u, "config") && length(u) >= 3) {
      e = index(u, "=")
      if (e > 0) cfgarg(substr(u, e + 1), "git clone --config", 1)
      else if (k < nw) cfgarg(unq(w[k + 1]), "git clone --config", 1)
      continue
    }
    cluster(u, "c", "")
    if (CA_FOUND) {
      if (CA_NEXT) { if (k < nw) cfgarg(unq(w[k + 1]), "git -c", (k + 1 != skipw)) }
      else cfgarg(CA_VAL, "git -c", (k != skipw))
    }
  }
  # The subcommand is the first word that is not a global option or the argument of one.
  sc = 0
  for (k = cc + 1; k <= nw; k++) {
    u = unq(w[k])
    if (u == "") continue
    if (u ~ /^-/) {
      if (u == "-C" || u == "-c" || u == "--git-dir" || u == "--work-tree" || u == "--namespace" || u == "--super-prefix" || u == "--config-env" || u == "--attr-source") k++
      continue
    }
    sc = k
    break
  }
  if (sc == 0) return
  scw = unq(w[sc])
  scdyn = (dynword(w[sc]) || globword(w[sc]))
  # git init and git clone copy hooks and config from a template directory into the new repository.
  if (scw == "init" || scw == "clone" || scdyn) {
    for (k = sc + 1; k <= nw; k++) {
      u = unq(w[k])
      if (u == "--") break
      if (longopt(u, "template") && length(u) >= 3)
        found("git " (scdyn ? "with a subcommand built from an expansion" : scw) " " u " copies hooks and config from a template directory into the new repository, and git then runs them. What passes: git init and git clone without --template; the operator sets a template directory")
    }
  }
  # git config: the first word config (or the subcommand, when an expansion could be it) starts its arguments.
  c1 = 0
  for (k = cc + 1; k <= nw; k++) if (unq(w[k]) == "config") { c1 = k; break }
  if (c1 == 0 && scdyn) c1 = sc
  if (c1 == 0) return
  if (cfgread(w, c1, nw)) return
  # A key is the first operand and a value the second, so an expansion is read as a possible key unless it is the first
  # operand (judged by the hooksPath rule in scan) or the last one.
  fnd = 0; last = 0
  for (k = c1 + 1; k <= nw; k++) {
    if (unq(w[k]) !~ /^-/) { if (!fnd) fnd = k; last = k }
  }
  for (k = c1 + 1; k <= nw; k++) {
    u = unq(w[k])
    l = tolower(u)
    cluster(u, "e", "f")
    if (l == "edit" || CA_FOUND || (longopt(l, "edit") && length(l) >= 3))
      found("git config --edit, -e and edit open an editor that can write any key, the program-running ones included. What passes: git config --get, --get-all, --get-regexp, --list, get and list, and git config with a key that runs no program; the operator edits git config")
    if (l == "rename-section" || (longopt(l, "rename-section") && length(l) >= 4))
      found("git config rename-section moves the keys of one section into another, so it can turn keys that run nothing into program-running ones (core.pager, filter.NAME.clean and the like). What passes: git config --get, --list, get and list, and git config with a key that runs no program; the operator renames sections")
    if (u ~ /^-/) continue
    sub(/^[ \t]+/, "", l)
    sub(/[ \t]+$/, "", l)
    if (cfgprog(l)) found("git config names " u " (a set form: any scope, --add, --replace-all, --file or set), " PROGWHY " " PROGPASS)
    if (k != fnd && k < last && (dynword(w[k]) || globword(w[k])))
      found("git config has an expansion or glob before its last operand (" u "), which could be a key or file that sets a program-running setting; write the key out. " PROGPASS)
  }
}

# rawredirs(): a second pass for a command that holds syntax the scanner does not read, in a command that names no .git.
# It ignores quoting altogether and records the word after every > as a write target, so a quote opened inside a
# here-document cannot hide a redirect from the symlink check.
function rawredirs(   s, m) {
  s = CMDTXT
  gsub(/[\047"\\]/, "", s)
  while (match(s, />[>!|]*[ \t]*[^ \t;|&()<>\n]+/)) {
    nrr++
    if (nrr > 1500) found("the command has more than 1500 redirects, which is more than the guard will read; run the work in smaller commands")
    m = substr(s, RSTART, RLENGTH)
    s = substr(s, RSTART + RLENGTH)
    sub(/^>[>!|]*[ \t]*/, "", m)
    if (m != "" && !devsink(m)) { wrote = 1; addpath(m) }
  }
}

# bracecut1(line, cutall): one simple command of the skeleton (blank-separated words, no ; | & or newline in it) that holds
# a brace marker (\003 for an unquoted {, \004 for an unquoted }). Returns the text with each marker settled:
#   - A { or } that is a whole word in command position (the start of the command, or after a word that leaves a command
#     to come: then, do, else, if, elif, while, until, !, time, coproc, a VAR=value prefix, function NAME, or another
#     brace keyword) is the group keyword in every shell. It becomes a newline, so the words after it are cut off as a
#     command of their own, as a ; would cut them.
#   - A brace that is part of a word (x{}, -I{}, {a,b}, ./{}) is a character of that word, and goes back into the text as
#     the character, so the words after it still belong to the same command and the rules that read the words of a
#     command see them (review 4.14 C-1). A marker is a whole word only when no word character touches it.
#   - A { or } that is a whole word elsewhere (cp a { b, cp a } b) is ambiguous. Bash reads it as a plain word: a reserved
#     word is recognized only in command position. Another shell may read it as syntax: zsh takes a } as the end of a
#     group with no ; before it ({ cp x y }) and a { as the body of a short form (if cmd { body }, repeat 3 { body }). The
#     guard does not know the shell, so it reads both: cutall 0 puts the brace back as a character (the bash reading),
#     cutall 1 cuts at it (the other), and the caller judges both. Either reading refusing is enough to refuse.
# BRAMB is set to 1 when an ambiguous brace was met in a cutall 0 read. Params: line, one simple command; cutall, 0 or 1.
# Returns the text, with a newline where the group keyword was. Side effects: the global BRAMB.
function bracecut1(line, cutall,   nw, w, k, x, cp, res, fnm) {
  nw = split(line, w, /[ \t]+/)
  cp = 1; res = ""
  for (k = 1; k <= nw; k++) {
    x = w[k]
    if (x == "") continue
    if (x == "\003" || x == "\004") {
      if (cp || cutall) { res = res "\n"; cp = 1; continue }
      BRAMB = 1
      x = (x == "\003") ? "{" : "}"
    } else {
      gsub(/\003/, "{", x)
      gsub(/\004/, "}", x)
    }
    res = res " " x
    if (cp) {
      # function NAME: the name is a word, and the body (a { group) follows it.
      if (x == "function") {
        # The name is a word like any other, so its markers are settled too (review 2 S-1 of step 1).
        k++
        if (k <= nw) { fnm = w[k]; gsub(/\003/, "{", fnm); gsub(/\004/, "}", fnm); res = res " " fnm }
        continue
      }
      if (!((x in KEYW) || x == "time" || x == "coproc" || x ~ /^[A-Za-z_][A-Za-z0-9_]*\+?=/)) cp = 0
    }
  }
  return res
}

# bracecut(s): the skeleton s, already cut at ; | & and newline into lines (one simple command each), with each brace
# marker settled (see bracecut1). A line with an ambiguous brace is read twice, and both readings are returned, one
# after the other (so its words are judged twice; the work is at most doubled). Only lines that hold a marker are
# rewritten, and each is read once or twice, so the settling is linear in the text. The join below appends each line to a
# growing string, which an awk that copies a string on every append (the same cost that the runs taken whole in scan avoid)
# turns into work quadratic in the number of lines; the text is at most 32768 bytes, so that is bounded, and a command with
# no brace marker returns before the loop. Params: s, the skeleton with every separator turned into a newline. Returns the skeleton, with a further newline at each group keyword. Side effects: BRAMB.
function bracecut(s,   nl, ln, k, out, r0) {
  if (index(s, "\003") == 0 && index(s, "\004") == 0) return s
  nl = split(s, ln, "\n")
  out = ""
  for (k = 1; k <= nl; k++) {
    if (index(ln[k], "\003") > 0 || index(ln[k], "\004") > 0) {
      BRAMB = 0
      r0 = bracecut1(ln[k], 0)
      ln[k] = BRAMB ? (r0 "\n" bracecut1(ln[k], 1)) : r0
    }
    out = out (k > 1 ? "\n" : "") ln[k]
  }
  return out
}

# scan(c): reads the command text c: words, single and double quotes, and nothing else (see the header), then judges
# every simple command. State is global: wrote, cdgit, runner_seen, dyn_cmd, the target and cd lists, unread.
# An unquoted { or } is not a command break by itself: it cuts the command only as a whole word in command position (the
# group keyword), it is a character of its word when a word character touches it, and a whole-word brace outside command
# position is read both ways (see bracecut1).
function scan(c,   n, i, ch, nx, k, sk, st, qt, sk0, r, u, s, seg, nseg, si, w, nw, j, cc, cend, name, name0, kw, rd, sub_cfg, sub_c, gsub_w, e, last, lastraw, nn, v, i3, u2, dbl, aop, nsub, subparts, nop, oarg, dy, aarg, an, c0, inarr) {
  gsub(/[\001-\006]/, "?", c)
  n = length(c)
  sk = ""; st = 0; qt = ""
  for (i = 1; i <= n; i++) {
    # Runs of ordinary characters are taken whole, one append per run and not one per character, so the work stays
    # linear in the text and not quadratic (strings are copied on every append in some awks).
    # The run is looked for in a window of 512 characters, so no append or match copies the rest of the text.
    if (st == 0 && match(substr(c, i, 512), /^[^\\`#(){}<$\047"]+/)) { sk = sk substr(c, i, RLENGTH); i += RLENGTH - 1; continue }
    if (st == 1 && match(substr(c, i, 512), /^[^\047]+/)) { qt = qt substr(c, i, RLENGTH); i += RLENGTH - 1; continue }
    if (st == 2 && match(substr(c, i, 512), /^[^"\\`$]+/)) { qt = qt substr(c, i, RLENGTH); i += RLENGTH - 1; continue }
    ch = substr(c, i, 1)
    nx = substr(c, i + 1, 1)
    if (st == 1) {
      if (ch == "\047") { nq++; QT[nq] = qt; QD[nq] = 0; qt = ""; sk = sk "Q\001" nq "\002"; st = 0 }
      else qt = qt ch
      if (nq > 1000) found("the command has more than 1000 quoted parts, which is more than the guard will read; run the work in smaller commands")
      continue
    }
    if (st == 2) {
      if (ch == "\"") {
        nq++; QT[nq] = qt; QD[nq] = 1; qt = ""; sk = sk "Q\001" nq "\002"; st = 0
        if (nq > 1000) found("the command has more than 1000 quoted parts, which is more than the guard will read; run the work in smaller commands")
        continue
      }
      if (ch == "\\") {
        refuse("a backslash")
        # Tolerant reading, as the shell reads it: inside double quotes a backslash is removed before $ ` " \ and a
        # newline (the newline goes too), and kept before any other character. So "a\"b" stays one quoted part.
        if (nx == "\n") { i++; continue }
        if (nx == "$" || nx == "`" || nx == "\"" || nx == "\\") { qt = qt nx; i++; continue }
        qt = qt ch
        continue
      }
      if (ch == "`") refuse("a backtick")
      if (ch == "$") {
        k = dollar_len(c, i)
        if (k == 0) { cplxexp(c, i); refuse("an expansion other than $name, ${name} or a one-character parameter"); k = brace_len(c, i) }
        qt = qt substr(c, i, k); i += k - 1
        continue
      }
      qt = qt ch
      continue
    }
    if (ch == "\\") {
      refuse("a backslash")
      # Tolerant reading, as the shell reads it: an unquoted backslash is removed and the character after it is taken
      # literally, so lin\k/pre-commit is the path link/pre-commit and \cd is the command cd. The character becomes a
      # one-character quoted part (the marker a single quote makes), so unq gives the text the shell passes and an
      # escaped * $ ; or > is not read as a glob, an expansion, a separator or a redirect. A backslash and a newline
      # are removed together (a line continuation). A backslash at the very end is kept.
      if (nx == "\n") { i++; continue }
      if (i < n) {
        nq++; QT[nq] = nx; QD[nq] = 0; sk = sk "Q\001" nq "\002"; i++
        if (nq > 1000) found("the command has more than 1000 quoted parts, which is more than the guard will read; run the work in smaller commands")
        continue
      }
    }
    if (ch == "`") refuse("a backtick")
    if (ch == "#") {
      refuse("a comment: a # outside quotes")
      # Tolerant reading: a # at the start of a word begins a comment, as in the shell, so its words are not read as
      # arguments (cp x link/pre-commit # note would otherwise take note as the target).
      if (sk == "" || substr(sk, length(sk), 1) ~ /[ \t\n;&|]/) {
        while (i < n && substr(c, i + 1, 1) != "\n") i++
        continue
      }
    }
    # (( starts an arithmetic command or a C-style for, and arithmetic can assign to any name (see cplxexp).
    if (ch == "(" && nx == "(") setany("arithmetic in (( )) or a C-style for")
    if (ch == "(" || ch == ")") { refuse("a ( or ): a subshell, a function body, arithmetic, a case pattern or a substitution"); sk = sk "\n"; continue }
    # An unquoted { or } is a marker in the skeleton (\003 and \004), not a command break: whether it is the group keyword
    # or a plain character of a word is decided per word, once the skeleton is cut into simple commands (bracecut).
    # The refusal of a triggered command is unchanged: a brace there is syntax the guard does not read.
    if (ch == "{" || ch == "}") { refuse("a { or }: a group, brace expansion or ${...}"); sk = sk ((ch == "{") ? "\003" : "\004"); continue }
    if (ch == "<" && nx == "<") refuse("a here-document or here-string")
    if (ch == "$") {
      k = dollar_len(c, i)
      if (k == 0) { cplxexp(c, i); refuse("an expansion other than $name, ${name} or a one-character parameter"); k = brace_len(c, i) }
      sk = sk substr(c, i, k); i += k - 1
      continue
    }
    if (ch == "\047") { st = 1; qt = ""; continue }
    if (ch == "\"") { st = 2; qt = ""; continue }
    sk = sk ch
  }
  if (st != 0) { refuse("a quote left open"); sk = sk qt }
  # A [ right after a name character may be an array subscript (a[0]=x). Read by splitting at [, since one regular
  # expression for a name followed by [ is quadratic on a long word.
  if (index(sk, "[") > 0) {
    nsub = split(sk, subparts, "[")
    for (k = 1; k < nsub; k++) if (substr(subparts[k], length(subparts[k]), 1) ~ /[A-Za-z0-9_]/) { refuse("an array subscript before ="); break }
  }
  nrt = 0
  sk0 = strip_redirs(sk)

  # Output redirect targets. Refused when one names .git; any other is recorded for the symlink check.
  for (r = 1; r <= nrt; r++) {
    u = unq(RTG[r])
    if (tildeword(RTG[r])) tseen = 1
    if (devsink(u)) continue
    wrote = 1
    wtarget(u, RTG[r])
  }

  # --- simple commands ---
  s = sk0
  gsub(/&&|\|\|/, "\n", s)
  gsub(/[;|&]/, "\n", s)
  # A { or } that is a whole word in command position is the group keyword and cuts the command, as ; does. A brace that
  # touches a word character (x{}, -I{}, {a,b}) is a character of its word. A lone { or } among the arguments is read
  # both ways, as a character and as a cut. See bracecut1.
  s = bracecut(s)
  nseg = split(s, seg, "\n")
  if (nseg > 2000) found("the command has more than 2000 simple commands, which is more than the guard will read; run the work in smaller commands")

  for (si = 1; si <= nseg; si++) {
    # Trailing blanks (left by a comment or a removed redirect) would make an empty last word, and the last word is a target.
    sub(/[ \t]+$/, "", seg[si])
    nw = split(seg[si], w, /[ \t]+/)
    wtot += nw
    if (wtot > 4000) found("the command has more than 4000 words, which is more than the guard will read; run the work in smaller commands")
    # Every word is read for a tilde and for a name the command may set (HOME, PWD, OLDPWD), before the assignment and
    # keyword skipping below, so VAR=x prefixes, export, declare, for, read and printf -v are all seen. See the end of BEGIN.
    # The same loop looks for an arithmetic route to a name the guard cannot read (see the setter rule at the end of
    # BEGIN): a [[ ]] test holding an arithmetic operator (-eq -ne -lt -le -gt -ge, whose operands are arithmetic) or a
    # word with a [ in it (a subscript, as in -v a[SUBSCRIPT]; a glob class there over-refuses). An array element
    # assignment a[SUBSCRIPT]=x, whose subscript is arithmetic too, needs no test here: the shell reads it only where
    # a command word stands, and there the [ makes it a glob command word, which the setter rule counts below.
    dbl = 0; aop = 0
    for (i3 = 1; i3 <= nw; i3++) {
      if (tildeword(w[i3])) tseen = 1
      if (w[i3] != "" && homename(unq(w[i3]))) hnamed = 1
      # The zsh options array: options[NAME]=on, or options=( ... ), turns an option on by its name (cdable_vars rule).
      # Any assignment to options counts (options=x too), fail closed. options=( ... ) and options+=( ... ) are refused
      # before this rule is reached: glob_names_git reads a ( right after a word character as a glob group that may hold
      # any text, so the text after the = could match .git; that sets the trigger (it has a glob that could match .git),
      # and in a command read in full the ( is syntax the guard does not read, which refuse() refuses. zsh set -A options
      # is read in the set loop in scan.
      if (unq(w[i3]) ~ /^options(\[|\+?=)/) cdvopt("an assignment to the zsh options array (" unq(w[i3]) ")")
      if (w[i3] == "[[") { dbl = 1; continue }
      if (unq(w[i3]) ~ /^-(eq|ne|lt|le|gt|ge)$/ || index(w[i3], "[") > 0) aop = 1
    }
    if (dbl && aop) setany("arithmetic in [[ ]] (-eq, -lt and the like, or a subscript)")
    j = 1
    while (j <= nw && w[j] == "") j++
    if (j > nw) continue
    while (j <= nw) {
      # NAME[SUBSCRIPT]=value is judged for the variables of rule 4 (envassign), and then read as before: its [ makes it a glob
      # command word, which the setter rule counts.
      if (w[j] ~ /^[A-Za-z_][A-Za-z0-9_]*\[/) envassign(w[j], "a VAR[subscript]=value prefix or assignment")
      if (w[j] ~ /^[A-Za-z_][A-Za-z0-9_]*\+?=/) { envassign(w[j], "a VAR=value prefix or assignment"); j++; continue }
      if (w[j] == "function") { j += 2; continue }
      if (w[j] in KEYW) { j++; continue }
      break
    }
    if (j > nw) continue
    if (w[j] in SKIPW) continue
    # A command word that is an expansion or a glob cannot be read.
    # It may also be a builtin that sets a variable (c=declare; $c ...), so it counts for the setter rule.
    if (dynword(w[j]) || globword(w[j])) { dyn_cmd = 1; setany("a command word that is an expansion or a glob (" unq(w[j]) "; an array element assignment is one)"); continue }
    name0 = base(unq(w[j]))
    cend = j
    # eval with plain words runs them as a command in this shell (eval cd link, eval cp x y), so they are read as a
    # wrapped command is. A quoted eval string is one word and stays unread (a known limitation).
    if (name0 in WRAP || name0 == "eval") {
      # Every word after a wrapper is judged as a command word, and some command words read every word after them, so
      # the work for one wrapped command grows with the square of its length. A cap keeps it bounded.
      if (nw - j > 500) found("a wrapped command (env, command, xargs, sudo and the like) has more than 500 words, which is more than the guard will read; run the work in smaller commands")
      cend = nw
    }
    for (cc = j; cc <= cend; cc++) {
      # A word after a wrapper is read as a command word, so an expansion there (builtin "$c" ...) may be a setter.
      if (cc > j && (dynword(w[cc]) || globword(w[cc]))) { setany("an expansion or a glob after " name0 " (" unq(w[cc]) "; it runs as a command)"); continue }
      name = base(unq(w[cc]))
      if (name in RUN) runner_seen = 1
      # The setters of rule 2 (see the end of BEGIN). A builtin in NSET is a name setter unless litset finds every word
      # after it plain (read -r line, export X=1, local x). A builtin in CSET runs code the guard does not read. let
      # assigns through arithmetic. printf, wait and print set a name only through an option (printf -v, wait -p,
      # print -v), so they count when the word after them is an option other than --, an expansion or a glob.
      if ((name in NSET) && !litset(name, w, cc, nw)) setname("the builtin " name " with a word that is not a plain name or a plain option")
      if (name in CSET) setany("the builtin " name " (it runs code the guard does not read)")
      # zmodload is a code setter, and a name setter as well: the zsh modules it loads add builtins that set a variable
      # named by an operand (zsh/pcre pcre_match -v NAME, zsh/zselect zselect -a NAME, and others), and those builtins
      # are not in NSET. So zmodload counts next to a relative cd (rule 2, L), as it did before step 2.7 (review 2.8 C-1).
      if (name == "zmodload") setname("the builtin zmodload (it loads zsh modules whose builtins set a variable by a name the guard does not read)")
      if (name == "let") setany("let (arithmetic)")
      # eval with plain words is read here as a command (eval cd src), so it sets only what those words show; a quoted
      # or escaped part (eval QUOTED-CODE) is code the guard does not read. An expansion after eval is caught above.
      if (name == "eval")
        for (k = cc + 1; k <= nw; k++) if (index(w[k], "\001") > 0) setany("eval with quoted or escaped code")
      if ((name in OPTSET) && cc < nw) {
        u2 = unq(w[cc + 1])
        if (dynword(w[cc + 1]) || globword(w[cc + 1]) || (u2 ~ /^-/ && u2 != "--")) setname(name " with an option or an expansion after it (" name " " u2 ")")
      }

      # cd and pushd as the command word, or anywhere in a wrapped segment. command cd, builtin cd and time cd change the
      # directory of the shell exactly as cd does. After the other wrappers (env, exec, nohup, sudo and the like) an
      # external cd runs and changes nothing; it is read the same way, which over-refuses and never under-refuses.
      # eval with plain words (eval cd link) runs them in this shell, so a cd among them is read too; a quoted eval
      # string is one word and is not read (a known limitation). zsh chdir is the same builtin as cd, so it is read as a
      # cd here, and through cdseen, cdgit, cdrel, cdenv, tres and the CD list in every rule that reads a cd.
      if ((cc == j || cend > j) && (name == "cd" || name == "chdir" || name == "pushd")) {
        cdseen = 1
        nop = 0
        for (k = cc + 1; k <= nw; k++) {
          u = unq(w[k])
          # For rule 2, each cd is sorted by what it reads (see the end of BEGIN): cd - reads OLDPWD, and -N and +N name
          # the directory stack (for bash cd, +N is a directory of that name, and is also judged as one below).
          if (u == "-" || u ~ /^[-+][0-9]+$/) cdvar(name " " u)
          if (u ~ /^-/) continue
          nop++
          if (tildeword(w[k])) tilderes("a " name " target (" u ")")
          else if (dynword(w[k]) || globword(w[k])) cdvar(name " " u)
          else if (u !~ /^\//) {
            if (!cdrel) crwhy = name " " u
            cdrel = 1
          }
          eqtilde(w[k], "a cd or pushd has a target")
          # Each cd target goes to the shell on one line, and is split into lines there.
          if (index(u, "\n") > 0) found("a cd or pushd target holds a newline, which the guard cannot read")
          if (has_gitcomp(u)) cdgit = 1
          else if (dynword(w[k]) || globword(w[k])) {
            if (trig != "") found("cd or pushd with an expansion or glob in a command the guard reads in full because " trig ": the directory may be a .git directory, where a relative write plants a hook")
          }
          else {
            if (ncd >= 32) found("the command changes directory more than 32 times, which is more than the guard will check one by one; run the work in smaller commands")
            CD[++ncd] = u
          }
        }
        # A bare cd goes to HOME, a bare pushd swaps the directory stack, and zsh reads cd OLD NEW as a replacement in PWD.
        if (nop == 0) cdvar("a " name " with no directory (HOME, or the directory stack)")
        if (nop > 1) cdvar("a " name " with two directory words (zsh replaces text in PWD)")
      }

      # cdable_vars (see the cdable_vars rule at the end of BEGIN). The option name spelled out is found in the text there;
      # here the forms are read whose option the text does not show: a word after shopt, setopt or unsetopt that is an
      # expansion or a glob, the zsh single-letter form of cdablevars (-T or +T to setopt, unsetopt or set), zsh setopt or
      # unsetopt -m (names read as patterns), zsh set -A or +A naming the options array, and for set an
      # expansion or a glob in the option words (the word after -o or +o, or any word before the first operand or --).
      # A zsh option cluster may hold any character before the letter: the single-letter options include the digits -0
      # to -9 (setopt -0T, set -1T), and a letter zsh does not know is warned about and the cluster read on. So T or m
      # anywhere after the leading - or + counts, fail closed (an o or A before it, which takes the rest of the word as a
      # name, is not read apart; set -ATx is refused too).
      if (name == "shopt" || name == "setopt" || name == "unsetopt" || name == "set") {
        oarg = 0; aarg = ""; inarr = 0
        for (k = cc + 1; k <= nw; k++) {
          u = unq(w[k])
          dy = (dynword(w[k]) || globword(w[k]))
          if (name != "set") {
            if (dy) cdvopt(name " " u)
            else if (name != "shopt" && u ~ /^[-+].*T/) cdvopt(name " " u)
            # zsh setopt -m and unsetopt -m read each name as a pattern (setopt -m QUOTED-cd*), so the name is not in the text.
            else if (name != "shopt" && u ~ /^[-+].*m/) cdvopt(name " " u " (option names read as patterns)")
            continue
          }
          if (oarg) { oarg = 0; if (dy) cdvopt("set -o " u); continue }
          # zsh set -A NAME (or +A NAME) assigns the words after NAME to the array NAME. NAME is the rest of the cluster
          # after the A (set -Aoptions) or, when nothing follows the A, the next word (set -A options). With NAME options
          # the words turn options on by name (set -A options cdablevars on), so options or an expansion there counts,
          # fail closed. Reading does not stop at NAME: under zsh KSH_ARRAYS, set -A NAME does not end option parsing, so
          # set -A a -T turns cdablevars on, whether or not ksh_arrays is visible in the command (review 2.12; the operator
          # decided to fail closed). inarr is 1 once NAME has been read: every later word that starts with - or + is read as
          # an option cluster as before, and a plain word, -- or - among the values is skipped and the reading goes on. An
          # expansion or a glob among the values (set -A a "$@", set -A a -T$x, set -A a +T*) may be -T under KSH_ARRAYS,
          # so it counts, fail closed (review 4 C-2 and C-3, on the operator decision of 2026-12-17 13:43 UTC).
          if (aarg != "") {
            if (u ~ /^[-+].*T/) cdvopt("set " aarg " " u)
            if (dy || u ~ /^options($|\[)/) cdvopt("an assignment to the zsh options array (set " aarg " " u ")")
            aarg = ""; inarr = 1
            continue
          }
          if (inarr && dy) { cdvopt("set -A with an array value that is an expansion or a glob (" u ")"); continue }
          if (dy) { cdvopt("set " u); continue }
          if (u == "--" || u == "-" || u !~ /^[-+]/) { if (inarr) continue; break }
          if (u ~ /^[-+].*T/) cdvopt("set " u)
          if (u ~ /^[-+][^Ao]*A/) {
            an = u
            sub(/^[-+][^Ao]*A/, "", an)
            if (an == "") { aarg = u; continue }
            if (an ~ /^options($|\[)/) cdvopt("an assignment to the zsh options array (set " u ")")
            inarr = 1
            continue
          }
          if (u ~ /^[-+].*o$/) oarg = 1
        }
      }

      # env -S STRING (also -iS, --split-string): env splits the string and runs it, so it is read as a command.
      if (name == "env") {
        for (k = cc + 1; k <= nw; k++) {
          u = unq(w[k])
          if (longopt(u, "split-string") && length(u) >= 3) {
            e = index(u, "=")
            if (e > 0) enqueue(substr(u, e + 1))
            else if (k < nw) enqueue(unq(w[k + 1]))
            continue
          }
          cluster(u, "S", "uC")
          if (CA_FOUND) {
            if (CA_NEXT) { if (k < nw) enqueue(unq(w[k + 1])) }
            else enqueue(CA_VAL)
          }
        }
      }

      # Variables that make git run a program or read another config file, assigned as an operand of env, or of export,
      # declare, typeset, readonly or local (a VAR=value prefix is read where the prefixes are skipped, above).
      if (name == "env" || name == "export" || name == "declare" || name == "typeset" || name == "readonly" || name == "local") envops(name, w, cc, nw)

      if (name == "find") {
        for (k = cc + 1; k <= nw; k++)
          if (unq(w[k]) ~ /^-(exec|execdir|ok|okdir|delete|fprint|fprint0|fprintf|fls)$/)
            found("find " unq(w[k]) " runs a program or writes or deletes files; find without -exec, -execdir, -ok, -okdir, -delete, -fprint, -fprint0, -fprintf and -fls is allowed")
        # A word the guard cannot read may become an action (a=-delete; find . $a), and xargs adds words from stdin
        # (echo -delete | xargs find /tmp). Both fail closed (step 4.1 of mission 2026-12-17-git-config-exec-routes-2).
        for (k = j; k < cc; k++)
          if (base(unq(w[k])) == "xargs")
            found("find run through xargs takes more words from stdin, and one may be -exec, -delete or another find action; run find with its words written out, or pipe the names to a reader such as grep or wc")
        for (k = cc + 1; k <= nw; k++)
          if (dynword(w[k]) || globword(w[k]))
            found("find with an expansion or a glob (" unq(w[k]) ") may expand to -exec, -delete or another find action, which the guard cannot read; write the path and the expression out in full, and quote a -name pattern so the shell does not expand it")
      }
      # parallel runs its words as a command and adds words from stdin, as xargs does, so find named in any word after
      # it (find, /usr/bin/find, or find inside a quoted word) fails closed (review 4.4 W-4).
      if (name == "parallel")
        for (k = cc + 1; k <= nw; k++)
          if (unq(w[k]) ~ /(^|[^A-Za-z0-9_.-])find($|[^A-Za-z0-9_.-])/)
            found("find run through parallel takes more words from stdin, and one may be -exec, -delete or another find action; run find with its words written out, or pipe the names to a reader such as grep or wc")
      # xargs and parallel run a command that takes more words from stdin. An expansion or a glob that may become that
      # command (F=find; ls | xargs $F . with a file named -delete) is refused (step 4.9, review 4.8 W-3; step 4.11,
      # review 4.10 W-1). The search for the command word ends only at a bare XSAFE name (no slash: commands that run
      # nothing from their words, such as grep, cat, gzip, cp) standing where a command word must stand: the first
      # literal word after xargs or parallel, or the first one after a bare WRAP name (env, nice, timeout and the rest),
      # each after its options and their values. Any other literal word (an unlisted command, a wrapper the guard does
      # not list, a path, or the operand of a wrapper, such as timeout 5 or flock FILE) clears xpos for good: what
      # follows it may be its operands (flock /tmp/file CMD, chroot DIR CMD, setarch ARCH CMD), so no later word ends
      # the search, whatever its name (step 4.13, review 4.12 W-A and S-E). An option word is read by xvalnext: a value
      # written with it (-I@, -n1, -d,, --max-args=1) takes no next word, and an option the tables do not name takes
      # the next word as its value; an option word is never read as a value. Within the search a word with $ or a
      # backtick, quoted or not, is refused too (env -S with ${F} in it). After the command word, words are its
      # arguments (ls | xargs grep "$pat" passes). rg and sort read options that run a program (--pre, --hostname-bin,
      # --compress-program), and xargs and parallel add words from stdin, so rg or sort in the search is refused unless
      # a -- follows it (before the first ::: for parallel; step 4.13, review 4.12 W-B).
      # parallel runs its command line through a shell, so every word before the first ::: or :::: is read whole: an
      # expansion, a glob, a quote, a backslash, a $, a backtick, a ~ or a brace group with a comma in it is refused
      # (parallel -j 4 gzip "$f" included: the value of f is shell code to parallel). This narrows what reaches that
      # shell; it does not read it (see Known limitations, Runner code given inline). parallel with no literal command
      # word (cat cmds | parallel, parallel < cmds, parallel ::: a, parallel :::: f, parallel -a f) runs its input as
      # commands and is refused.
      if (name == "xargs" || name == "parallel") {
        xopt = 0; xcur = name; xdone = 0; xcmd = 0; xpos = 1; xamb = ""; xrepl = ""
        for (k = cc + 1; k <= nw; k++) {
          u = unq(w[k])
          if (name == "parallel" && u ~ /^::::?\+?$/) break
          if (name == "parallel" && (dynword(w[k]) || globword(w[k]) || u ~ /[$`\\"*?[~]/ || index(u, XSQ) > 0 || u ~ /[{][^}]*,/))
            found("parallel runs its command line through a shell, so " unq(w[k]) " may become shell code or a command such as find; write the command out with no expansion, glob, quote or backslash, and give values after :::")
          if (xdone) continue
          if (dynword(w[k]) || globword(w[k]) || u ~ /[$`]/)
            found("an expansion or a glob (" unq(w[k]) ") after " name " may become the command " name " runs, such as find, which takes more words from stdin; write the command word out in full")
          if (u == "--") { xopt = 0; xamb = ""; continue }
          if (u ~ /^-/) {
            xopt = xvalnext(xcur, u)
            # parallel -e, -i or -l with no value written with it (xvalnext returns 2): see the word after it below.
            if (xopt == 2) { xopt = 0; if (!xcmd) xamb = u }
            # The replace string of xargs -I STR, -ISTR, -i and --replace, and of parallel -I STR, before the command word.
            if (!xcmd && xcur == name && xrepl == "") xrepl = xreplstr(name, u, (k < nw) ? unq(w[k + 1]) : "")
            continue
          }
          if (xopt) { xopt = 0; continue }
          # parallel reads its options with Perl Getopt::Long, which may take the word after a bare -e, -i or -l as the value of
          # that option and not as the command: parallel -e x then has no command, and runs its input lines as shell
          # commands (cat cmds | parallel -e x), where the guard would have read x as the command (step 3 of mission
          # 2026-12-22-brace-command-break, review 4.14 W-1). Both readings are not safe, so the line is refused.
          if (xamb != "")
            found("parallel " xamb " has no value written with it, so parallel may read the next word (" u ") as its value and not as the command, and then runs its input lines as shell commands (cat cmds | parallel -e x); write the value with the option (-eEOF, -i{}, -l1) or leave the option out")
          if (u in WRAP) { xcur = u; continue }
          if (u ~ /=/) continue
          xcmd = 1
          if (base(u) == "rg" || base(u) == "sort") {
            xdd = 0; xsk = 0
            for (xk = k + 1; xk <= nw; xk++) {
              xv = unq(w[xk])
              if (name == "parallel" && xv ~ /^::::?\+?$/) break
              # The value of an option that takes one (rg -e PATTERN) is not an option, so it is skipped.
              if (xsk) { xsk = 0; continue }
              if (xv == "--") { xdd = 1; break }
              # The replace string of xargs -I (and the {} of parallel) before the --: each input line takes its place, and a
              # line can be --pre=sh or --compress-program=sh, so xargs -I@ rg @ x -- reads the lines as options, and the
              # -- at the end protects nothing (step 3 of mission 2026-12-22-brace-command-break, review 4.14 W-2). A word
              # that starts with the replace string, or starts with - and holds it, is refused.
              if ((xrepl != "" && index(xv, xrepl) > 0 && (index(xv, xrepl) == 1 || substr(xv, 1, 1) == "-")) || (name == "parallel" && xv ~ /[{][^}]*[}]/ && (substr(xv, 1, 1) == "{" || substr(xv, 1, 1) == "-")))
                found(base(u) " run through " name " has a word (" xv ") that holds the replace string before --, so each input line takes its place and can be an option that runs a program (rg --pre, sort --compress-program); the -- after it protects nothing. Put -- before the replace string (ls | xargs -I@ rg -- @ x), or give the line as the value of -e")
              xsk = optvalnext(base(u), xv)
            }
            if (!xdd)
              found(u " run through " name " takes more words from stdin, and one may be an option that runs a program (rg --pre, --hostname-bin, sort --compress-program); put -- after the words you write (ls | xargs rg -n x --)")
          }
          if (xpos && (u in XSAFE)) { if (name == "xargs") break; xdone = 1; continue }
          xpos = 0
        }
        if (name == "parallel" && !xcmd)
          found("parallel with no command word runs its input lines (stdin, -a, ::: or :::: values) as shell commands, which the guard cannot read; write the command out, then give its values after :::")
      }

      # sort -o FILE, tree -o FILE: the output file is written. uniq IN OUT: the second file is written.
      if (name == "sort" || name == "tree") {
        for (k = cc + 1; k <= nw; k++) {
          u = unq(w[k])
          if (longopt(u, "output") && length(u) >= 3) {
            e = index(u, "=")
            if (e > 0) outtarget(substr(u, e + 1), w[k])
            else if (k < nw) outtarget(unq(w[k + 1]), w[k + 1])
            continue
          }
          cluster(u, "o", (name == "sort") ? "ktST" : "LPIHT")
          if (CA_FOUND) {
            if (CA_NEXT) { if (k < nw) outtarget(unq(w[k + 1]), w[k + 1]) }
            else outtarget(CA_VAL, w[k])
          }
        }
      }
      if (name == "uniq") {
        nn = 0
        for (k = cc + 1; k <= nw; k++) {
          u = unq(w[k])
          if (u ~ /^-./) continue
          nn++
          if (nn >= 2) outtarget(u, w[k])
        }
      }

      # Options that make an allowed command run a program or read a config file the hook cannot see are refused by word.
      # rg --pre CMD runs CMD on every file; --hostname-bin runs a program for the hostname; sort --compress-program runs
      # a program; curl -K FILE reads options (output=, url) from a file, and curl reads ~/.curlrc, which can set output,
      # unless -q is its first argument.
      if (name == "rg") {
        for (k = cc + 1; k <= nw; k++)
          if (unq(w[k]) ~ /^--(pre|pre-glob|hostname-bin)(=|$)/)
            found("rg " unq(w[k]) " runs a program; rg without --pre, --pre-glob and --hostname-bin is allowed")
      }
      if (name == "sort") {
        for (k = cc + 1; k <= nw; k++) {
          u = unq(w[k])
          if (longopt(u, "compress-program") && length(u) >= 4)
            found("sort " u " runs a program; sort without --compress-program is allowed")
        }
      }
      # rg and sort read their options anywhere among their words, up to --. An expansion there may hold one of those
      # options (o=--pre=./x; rg "$o" pat), and a glob that starts with *, ? or [ may match a file named after one (a
      # file named --pre=sh in the folder, then rg pat *, runs sh on every file). Both are refused before --, except as
      # the value of an option that takes the next word whatever it holds: for rg -e, --regexp, -f, --file, -g and
      # --glob; for sort -k, --key, -t, --field-separator, -o, --output, -S, --buffer-size, -T and
      # --temporary-directory (step 4.13, review 4.12 W-B). rg -e "$pat" f, rg -- "$pat" f, rg x ./*.md and sort -- "$f"
      # pass.
      if (name == "rg" || name == "sort") {
        xvn = 0
        for (k = cc + 1; k <= nw; k++) {
          u = unq(w[k])
          if (xvn) { xvn = 0; continue }
          if (u == "--") break
          if (dynword(w[k]) || w[k] ~ /^[*?\[]/)
            found(name " with an expansion or a glob (" u ") before -- may get an option that runs a program (rg --pre, --hostname-bin, sort --compress-program); give a pattern with -e, or put -- before the expanded words (rg -e \"$pat\" f, rg -- \"$pat\" f, sort -- \"$f\"), and start a glob with ./")
          if (name == "rg") xvn = (u ~ /^(-e|--regexp|-f|--file|-g|--glob)$/)
          else xvn = (u ~ /^(-k|--key|-t|--field-separator|-o|--output|-S|--buffer-size|-T|--temporary-directory)$/)
        }
      }
      if (name == "curl") {
        u = (cc + 1 <= nw) ? unq(w[cc + 1]) : ""
        if (u != "-q" && u != "--disable")
          found("curl without -q as its first argument reads ~/.curlrc, which can set an output file or run options the hook cannot see; write curl -q -sI ... (-q must come first)")
        for (k = cc + 1; k <= nw; k++) {
          u = unq(w[k])
          cluster(u, "K", "oAbcCdDeEFHmPQrtTuUwxXyYz")
          if ((CA_FOUND) || (longopt(u, "config") && length(u) >= 6))
            found("curl " u " reads options from a config file, which can set an output file; curl without -K and --config is allowed")
        }
      }

      # Options made by a glob or an expansion, for every command whose options the guard reads (OPTCMD, set in BEGIN): a word
      # before -- that the shell can turn into an option or into several words is refused, whatever it holds (review 4.14 C-2,
      # review 4.16 CR-2, operator decision of 2026-12-22 14:28 UTC). rg and sort have their own, older rule above, which
      # keeps its message; this one adds the globs that follow a - (rg x --p*), the values that split, and the brace groups.
      if (name in OPTCMD) optscan(name, w, cc + 1, nw)

      if (name == "git") {
        sub_cfg = 0; sub_c = 0; gsub_w = ""; rd = 0; c0 = 0
        # The subcommand decides how --receive-pack, --upload-pack and --exec are read (step 4.9, review 4.8 W-1, W-2).
        gsn = gitsub(w, cc, nw)
        # Short -u is --upload-pack on git clone (git 2.43; ls-remote is read the same way to fail closed), and may be on
        # a subcommand the guard does not know (an alias). It is read in every short spelling: -u CODE, -uCODE, -qu CODE.
        gsu = (gsn == "clone" || gsn == "ls-remote" || !((gsn in GITFULL) || (gsn in GITFLOOR)))
        # On clone, -o, -b, -c and -j take a value, so a u after one of them in a cluster is that value, not -u.
        gsoth = (gsn == "clone") ? "objc" : ""
        # git grep -O[CMD] and --open-files-in-pager[=CMD] run CMD (or the pager) through a shell with the matching
        # files as arguments. Read on grep and on any subcommand in neither list (an alias may be grep), in every
        # spelling: -O, -OCMD, -nO in a bundle, and the long option down to --op (step 4.11, review 4.10 W-2). On grep,
        # -e, -f, -A, -B, -C and -m take a value, so an O after one of them in a bundle is that value.
        gso = (gsn == "grep" || !((gsn in GITFULL) || (gsn in GITFLOOR)))
        gsooth = (gsn == "grep") ? "efABCm" : ""
        for (k = cc + 1; k <= nw; k++) {
          u = unq(w[k])
          # --receive-pack, --exec and --upload-pack name a program that git runs (push, fetch, pull, clone, ls-remote,
          # archive, send-pack, fetch-pack, and rebase --exec). The short git rebase -x is not read here (see Known
          # limitations). gpoptw reads every abbreviation of three characters or more (--r, --rec, --u, --upl, --e,
          # --ex, --exe) outside the GITFULL subcommands, which fails closed whatever git itself accepts, and only the
          # full name in a GITFULL subcommand (git add --u, git commit --e pass).
          if (gpoptw(u, gsn))
            found("git " u " names a program that git runs; git push, fetch and pull without --receive-pack, --exec and --upload-pack are allowed")
          if (gsu && k > GSK) {
            cluster(u, "u", gsoth)
            if (CA_FOUND)
              found("git " (gsn == "" ? "(a subcommand the guard cannot name)" : gsn) " " u " may name the upload-pack program that git runs (-u is --upload-pack on git clone); git clone without -u is allowed")
          }
          if (gso && k > GSK) {
            cluster(u, "O", gsooth)
            if (CA_FOUND || (longopt(u, "open-files-in-pager") && length(u) >= 4))
              found("git " (gsn == "" ? "(a subcommand the guard cannot name)" : gsn) " " u " opens the matching files with a program that git runs through a shell (git grep -O, --open-files-in-pager); git grep without -O is allowed")
          }
          # git --exec-path=DIR puts DIR at the front of PATH for every program git starts, as GIT_EXEC_PATH does (rule 4).
          # Bare --exec-path only prints the path and exits (step 4.11, review 4.10 W-3).
          if (u ~ /^--exec-path=/)
            found("git " u " makes git run its programs from that directory, as GIT_EXEC_PATH does; git without --exec-path=DIR is allowed")
          if (u == "--output" || u ~ /^--output=/ || (longopt(u, "output") && length(u) >= 5))
            found("git " u " writes its output to a file; git log, git diff and git show without --output are allowed")
          if (u == "config") { sub_cfg = k; if (c0 == 0) c0 = k }
          if (u ~ /^-c/ && u !~ /^-C/ || u ~ /^--config-env/) sub_c = k
          if (gsub_w == "" && (u in GITW)) gsub_w = u
        }
        # git grep -O from a glob or an expansion (review 4.14 W-3, closed by step 3 of mission 2026-12-22-brace-command-break): the
        # words after the subcommand are read as optscan reads them, on grep and on every subcommand in neither list.
        if (gso) optscan("git", w, GSK + 1, nw)
        # rd: git config is a read or a removal (cfgread: a read flag counts only where git reads it as an option, so a
        # flag after the key, as in git config alias.x VALUE --get, is a value and sets the key).
        if (c0 > 0) rd = cfgread(w, c0, nw)
        # core.hooksPath. A git config, -c or --config-env that names hooksPath, in any letter case.
        if (hp && (sub_cfg || sub_c))
          found("git config, git -c or --config-env that names core.hooksPath would point git at a directory of hooks, which run on commit, checkout, merge and push")
        # An alias defined on the command line or in config can run a program or add --output to an allowed command.
        if (sub_c || (sub_cfg && !rd)) {
          for (k = cc + 1; k <= nw; k++) {
            v = tolower(unq(w[k]))
            if (v ~ /^(-c|--config-env=)?alias\./)
              found("git " (sub_c ? "-c" : "config") " defines an alias (" v "), which can run a program or add --output to a command the permission rules allow")
          }
        }
        # A config or -c key built from an expansion can be hooksPath.
        if (sub_c) {
          kw = (unq(w[sub_c]) == "-c" || unq(w[sub_c]) == "--config-env") ? sub_c + 1 : sub_c
          if (kw <= nw && (dynword(w[kw]) || globword(w[kw])))
            found("a git -c key built from an expansion could be core.hooksPath")
        }
        if (sub_cfg) {
          for (k = sub_cfg + 1; k <= nw; k++) {
            if (unq(w[k]) ~ /^-/) continue
            if (dynword(w[k]) || globword(w[k])) found("a git config key built from an expansion could be core.hooksPath")
            break
          }
        }
        # git config without a read flag, or a git subcommand that writes a path, naming .git.
        if ((sub_cfg && !rd) || gsub_w != "") {
          for (k = cc + 1; k <= nw; k++)
            if (has_gitcomp(unq(w[k]))) found("git " (gsub_w != "" ? gsub_w : "config") " with a .git path (" unq(w[k]) ") would write inside a git directory")
          if (CWDGIT || cdgit) found("git " (gsub_w != "" ? gsub_w : "config") " in a .git directory could write there")
        }
        # The paths a writing git subcommand is given (checkout-index --prefix=DIR, archive -o FILE, format-patch -o DIR)
        # are write targets: each goes to the symlink check.
        if (gsub_w != "") {
          wrote = 1
          for (k = cc + 1; k <= nw; k++) {
            if (tildeword(w[k])) tilderes("a path word of git " gsub_w " (" unq(w[k]) ")")
            eqtilde(w[k], "a git subcommand that writes a path has a path word")
            u = unq(w[k])
            e = index(u, "=")
            if (u ~ /^--/) { if (e > 0) addpath(substr(u, e + 1)) }
            else if (u ~ /^-o./) addpath(substr(u, 3))
            else if (u !~ /^-/) addpath(u)
          }
        }
        # Program-running config keys (git -c, --config-env, git config, git clone --config) and --template (rule 4).
        gitprog(w, cc, nw, (sub_c ? kw : 0))
      }

      if (name in WRITE) {
        wrote = 1
        if (name0 == "xargs" && trig != "" && (trig ~ /\.git/ || cdgit || CWDGIT))
          found("a write-capable command run through xargs in a command that names .git takes its targets from stdin, which the guard cannot read")
        if (name in LASTONLY) {
          # The target is the last non-option word, or the -t value. Every other non-option word is a source. Sources
          # are judged only when the command makes a link to them (cp -l, cp -s, install -l, rsync --link-dest) or
          # moves them (mv): a plain copy out of .git (cp .git/HEAD x) reads it and stays allowed.
          last = ""; lastraw = ""; tgiven = 0; lnk = (name == "mv"); nsrc = 0
          for (k = cc + 1; k <= nw; k++) {
            u = unq(w[k])
            # Read before the -t handling, so a cluster that holds both (cp -rlt gl .git) still counts as a link.
            if (linkopt(name, u)) lnk = 1
            if (name in TOPT) {
              if (longopt(u, "target-directory") && length(u) >= 3) {
                tgiven = 1
                e = index(u, "=")
                if (e > 0) wtarget(substr(u, e + 1), w[k])
                else if (k < nw) { wtarget(unq(w[k + 1]), w[k + 1]); k++ }
                continue
              }
              cluster(u, "t", TOTH[name])
              if (CA_FOUND) {
                tgiven = 1
                if (CA_NEXT) { if (k < nw) { wtarget(unq(w[k + 1]), w[k + 1]); k++ } }
                else wtarget(CA_VAL, w[k])
                continue
              }
            } else if (u == "-t" && k < nw) { wtarget(unq(w[k + 1]), w[k + 1]); continue }
            # rsync --link-dest=DIR hard-links each file it writes to the file of the same name in DIR.
            if (name == "rsync" && longopt(u, "link-dest") && length(u) >= 7) {
              e = index(u, "=")
              if (e > 0) linksrc(name, substr(u, e + 1), w[k])
              else if (k < nw) { linksrc(name, unq(w[k + 1]), w[k + 1]); k++ }
              continue
            }
            if (u ~ /^-/) continue
            if (last != "") { nsrc++; SRCU[nsrc] = last; SRCR[nsrc] = lastraw }
            last = u; lastraw = w[k]
          }
          # With -t the last word is a source too.
          if (tgiven && last != "") { nsrc++; SRCU[nsrc] = last; SRCR[nsrc] = lastraw; last = "" }
          if (last != "") wtarget(last, lastraw)
          if (lnk) for (k = 1; k <= nsrc; k++) linksrc(name, SRCU[k], SRCR[k])
        } else {
          # cpio -l (in -p mode) hard-links files whose names it reads from stdin, which the guard cannot read.
          if (name == "cpio") {
            for (k = cc + 1; k <= nw; k++) {
              u = unq(w[k])
              cluster(u, "l", "CEFHIMOR")
              if (CA_FOUND || (longopt(u, "link") && length(u) >= 4))
                found("cpio " u " makes hard links to files whose names it reads from stdin, which the guard cannot read; a hard link to .git/config or a hook lets a later write change it. cpio without -l and --link is allowed")
            }
          }
          for (k = cc + 1; k <= nw; k++) {
            wtarget(unq(w[k]), w[k])
            e = index(unq(w[k]), "=")
            if (e > 0) addpath(substr(unq(w[k]), e + 1))
            # A path attached to a short option (curl -olink/x, -sIolink/x): where the option letters end is not known, so
            # the text from each of the first few positions is recorded as a target for the symlink check.
            v = unq(w[k])
            if (v ~ /^-[^-]/) for (i2 = 3; i2 <= 10 && i2 <= length(v); i2++) addpath(substr(v, i2))
          }
        }
      }
    }
    # A find action word as an argument of a command word that is not find and not in FRSAFE (review 4 W-2). The guard
    # cannot tell whether that command runs find with its words: fakeroot find . -delete, prlimit, setpriv, zsh repeat 1
    # find and =find, gfind, git bisect run find, and any wrapper. find itself was judged above, so a find whose actions
    # reach here has none. Fail closed: an allowlist, not a list of wrappers.
    # The command word must be the bare name (./grep or /tmp/x/grep may be any program).
    if (!(unq(w[j]) in FRSAFE) && name0 != "find") {
      for (k = j + 1; k <= nw; k++)
        if (unq(w[k]) ~ /^-(exec|execdir|ok|okdir|delete|fprint|fprint0|fprintf|fls)$/)
          found("a find action word (" unq(w[k]) ") is an argument of " name0 ", which may run find with it (a wrapper such as fakeroot, prlimit or zsh repeat, or a find under another name); the guard cannot tell. What passes: find without -exec, -execdir, -ok, -okdir, -delete, -fprint, -fprint0, -fprintf and -fls, and a find action word as an argument of grep, egrep, fgrep, rg, echo, cat, head, tail, wc or ls")
    }
  }
}

BEGIN {
  # The command arrives on standard input, whole, so its size is not limited by the environment.
  CMDTXT = ""; nl = 0
  while ((getline ln) > 0) { CMDTXT = CMDTXT (nl ? "\n" : "") ln; nl = 1 }

  # The shell part sends a command over 32768 bytes to the fail-closed path before it gets here; this keeps the scanner
  # itself bounded if it is run on its own.
  if (length(CMDTXT) > 32768) found("the command is over 32768 bytes, which is more than the guard will read; put the text in a file")
  nglob = 0; nsr = 0; wtot = 0
  CWDGIT = (ENVIRON["CWDGIT"] == "1")
  tl0 = lowq(CMDTXT)
  hp = (tl0 ~ /hookspath|core\.hooks/)

  # link (coreutils) makes a hard link and rename (util-linux, or the perl rename) renames; every word of each is judged.
  split("cp mv ln link rename install tee touch mkdir mkfifo mknod chmod chown chgrp dd rsync scp curl wget tar unzip cpio patch truncate sftp", a, " ")
  for (k in a) WRITE[a[k]] = 1
  split("cp mv install rsync scp", a, " ")
  for (k in a) LASTONLY[a[k]] = 1
  # TOPT: the GNU commands whose -t DIR (also attached, -tDIR) names the target. TOTH: the letters of each that take an argument.
  split("cp mv install", a, " ")
  for (k in a) TOPT[a[k]] = 1
  TOTH["cp"] = "S"; TOTH["mv"] = "S"; TOTH["install"] = "mogS"
  # OPTCMD: the commands whose options the guard reads, or whose options can move a write (-t DIR, -C DIR, -d DIR, -O FILE,
  # -o FILE), so that a glob or an expansion that the shell turns into an option, before --, is refused (optscan; review 4.14
  # C-2, review 4.16 CR-2). From the write-capable list: cp mv install rsync scp (target and link options are read), ln (-t
  # DIR), curl (-q, -K, -o), wget (-O, -P), tar (-C, -f), unzip (-d), cpio (-l, -D) and patch (-o, -d); and uniq, tree, sort
  # and rg. git grep is read in the git rule. Not on it, with no option that moves a write, because every word of them is
  # judged as a target as written: link rename tee touch mkdir mkfifo mknod chmod chown chgrp dd truncate sftp.
  split("cp mv install rsync scp ln curl wget tar unzip cpio patch uniq tree sort rg", a, " ")
  for (k in a) OPTCMD[a[k]] = 1
  # SHORTVAL and LONGVAL: for each command read by optscan, the short option letters that take a value (the rest of the word,
  # or the next word when the letter ends the word) and the long options, by full name, that take the next word. The word
  # after such an option is its value, so it is not read as an option (cp -t "$d" x). A command with no entry here has no
  # value option read, and every word of it before -- counts (rsync -e "$ssh" is refused).
  SHORTVAL["cp"] = "tS"; SHORTVAL["mv"] = "tS"; SHORTVAL["install"] = "tmogS"
  LONGVAL["cp"] = " target-directory suffix "; LONGVAL["mv"] = LONGVAL["cp"]
  LONGVAL["install"] = " target-directory mode owner group suffix "
  SHORTVAL["uniq"] = "fsw"; LONGVAL["uniq"] = " skip-fields skip-chars check-chars "
  SHORTVAL["tree"] = "LPIHTo"
  SHORTVAL["cpio"] = "CEFHIMOR"
  SHORTVAL["curl"] = "oAbcCdDeEFHmPQrtTuUwxXyYzK"
  SHORTVAL["rg"] = "efg"; LONGVAL["rg"] = " regexp file glob "
  SHORTVAL["sort"] = "ktoST"; LONGVAL["sort"] = " key field-separator output buffer-size temporary-directory "
  SHORTVAL["git"] = "efABCm"
  # RUN: command words that can start another program or write through their own language.
  split("sh bash zsh dash ksh eval source . python python3 perl ruby php lua node deno bun awk gawk mawk nawk sed gsed tclsh osascript ssh docker make npm npx yarn pnpm trap at tmux screen systemd-run unshare nsenter taskset vim vi nvim less man fish rbash csh tcsh expect bwrap nix-shell su runuser chroot flock watch strace script parallel coproc", a, " ")
  for (k in a) RUN[a[k]] = 1
  # WRAP: command words that run the next command word. Every later word in the segment is judged as a command word.
  split("env command xargs nohup nice time exec builtin setsid stdbuf ionice timeout sudo doas busybox", a, " ")
  for (k in a) WRAP[a[k]] = 1
  # XSAFE: command words that run nothing from their words. After xargs or parallel, the search for the command word
  # (see scan) ends at one of these, as a bare name where a command word must stand; any other literal word keeps it
  # going (step 4.11, review 4.10 W-1; step 4.13, review 4.12 W-A). Their own writes are judged by their own rules (cp,
  # mv, uniq and the rest). rg and sort are not on it: rg --pre and --hostname-bin, and sort --compress-program, run a
  # program (step 4.13, review 4.12 W-B).
  split("grep egrep fgrep echo cat head tail wc ls cp mv rm gzip gunzip bzip2 bunzip2 xz unxz zstd touch mkdir rmdir chmod chown stat file du basename dirname realpath readlink printf uniq cut tr diff cmp md5sum sha1sum sha256sum", a, " ")
  for (k in a) XSAFE[a[k]] = 1
  # XSQ: the single-quote character, built here so the program text holds none.
  XSQ = sprintf("%c", 39)
  # GITW: git subcommands that write a path they are given.
  split("init clone checkout-index archive format-patch bundle worktree submodule apply am", a, " ")
  for (k in a) GITW[a[k]] = 1
  # GITFULL: git subcommands that take none of --receive-pack, --upload-pack and --exec (by reading; each was not checked
  # one by one against the git 2.43 source), and hold no nested git command in their words (so not rebase, bisect,
  # submodule, difftool, mergetool or filter-branch), so only a word that names one of those options in full is refused
  # there (step 4.9, review 4.8 W-1). Two of them do run a program, read by other rules or named: git grep -O and
  # --open-files-in-pager run a command through a shell, and are refused by their own rule (step 4.11, review 4.10 W-2);
  # git merge, cherry-pick and revert -s NAME run git-merge-NAME from the exec path or PATH, a program found on disk
  # (Known limitations, A program planted on PATH). Every other subcommand, one the guard does not know, an alias, and a
  # subcommand it cannot name keep the floor of three characters (--e, --ex, --r, --u, --upl).
  split("add commit branch status checkout switch restore reset grep log diff show tag merge mv rm stash blame describe rev-parse ls-files cat-file shortlog reflog cherry-pick revert config init clean", a, " ")
  for (k in a) GITFULL[a[k]] = 1
  # GITFLOOR: the subcommands that take those options (push --receive-pack and --exec, send-pack the same, fetch-pack
  # --upload-pack and --exec, fetch and pull --upload-pack, clone --upload-pack and -u, ls-remote --upload-pack and
  # --exec, archive --exec, rebase --exec). Known, so a short -u there is not read as --upload-pack, except on clone and
  # ls-remote.
  split("push send-pack fetch-pack fetch pull clone ls-remote archive rebase", a, " ")
  for (k in a) GITFLOOR[a[k]] = 1
  # GITGARG: git global options that take the next word as their value. GITGOPT: git global options that take none.
  # A global option in neither list means gitsub cannot name the subcommand.
  split("-C -c --git-dir --work-tree --namespace --config-env --super-prefix", a, " ")
  for (k in a) GITGARG[a[k]] = 1
  split("-p --paginate -P --no-pager --bare --no-replace-objects --literal-pathspecs --glob-pathspecs --noglob-pathspecs --icase-pathspecs --no-optional-locks --exec-path --html-path --man-path --info-path", a, " ")
  for (k in a) GITGOPT[a[k]] = 1
  # The setters of rule 2 (see the end of BEGIN), by kind. NSET: builtins that set a variable named by an operand or an
  # option argument (bash and zsh), unless litset finds every word plain. CSET: builtins that run code the guard does not
  # read, or load it (source, ., trap, enable -f, compgen -C and -F, zmodload; zmodload is read as a name setter too, see
  # scan). OPTSET: builtins that set a name only
  # through an option (printf -v, wait -p, print -v). let assigns through arithmetic and is read on its own.
  split("read mapfile readarray declare typeset local export readonly unset getopts vared zparseopts zstyle sysread zstat strftime", a, " ")
  for (k in a) NSET[a[k]] = 1
  split("source . trap enable compgen zmodload", a, " ")
  for (k in a) CSET[a[k]] = 1
  split("printf wait print", a, " ")
  for (k in a) OPTSET[a[k]] = 1
  # LITOPT: for each builtin litset may find plain, the option letters that set no name other than the operands shown.
  # LITARG: the read options that take an argument (a takes a plain name).
  LITOPT["read"] = "rse"; LITOPT["export"] = ""; LITOPT["unset"] = "fv"
  LITOPT["local"] = "aAgrx"; LITOPT["declare"] = "aAgrx"; LITOPT["typeset"] = "aAgrx"; LITOPT["readonly"] = "aAgrx"
  LITARG = "adinNptu"
  # BADENV: the variables that make git run a program or read another config file (rule 4). GIT_CONFIG_KEY_n and
  # GIT_CONFIG_VALUE_n are matched by prefix in envbad. ENVLIST is the same list, for the refusal text; PROGWHY and
  # PROGPASS are the text of a refused config key.
  split("GIT_EXTERNAL_DIFF GIT_SSH_COMMAND GIT_SSH GIT_PAGER PAGER GIT_EDITOR EDITOR VISUAL GIT_SEQUENCE_EDITOR GIT_CONFIG_GLOBAL GIT_CONFIG_SYSTEM GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT GIT_TEMPLATE_DIR GIT_ASKPASS SSH_ASKPASS GIT_PROXY_COMMAND GIT_EXEC_PATH GIT_ALLOW_PROTOCOL LESSOPEN LESSCLOSE", a, " ")
  for (k in a) BADENV[a[k]] = 1
  ENVLIST = "GIT_EXTERNAL_DIFF, GIT_SSH_COMMAND, GIT_SSH, GIT_PAGER, PAGER, GIT_EDITOR, EDITOR, VISUAL, GIT_SEQUENCE_EDITOR, GIT_CONFIG_GLOBAL, GIT_CONFIG_SYSTEM, GIT_CONFIG, GIT_CONFIG_PARAMETERS, GIT_CONFIG_COUNT, GIT_CONFIG_KEY_n, GIT_CONFIG_VALUE_n, GIT_TEMPLATE_DIR, GIT_ASKPASS, SSH_ASKPASS, GIT_PROXY_COMMAND, GIT_EXEC_PATH, GIT_ALLOW_PROTOCOL, LESSOPEN, LESSCLOSE"
  PROGWHY = "a git setting that makes git run a program, or read another config file, outside every guard, through a git command the permission rules allow (core.pager, pager.*, core.editor, sequence.editor, core.fsmonitor, core.sshCommand, core.askPass, core.gitProxy, diff.external, diff.*.textconv, diff.*.command, filter.*.clean, filter.*.smudge, filter.*.process, merge.*.driver, credential.helper, gpg.program, include.path, includeIf.*.path, init.templateDir, uploadpack.packObjectsHook, interactive.diffFilter, protocol.allow, protocol.NAME.allow, and the others named in the header)."
  PROGPASS = "What passes: git config --get, --get-all, --get-regexp, --list, get and list, git with --no-pager, and every key that runs no program; the operator sets these keys"
  split("then do else if elif while until !", a, " ")
  for (k in a) KEYW[a[k]] = 1
  split("for select case done fi esac [ [[", a, " ")
  for (k in a) SKIPW[a[k]] = 1
  # FRSAFE: command words that never run another program from their words, so a find action word among their arguments
  # cannot reach find (findreach, and the find-action-word rule in scan). An allowlist: a name not here fails closed.
  split("grep egrep fgrep rg echo cat head tail wc ls", a, " ")
  for (k in a) FRSAFE[a[k]] = 1

  wrote = 0; nq = 0; np = 0; ns = 0; ncd = 0; nex = 0; nrt = 0
  unread = 0; runner_seen = 0; cdgit = 0; dyn_cmd = 0
  hnamed = 0; tseen = 0; cdseen = 0; nsetter = 0; nname = 0; tres = 0; cdenv = 0; cdrel = 0
  swhy = ""; nwhy = ""; rwhy = ""; cvwhy = ""; crwhy = ""; cdvwhy = ""

  # The trigger is worked out here and not at the top of BEGIN: findreach reads the FRSAFE list set above.
  trig = find_trigger(CMDTXT)
  # A call made from inside a .git directory is read in full, as if it had named .git.
  if (trig == "" && CWDGIT) trig = "its working directory is inside a .git directory"

  scan(CMDTXT)
  for (qi = 1; qi <= nex; qi++) scan(EXQ[qi])
  if (unread && trig == "") rawredirs()

  # HOME, PWD and OLDPWD. The guard resolves some words through HOME, PWD and OLDPWD in its own environment, and the
  # command may set those first (HOME=/p/.git/hooks; cp x ~/pre-commit). What it resolves that way:
  #   R (tres). A ~ word it resolves: a write or redirect target, a link or move source, a cd target, or a path word of a
  #      git subcommand that writes. A ~ in a read operand (cat ~/x, < ~/list) is not resolved and does not count.
  #   E (cdenv). A cd or pushd that reads a variable or the directory stack: a bare cd or pushd, cd -, cd -N or +N, a cd
  #      with two directory words (zsh), or a cd to an expansion or a glob.
  #   L (cdrel). A cd to a relative literal directory. zsh builds it from PWD; bash, dash and busybox sh do not. A cd to
  #      an absolute literal directory reads none of the three.
  # The setters (recorded during the scan by setname and setany): a name setter sets a variable named by text the guard
  # does not read without running code (NSET builtins that litset does not find plain, printf -v and the other OPTSET
  # forms, ${...} that can assign a string); the other setters run code the guard does not read (CSET builtins, eval
  # with quoted code, a command word that is an expansion or glob) or assign through arithmetic (let, (( )), $(( )),
  # $[ ], [[ ]] with -eq or a subscript, ${x:N}, ${a[N]}). Four rules:
  #   1. Literal names. With a tilde word anywhere (tseen) or any cd or pushd (cdseen): refused when a word names HOME,
  #      PWD or OLDPWD as a name it may set (see homename: a VAR= prefix or standalone assignment, export HOME=x, for
  #      HOME in, read HOME, printf -v HOME, unset HOME and the like).
  #   2a. With R or E: refused when the command holds a setter of any kind (nsetter).
  #   2b. With L: refused when the command holds a name setter (nname), zmodload included (it loads builtins that set a
  #      name; see scan). The other code setters and arithmetic do not count here: code the guard does not read can cd
  #      into .git itself, which the guard does not see in any case (the Runner code and program-from-disk limitations
  #      in the header), and arithmetic in the command text assigns integers only.
  #   3. Unread syntax. A command the guard could not read in full (unread: a command substitution, a here-document, a
  #      group and the like) is refused when its text holds HOME or PWD anywhere (OLDPWD contains PWD; a longer name
  #      such as XDG_CONFIG_HOME matches too) and a ~.
  # These rules see only the routes listed. The header lists what they do not see (aliases, zsh precommand modifiers and
  # emulate -c, CDPATH, startup files and others). Quoted text that only mentions HOME (git commit -m QUOTED-HOME-TEXT)
  # sets nothing, and passes.
  HADV = "Variables set in one Bash call do not reach the next one, so running the setter as its own call does not help. What works: spell the path out in full with no ~; drop the cd and give the command absolute paths or its own directory option (git -C DIR, make -C DIR, npm --prefix DIR); or put a VAR=value prefix on the command that needs it (FOO=1 make). read NAME and export NAME=value with plain names are not setters here"
  if (hnamed && (tseen || cdseen))
    found("the command sets or unsets HOME, PWD or OLDPWD (a VAR= assignment, export, declare, for, read, printf -v, unset) and also uses a ~ word or a cd or pushd; the guard reads ~, ~+ and cd from its own environment, so it cannot tell where the tilde or the cd leads. " HADV)
  if (tres && nsetter)
    found("the command resolves a ~ in " rwhy " through HOME or PWD, and it also holds " swhy ": that can set a variable whose name the guard does not read, and the variable may be HOME or PWD, so the guard cannot tell where the ~ leads. " HADV)
  if (cdenv && nsetter)
    found("the command has " cvwhy ", which reads HOME, OLDPWD or the directory stack, and it also holds " swhy ": that can set a variable whose name the guard does not read, and the variable may be the one the cd reads, so the guard cannot tell where the cd leads. " HADV)
  if (cdrel && nname)
    found("the command has a relative cd (" crwhy "), which zsh resolves from PWD, and it also holds " nwhy ": that can set a variable whose name the guard does not read, and the variable may be PWD, so the guard cannot tell where the cd leads. " HADV)
  if (unread && CMDTXT ~ /HOME|PWD/ && index(CMDTXT, "~") > 0)
    found("the command uses syntax the guard does not read in full and names HOME, PWD or OLDPWD alongside a ~; the guard cannot tell whether HOME or PWD is set before the tilde is expanded. Spell the path out in full")

  # cdable_vars. With bash shopt -s cdable_vars or zsh setopt cdablevars on, a cd to a word that is not a directory goes
  # to the directory held in the variable of that name (hk=/p/.git/hooks; shopt -s cdable_vars; cd hk), which the guard
  # does not read. A command that holds a cd, chdir or pushd (read as a command, or the word cd, chdir or pushd anywhere in
  # its text; zsh chdir is cd) is
  # refused when its text names the option, as zsh reads names: any case, underscores ignored, with or without a no
  # prefix (cdable_vars, CDABLEVARS, CD_ABLE_VARS, nocdablevars), whatever turns it on or off; or when scan found a
  # route whose option name it cannot read (cdvopt). Fails closed: naming the option to turn it off is refused too.
  tcv = tl0
  gsub(/_/, "", tcv)
  if (index(tcv, "cdablevars") > 0) cdvwhy = "the shell option cdable_vars (cdablevars in zsh) in its text"
  if (cdvwhy != "" && (cdseen || tl0 ~ /(^|[^a-z0-9_])(cd|chdir|pushd)([^a-z0-9_]|$)/))
    found("the command holds " cdvwhy ", and also a cd, chdir or pushd: with bash cdable_vars or zsh cdablevars on, a cd to a word that is not a directory goes to the directory held in the variable of that name, which the guard does not read. Leave the option alone in a command that changes directory, and give the cd its directory spelled out in full")

  inside = (CWDGIT || cdgit)
  if (inside && wrote)
    found("the command writes while its working directory is, or it changes into, a .git directory; a relative target there plants a hook or edits .git/config")
  if (inside && runner_seen)
    found("a runner (sh, python, awk and the like) in a .git directory could write there; read .git with cat, ls or grep")
  if (trig != "" && runner_seen)
    found("a runner (sh -c, eval, python, awk, sed, make and the like) in a command the guard reads in full because " trig " can write what the guard cannot read; run the plain command on its own. A runner passes when the command names none of these (awk -f prog.awk file passes), so keep the .git path, hooksPath, find action or --output out of the command line that starts a program")
  if (hp && wrote)
    found("a command that names core.hooksPath and also writes a file could set it in a git config file; hooksPath is changed by the operator")
  if (tl0 ~ /git_config/ && (hp || tl0 ~ /alias\./))
    found("a GIT_CONFIG_ variable in a command that names hooksPath or an alias could set it for git; hooksPath is changed by the operator")
  if (tl0 ~ /ripgrep_config_path/)
    found("RIPGREP_CONFIG_PATH makes rg read options, including --pre, from a file the hook cannot see; rg without it is allowed")
  if (trig != "" && dyn_cmd)
    found("a command word that is an expansion or glob, in a command the guard reads in full because " trig ", cannot be read; write the command out")

  for (p = 1; p <= np; p++) print "P\t" PATHS[p]
  for (p = 1; p <= ns; p++) print "S\t" SRCS[p]
  for (p = 1; p <= ncd; p++) print "C\t" CD[p]
  if (wrote) print "W\t1"
  print "OK"
}
'

# Entry point. Each check below either passes, refuses, or hands over to failsafe when it cannot run.
set -f
INPUT="$(cat)"
[ -n "$INPUT" ] || exit 0
if ! command -v jq >/dev/null 2>&1; then
  # Without jq the tool is unknown. Input that names Bash is read as a Bash command, with the stricter test.
  case "$INPUT" in
    *Bash*) failsafe "jq not found on PATH" "$INPUT" raw ;;
    *) failsafe "jq not found on PATH" ;;
  esac
fi
if ! printf '%s' "$INPUT" | jq -e 'type == "object"' >/dev/null 2>&1; then
  case "$INPUT" in
    *Bash*) failsafe "hook input is not a JSON object" "$INPUT" raw ;;
    *) failsafe "hook input is not a JSON object" ;;
  esac
fi

TOOL="$(printf '%s' "$INPUT" | jq -r '.tool_name // empty' 2>/dev/null)"
case "$TOOL" in
  Edit | Write | MultiEdit | NotebookEdit | Bash) ;;
  *) exit 0 ;;
esac

# The working directory of the call. Relative paths are read against it. Without one, the hook's own directory is used.
CWD="$(printf '%s' "$INPUT" | jq -r '.cwd // empty' 2>/dev/null)"
[ -n "$CWD" ] || CWD="$PWD"
case "$CWD" in
  /*) ;;
  *) CWD="$PWD/$CWD" ;;
esac

case "$TOOL" in
  Edit | Write | MultiEdit | NotebookEdit)
    for field in file_path notebook_path; do
      FP="$(printf '%s' "$INPUT" | jq -r --arg f "$field" '.tool_input[$f] // empty' 2>/dev/null)"
      [ -n "$FP" ] || continue
      if in_git "$FP"; then
        deny "$TOOL on $FP is refused: the path ${IG_WHY:-is, or resolves into, a .git directory or is a git config file, where a file would plant a git hook or change git config}"
      fi
    done
    exit 0
    ;;
esac

CMD="$(printf '%s' "$INPUT" | jq -r '.tool_input.command // empty' 2>/dev/null)"
[ -n "$CMD" ] || exit 0

CWDGIT=0
in_git "$CWD" && CWDGIT=1
# Work is bounded so that no command text can run the guard past its time limit (a call whose hook times out is not
# stopped unless the entry says onFailure block). A command over 32768 bytes is not scanned; it takes the fail-closed
# path, which refuses it when it could name .git, hooksPath or a protected target, or could carry a route of rule 4
# (raw_gitprog), and lets plain text through.
if [ "${#CMD}" -gt 32768 ]; then
  failsafe "the command is over 32768 bytes, which is more than the guard will read" "$CMD" dec
fi
command -v awk >/dev/null 2>&1 || failsafe "awk not found on PATH" "$CMD" dec

# The command goes in on stdin. LC_ALL=C makes every comparison in the scanner bytewise.
RES="$(printf '%s' "$CMD" | CWDGIT="$CWDGIT" LC_ALL=C awk "$AWK_WG" 2>/dev/null)"
AWK_RC=$?
[ "$AWK_RC" -eq 0 ] || failsafe "awk failed while reading the command" "$CMD" dec

TAB="$(printf '\t')"
HAS_W=0
SAW_OK=0
CD_GIT=""
CD_WHY=""
PATH_GIT=""
PATH_WHY=""
SRC_GIT=""
SRC_WHY=""
CDLIST=""
RELLIST=""
NL='
'

# rel_add <path>: keep a relative target or source, to be judged again against each directory the command changes into.
rel_add() {
  case "$1" in
    /* | "~" | "~/"*) ;;
    *) RELLIST="$RELLIST$1$NL" ;;
  esac
}

# tilde_fix <path>: the shell expands an unquoted leading ~ (unq has already turned a quoted one into ./~...). ~ and ~/
# are HOME, which in_git and the cd code read. ~+ is the working directory ($PWD, which a cd changes), so ~+ and ~+/x
# are read as . and ./x, a relative path judged against each cd directory like any other. Every other tilde prefix
# (~user, ~-, the directory-stack forms ~N, ~+N, ~-N) names a folder the guard cannot know, so TF_BAD is set and the
# caller refuses. TF_OUT is the path to judge.
tilde_fix() {
  TF_BAD=0
  TF_OUT="$1"
  case "$1" in
    "~" | "~/"*) ;;
    "~+") TF_OUT="." ;;
    "~+/"*) TF_OUT=".${1#\~+}" ;;
    "~"*) TF_BAD=1 ;;
  esac
}

# The reason given for a target or source that starts with a tilde prefix the guard cannot resolve.
TILDE_WHY="starts with a tilde prefix the guard cannot resolve (~user, ~- or a directory-stack ~N: the shell expands it to a folder the guard does not know); spell the path out in full, or quote it if a file literally named ~... is meant (for example '~foo')"
CD_TILDE=""

OLDIFS="$IFS"
IFS="$NL"
for line in $RES; do
  case "$line" in
    "D$TAB"*) deny "${line#D$TAB}" ;;
    "W$TAB"*) HAS_W=1 ;;
    OK) SAW_OK=1 ;;
    "P$TAB"*)
      tilde_fix "${line#P$TAB}"
      [ "$TF_BAD" = 0 ] || deny "a write-capable command or redirect has a target (${line#P$TAB}) that $TILDE_WHY"
      if [ -z "$PATH_GIT" ] && in_git "$TF_OUT"; then PATH_GIT="$TF_OUT"; PATH_WHY="$IG_WHY"; fi; rel_add "$TF_OUT" ;;
    "S$TAB"*)
      tilde_fix "${line#S$TAB}"
      [ "$TF_BAD" = 0 ] || deny "a command links to or moves a source (${line#S$TAB}) that $TILDE_WHY"
      if [ -z "$SRC_GIT" ] && in_git "$TF_OUT"; then SRC_GIT="$TF_OUT"; SRC_WHY="$IG_WHY"; fi; rel_add "$TF_OUT" ;;
    "C$TAB"*)
      tilde_fix "${line#C$TAB}"
      if [ "$TF_BAD" = 1 ]; then CD_TILDE="${line#C$TAB}"; continue; fi
      if [ -z "$CD_GIT" ] && in_git "$TF_OUT"; then CD_GIT="$TF_OUT"; CD_WHY="$IG_WHY"; fi; CDLIST="$CDLIST$TF_OUT$NL" ;;
  esac
done
IFS="$OLDIFS"

# A run that never printed its final line did not finish: empty output with exit 0 is not a pass.
[ "$SAW_OK" = 1 ] || failsafe "awk did not finish the scan" "$CMD" dec

# A cd to ~user, ~- or a directory-stack form moves to a folder the guard cannot know; a write after it could land in
# a .git directory there. Refused only when the command writes, so reading after such a cd still passes.
if [ -n "$CD_TILDE" ] && [ "$HAS_W" = 1 ]; then
  deny "the command changes into a directory ($CD_TILDE) that $TILDE_WHY, and then writes"
fi

# A relative target after a cd is written in the directory the cd moved into, not in .cwd: cd src && cp x ../hl-config
# writes next to src, and cd src; cd ../link; cp x pre-commit writes in link. So each directory a cd names is read
# twice, against .cwd and against the directory of the cd before it (chained), and is judged as a cd target; and every
# relative target and source is judged again inside each of those directories. At most 64 checks are made; a command
# that needs more is refused, since each check costs several processes.
if [ -n "$CDLIST" ]; then
  CHAIN="$CWD"
  NCHK=0
  IFS="$NL"
  for cdt in $CDLIST; do
    case "$cdt" in
      /*) cd1="$cdt"; cd2="$cdt" ;;
      "~") cd1="$HOME"; cd2="$HOME" ;;
      "~/"*) cd1="$HOME/${cdt#\~/}"; cd2="$cd1" ;;
      *) cd1="$CWD/$cdt"; cd2="$CHAIN/$cdt" ;;
    esac
    CHAIN="$cd2"
    for cdd in "$cd1" "$cd2"; do
      NCHK=$((NCHK + 1))
      [ "$NCHK" -le 64 ] || deny "the command changes directory and then writes relative paths, which needs more than 64 checks, more than the guard will make; run the work in smaller commands"
      if [ -z "$CD_GIT" ] && in_git "$cdd"; then CD_GIT="$cdd"; CD_WHY="$IG_WHY"; fi
      for relp in $RELLIST; do
        NCHK=$((NCHK + 1))
        [ "$NCHK" -le 64 ] || deny "the command changes directory and then writes relative paths, which needs more than 64 checks, more than the guard will make; run the work in smaller commands"
        if [ -z "$PATH_GIT" ] && in_git "$cdd/$relp"; then PATH_GIT="$cdd/$relp"; PATH_WHY="$IG_WHY"; fi
      done
      [ "$cd1" = "$cd2" ] && break
    done
  done
  IFS="$OLDIFS"
fi

if [ -n "$PATH_GIT" ]; then
  deny "a write-capable command or redirect has a target ($PATH_GIT) that ${PATH_WHY:-resolves into a .git directory through a symlink or relative path, which could plant a git hook or change .git/config}"
fi
if [ -n "$SRC_GIT" ]; then
  deny "a command links to or moves a source ($SRC_GIT) that ${SRC_WHY:-resolves into a .git directory or is a git config file, through a symlink or relative path}; a link to it is a second name for a file git reads or runs, and moving it changes the git directory"
fi
if [ -n "$CD_GIT" ] && [ "$HAS_W" = 1 ]; then
  deny "the command changes into a directory ($CD_GIT) that ${CD_WHY:-resolves into a .git directory} and then writes; a relative target there plants a hook"
fi

exit 0
