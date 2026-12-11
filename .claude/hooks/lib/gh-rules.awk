# gh-rules.awk
#
# The shared gh rules: the one place that says what `gh` may run, and at which tier. The
# orchestrator guard reads it (tier "read"), and gh-guard.sh reads it for the subagents (tier "read" or
# "write", by caller). Neither guard carries a copy of a rule.
#
# How it is loaded. orchestrator-guard.sh puts this file's text in front of its own awk program and runs
# the two as one program. So the functions here share one namespace with the guard's helpers: found(),
# unq(), longopt(), the word array w[], the quoted-text arrays QT[] and QD[], the count nq and the
# skeleton sk0. This file is not runnable alone; it calls those helpers. Read it inside the guard.
#
# The tier arrives as the awk variable GH_TIER, set with -v. "read" and "write" are the two values
# accepted. Any other value, or an unset one, is refused: gh_check fails closed on it.
#
# Entry point. gh_check(from, last) judges the words w[from..last] that follow a `gh` command word. The
# guard's check_reader calls it. Every refusal goes through found(), which ends the program with the reason.
#
# Tiers.
#   read   gh_read_form: the listed read forms, and gh api as GET or query-only graphql (see gh_api). gh_version_form:
#          `gh version` and `gh --version` with no other word, in every tier. The output flags of every call are
#          judged by gh_output_flags, in every tier (see below).
#   write  everything read accepts, plus gh_write_form: pr create, edit, comment, ready (with --undo);
#          issue create, comment, edit; run rerun. A --body-file that names a secret-looking path is refused
#          (gh_body_file), and --delete-last is refused. Nothing else is accepted in this tier.
#
# Output flags. gh_output_flags judges them once in gh_check, for every subcommand and for gh api, before any
# subcommand rule runs. What it refuses:
#   --jq and -q programs. A program that names env, input, import, include, module, $ or __loc__ is refused
#          (gh_jq_refused), because gh runs its built-in jq and those words can print the environment (GH_TOKEN and
#          any other variable) or a file. Any $ is refused, as is a word that merely contains one of them, such as
#          environment. Other programs reach the caller as gh prints them.
#          No word is skipped or read as another flag's value: when the call holds any possible jq flag (--jq, --jq=,
#          or a single-dash word with a q in it), every word of the call must pass gh_jq_refused. Over-refusal: a title,
#          search, label, repo or endpoint holding env, input, import, include, module or $ is refused in such a call.
#   --template. It formats output with a Go template program, which the guard does not read. Refused on every call.
#   -T and -t. -T is --template where gh has it (pr create, issue create), and -t is --template on every read form and
#          on gh api. Any single-dash word holding T is refused, and on read forms and gh api any holding t, except a
#          word starting with -R or -X (-R takes a repo value and -X a method, so a t after them is part of the value;
#          -Rt is allowed as a repo value, and -Xt is refused by the method check). That exemption assumes no gh form
#          defines -R or -X as a boolean flag; checked against the gh 2.45.0 help text. On pr create, pr edit, issue create and issue edit, -t is --title, allowed only as a
#          standalone word. Over-refusal: attached values such as -bTEST or -ttitle are refused.
# What is not refused. gh api GET can read anything the token can read, private repositories and org data included.
# The output of an allowed form reaches the caller in full. The output flags narrow the ways the token can be printed;
# they do not guarantee that the token, or any secret, cannot leave through an allowed read.
#
# The Never list. gh_never, the merge names in gh_api (graphql arguments only) and the merge endpoints in
# gh_merge_path are refused in every tier. gh_check runs them before it asks any tier for a form, so no tier
# can reach them. Default-deny is the backstop: a subcommand in neither gh_read_form nor gh_write_form is
# refused, so a Never word that the lists miss still cannot run.
#
# Portability. POSIX awk only: no gensub, no gawk-only functions, no -e. Runs under gawk, mawk and BSD awk.

# gh_web(from, last): --web opens a browser, and -w is its short form. Any short cluster holding w is
# refused too, because -w also names --workflow in some gh commands; over-refusal is the design here.
function gh_web(from, last,   q, u) {
  for (q = from; q <= last; q++) {
    if (w[q] == "") continue
    u = unq(w[q])
    if (u ~ /^--web/ || u ~ /^-[A-Za-z]*w/) found("`gh --web` (or -w) opens a browser; gh output is read in the terminal")
  }
}

# gh_escaped(i): true when gh word i carries a backslash escape, unquoted or inside double quotes. An
# unquoted escape is left in the skeleton as \~ (or a bare \ for an escaped ;). Double-quoted text keeps
# its backslashes in QT, so a backslash there marks the word too. Single quotes take no escape.
function gh_escaped(i,   s, p, q, idx) {
  if (w[i] ~ /\\/) return 1
  s = w[i]
  while ((p = index(s, "\001")) > 0) {
    q = index(s, "\002")
    idx = substr(s, p + 1, q - p - 1)
    if (QD[idx] && QT[idx] ~ /\\/) return 1
    s = substr(s, q + 1)
  }
  return 0
}

# gh_repo(from, last): every -R or --repo value, in any spelling and before or after the subcommand,
# must hold at most one /. A value with more is host-qualified (host/owner/repo), which is not read.
function gh_repo(from, last,   m, u, v, n, hit) {
  for (m = from; m <= last; m++) {
    if (w[m] == "") continue
    u = unq(w[m])
    v = ""; hit = 0
    if (u == "-R" || u == "--repo") { hit = 1; if (m + 1 <= last) v = unq(w[m + 1]) }
    else if (u ~ /^--repo=/) { hit = 1; v = substr(u, 8) }
    else if (u ~ /^-R./) { hit = 1; v = substr(u, 3) }
    if (!hit) continue
    n = gsub(/\//, "/", v)
    if (n > 1) found("`gh` -R or --repo value has more than one /; a host-qualified repository is not read")
  }
}

# hdr_refused(v): true when a -H or --header value names a header the guard refuses: override,
# authorization or x-http, in any letter case. Other headers are not read.
function hdr_refused(v) {
  return (tolower(v) ~ /override|authorization|x-http/)
}

# gh_pct(p): p with its %XX escapes decoded, in either hex case. The API decodes a path before it routes it, so
# an encoded letter (%6d is m) or slash (%2f) must be read as what it stands for. Decoding repeats up to three
# times, so a doubly encoded spelling such as %256d is read too.
function gh_pct(p,   pass, out, i, c, h, hx, v) {
  hx = "0123456789abcdef"
  for (pass = 0; pass < 3 && index(p, "%") > 0; pass++) {
    out = ""
    i = 1
    while (i <= length(p)) {
      c = substr(p, i, 1)
      if (c == "%" && i + 2 <= length(p)) {
        h = tolower(substr(p, i + 1, 2))
        if (h ~ /^[0-9a-f][0-9a-f]$/) {
          v = (index(hx, substr(h, 1, 1)) - 1) * 16 + (index(hx, substr(h, 2, 1)) - 1)
          out = out sprintf("%c", v)
          i += 3
          continue
        }
      }
      out = out c
      i++
    }
    if (out == p) break
    p = out
  }
  return p
}

# gh_merge_path(p): true when a gh api endpoint names a merge: a /merges path segment, or /pulls/<n>/merge.
# The path is decoded (gh_pct), lower-cased, has repeated slashes collapsed and /./ segments removed, so the
# encoding, the case and the spelling of the slashes do not hide it. A leading slash is added so that a path
# with no leading slash matches the same way. A query or fragment (? or #) ends the path segment.
function gh_merge_path(p,   s) {
  s = "/" tolower(gh_pct(p))
  gsub(/\/+/, "/", s)
  gsub(/\/\.\//, "/", s)
  return (s ~ /\/merges([\/?#]|$)/ || s ~ /\/pulls\/[^\/]*\/merge([\/?#]|$)/)
}

# gh_text_flags(): sets MUTX from the whole command, in any letter case, quoted or not. MUTX is the word
# mutation; it blocks gh api graphql, the one place where query text could change the server. Called once
# per gh_check. The merge names are not read here: gh_api reads them from the arguments of its own graphql
# call (see there), so a merge name in some other part of the command, such as a PR body, does not refuse it.
function gh_text_flags(   k, s) {
  MUTX = 0
  for (k = 1; k <= nq; k++) {
    s = tolower(QT[k])
    if (s ~ /mutation/) MUTX = 1
  }
  s = tolower(unq(sk0))
  if (s ~ /mutation/) MUTX = 1
}

# gh_jq_refused(v): true when a --jq or -q program holds a word or character that can read the environment or a
# file, or load a module. gh's built-in jq runs the program itself, so env, $ENV and input would print GH_TOKEN or
# another file into the agent's output. The test is a plain substring match on the lower-cased program, so a longer
# word that holds one of these (environment, importance) is refused too; over-refusal is the design here. Any $ is
# refused: gh gives no --arg, so no legitimate filter needs a $ variable, and $ENV and $__loc__ are the ones to stop.
function gh_jq_refused(v,   s) {
  s = tolower(v)
  return (s ~ /env/ || s ~ /input/ || s ~ /import/ || s ~ /include/ || s ~ /module/ || s ~ /__loc__/ || index(s, "$") > 0)
}

# gh_api(from, last): the arguments of `gh api`. A REST call is read-only only as GET, and it may carry
# no field and no --input, since those make it a request body. A graphql call may POST, but only with
# query=... text and plain name=value variables, never a file (a value starting with @), never --input,
# and never the word mutation. Option values are read as the shell passes them, quotes removed.
# The shorthand value flags are -X -F -f -H -q -t -p, and the long ones take the same values. The values of --jq
# and -q are read here only to skip them; their programs and the --template and -t flags are judged by gh_output_flags
# in gh_check, for every subcommand, before this function is called.
# GAF holds the -f, -F, --field and --raw-field values, in order.
# A merge endpoint is refused whatever the method, so the merge path check runs before the method check.
function gh_api(from, last,   m, u, nm, val, hasval, cl, k, c, rest, path, haspath, meth, hasmeth, nin, nf, fv, fval, gql, mu, i, endopts) {
  path = ""; haspath = 0; meth = ""; hasmeth = 0; nin = 0; nf = 0; endopts = 0
  split("", GAF)
  m = from
  while (m <= last) {
    if (w[m] == "") { m++; continue }
    u = unq(w[m])
    if (!endopts && u == "--") { endopts = 1; m++; continue }
    if (endopts || u == "-" || u !~ /^-/) {
      # gh api takes one endpoint. After --, a flag-shaped word is positional, so it is refused here too.
      if (haspath) found("`gh api` takes one endpoint; a second word is refused")
      path = u; haspath = 1
      m++; continue
    }
    if (u ~ /^--/) {
      nm = substr(u, 3); hasval = 0; val = ""
      if (index(nm, "=") > 0) { val = substr(nm, index(nm, "=") + 1); nm = substr(nm, 1, index(nm, "=") - 1); hasval = 1 }
      if (nm == "method" || nm == "field" || nm == "raw-field" || nm == "header" || nm == "jq" || nm == "template" || nm == "preview" || nm == "cache") {
        if (!hasval) {
          if (m + 1 > last) found("`gh api " u "` has no value")
          val = unq(w[m + 1]); m++
        }
        if (nm == "header" && hdr_refused(val)) found("`gh api` sets a -H or --header value the guard refuses (override, authorization or x-http)")
        if (nm == "method") { hasmeth = 1; meth = val }
        else if (nm == "field" || nm == "raw-field") { nf++; GAF[nf] = val }
      }
      else if (nm == "input") {
        # --input takes a file name, which is read as its value, so the name is not a second word.
        nin = 1
        if (!hasval) { if (m + 1 > last) found("`gh api " u "` has no value"); m++ }
      }
      else if (!(nm == "include" || nm == "paginate" || nm == "slurp" || nm == "silent" || nm == "verbose"))
        found("`gh api " u "` is an option the guard does not read")
      m++; continue
    }
    cl = substr(u, 2)
    for (k = 1; k <= length(cl); k++) {
      c = substr(cl, k, 1)
      if (c == "X" || c == "F" || c == "f" || c == "H" || c == "q" || c == "t" || c == "p") {
        rest = substr(cl, k + 1)
        if (substr(rest, 1, 1) == "=") rest = substr(rest, 2)
        if (rest == "") {
          if (m + 1 > last) found("`gh api -" c "` has no value")
          rest = unq(w[m + 1]); m++
        }
        if (c == "X") { hasmeth = 1; meth = rest }
        else if (c == "F" || c == "f") { nf++; GAF[nf] = rest }
        else if (c == "H" && hdr_refused(rest)) found("`gh api` sets a -H or --header value the guard refuses (override, authorization or x-http)")
        break
      }
      if (c == "i" || c == "h") continue
      found("`gh api " u "` has an option the guard does not read")
    }
    m++
  }
  if (!haspath) found("`gh api` has no endpoint")
  if (path ~ /:\/\// || substr(path, 1, 2) == "//") found("`gh api` endpoint contains :// or starts with //; only a path under the API is read")
  if (gh_merge_path(path)) found("`gh api` path names a merge endpoint (/merges or /pulls/<n>/merge); merging stays with the operator in every tier")
  gql = (path == "graphql")
  if (gql) {
    # Merge names are read from this call's own arguments only: the query is in them, and nothing else is.
    for (k = from; k <= last; k++) {
      if (w[k] == "") continue
      if (tolower(unq(w[k])) ~ /mergepullrequest|enablepullrequestautomerge|mergebranch/)
        found("`gh api graphql` text names a merge mutation (mergePullRequest, enablePullRequestAutoMerge or mergeBranch); merging stays with the operator in every tier")
    }
  }
  if (hasmeth) {
    mu = toupper(meth)
    if (mu != "GET" && (!gql || mu != "POST")) found("`gh api -X " meth "` can change the server; the orchestrator reads with GET (graphql may also POST)")
  }
  if (!gql) {
    if (nf > 0 || nin) found("`gh api` with -f, -F, --field, --raw-field or --input sends a request body, which is a write; the orchestrator reads with GET only")
    return
  }
  if (nin) found("`gh api graphql --input` reads the request from a file")
  for (i = 1; i <= nf; i++) {
    fv = GAF[i]
    if (fv !~ /^[A-Za-z_][A-Za-z0-9_]*=/) found("`gh api graphql` field `" fv "` is not query=... or a plain name=value")
    fval = substr(fv, index(fv, "=") + 1)
    if (substr(fval, 1, 1) == "@") found("`gh api graphql` field value starts with @, which reads a file")
  }
  if (MUTX) found("`gh api graphql` with the word mutation in the command; the orchestrator reads only")
}

# gh_never(from, last, top, sec): the forms refused in every tier. They are checked before any tier asks
# for a form, so the write tier cannot reach them. from is the index of the subcommand word top.
function gh_never(from, last, top, sec,   q, u, val) {
  if (top == "pr" && sec == "merge")
    found("`gh pr merge` is refused in every tier, with any flag (--auto included): merging stays with the operator")
  if (top == "pr" && sec == "review") {
    for (q = from + 2; q <= last; q++) {
      if (w[q] == "") continue
      u = unq(w[q])
      if (longopt(u, "approve") || (u ~ /^-[A-Za-z]*a/ && u !~ /^--/))
        found("`gh pr review` with --approve or -a is refused in every tier: approving stays with the operator")
    }
  }
  if (top == "repo" && sec ~ /^(delete|edit|archive|rename|unarchive)$/)
    found("`gh repo " sec "` changes a repository: repository settings stay with the operator in every tier")
  if (top == "ruleset")
    found("`gh ruleset` is refused in every tier: rulesets and branch protection stay with the operator")
  if (top == "secret") found("`gh secret` is refused in every tier: secrets stay with the operator")
  if (top == "variable") found("`gh variable` is refused in every tier: variables stay with the operator")
  if (top == "auth" && sec != "status")
    found("`gh auth " sec "` is refused in every tier: only `gh auth status` is read, and credentials stay with the operator")
  if (top == "auth" && sec == "status") {
    # -t and --show-token print the token itself, which is what auth token does.
    for (q = from + 2; q <= last; q++) {
      if (w[q] == "") continue
      u = unq(w[q])
      if (u ~ /^--show-token/ || (u ~ /^-[A-Za-z]*t/ && u !~ /^--/))
        found("`gh auth status` with -t or --show-token prints the token; credentials stay with the operator")
    }
  }
  if (top == "alias") found("`gh alias` is refused in every tier: aliases can run any command")
  if (top == "extension") found("`gh extension` is refused in every tier: extensions can run any program")
  if (top == "config" && sec == "set") found("`gh config set` is refused in every tier: gh's own settings stay with the operator")
  if (top == "release" && sec ~ /^(create|delete|edit|upload)$/)
    found("`gh release " sec "` is refused in every tier: releases stay with the operator")
  if (top == "workflow" && sec ~ /^(run|enable|disable)$/)
    found("`gh workflow " sec "` is refused in every tier: running or switching workflows stays with the operator")
  if (top == "issue" || top == "pr") {
    # Assigning an issue or PR to Copilot is refused whatever the subcommand, so a later write form inherits it.
    for (q = from + 1; q <= last; q++) {
      if (w[q] == "") continue
      if (gh_assign_copilot(q, last))
        found("assigning an issue or PR to Copilot is refused in every tier: that stays with the operator")
    }
  }
}

# gh_assign_copilot(q, last): true when word q is an assignee flag whose value names Copilot. The long flags are
# --assignee, --assignees, --add-assignee and --add-assignees, in any letter case of the flag name; the value
# follows = or is the next word. The short flag -a is read as -a VALUE, -a=VALUE or -aVALUE, and inside a cluster
# such as -ta. The value is matched in any letter case, so Copilot, @copilot and copilot-swe-agent all count, and
# so does a comma list that names one of them.
function gh_assign_copilot(q, last,   u, val, k, rest) {
  u = unq(w[q])
  if (u ~ /^--/) {
    if (tolower(u) !~ /^--(add-)?assignees?(=|$)/) return 0
    val = ""
    if (index(u, "=") > 0) val = substr(u, index(u, "=") + 1)
    else if (q + 1 <= last) val = unq(w[q + 1])
  } else if (u ~ /^-[A-Za-z]*a/) {
    k = index(u, "a")
    rest = substr(u, k + 1)
    if (substr(rest, 1, 1) == "=") rest = substr(rest, 2)
    if (rest == "" && q + 1 <= last) rest = unq(w[q + 1])
    val = rest
  } else return 0
  return (tolower(val) ~ /copilot/)
}

# gh_read_form(top, sec): true when top and sec are a read form of the read tier. See the header.
function gh_read_form(top, sec,   ok) {
  ok = 0
  if (top == "pr") ok = (sec ~ /^(view|diff|checks|list|status)$/)
  else if (top == "run") ok = (sec ~ /^(list|view)$/)
  else if (top == "search") ok = (sec ~ /^(prs|issues|code|commits|repos)$/)
  else if (top == "issue") ok = (sec ~ /^(list|view|status)$/)
  else if (top == "repo") ok = (sec == "view")
  else if (top == "label") ok = (sec == "list")
  else if (top == "release") ok = (sec ~ /^(list|view)$/)
  else if (top == "workflow") ok = (sec ~ /^(list|view)$/)
  else if (top == "project") ok = (sec ~ /^(list|view|item-list|field-list)$/)
  else if (top == "auth") ok = (sec == "status")
  return ok
}

# gh_secret_path(p): true when path p looks like a secret file, so that a --body-file cannot send it to GitHub:
# .env, .env.<anything>, any path that ends in /.env or holds /.env. in it, and *.pem and *.key. Any letter case.
function gh_secret_path(p,   s, b) {
  s = tolower(p)
  b = s
  sub(/.*\//, "", b)
  if (b == ".env" || b ~ /^\.env\./ || b ~ /\.(pem|key)$/) return 1
  if (s ~ /\/\.env\./) return 1
  return 0
}

# gh_body_file(from, last): refuses a --body-file (or -F) whose value is a secret-looking path (gh_secret_path).
# The value is read in every spelling: --body-file VALUE, --body-file=VALUE, -F VALUE, -FVALUE, -F=VALUE, and a
# short cluster holding F. The value - (stdin) is not a file and is allowed. Only the file's name is judged here;
# a file that is a link to a secret under an ordinary name is not seen.
function gh_body_file(from, last,   m, u, v, hit, rest) {
  for (m = from; m <= last; m++) {
    if (w[m] == "") continue
    u = unq(w[m])
    v = ""; hit = 0
    if (u == "--body-file" || u == "-F") { hit = 1; if (m + 1 <= last) v = unq(w[m + 1]) }
    else if (u ~ /^--body-file=/) { hit = 1; v = substr(u, 13) }
    else if (u ~ /^-[A-Za-z]*F/ && u !~ /^--/) {
      hit = 1
      rest = substr(u, index(u, "F") + 1)
      if (substr(rest, 1, 1) == "=") rest = substr(rest, 2)
      if (rest == "" && m + 1 <= last) rest = unq(w[m + 1])
      v = rest
    }
    if (hit && gh_secret_path(v))
      found("`gh` --body-file names a secret-looking path (.env, .env.*, *.pem or *.key); a secret file is not sent to GitHub")
  }
}

# gh_write_form(top, sec, from, last): the write tier's forms, and returns 1 when the form is accepted, 0 when it
# is not. The forms: pr create, edit, comment, ready (with --undo); issue create, comment, edit; run rerun. Any
# other form returns 0, so the write tier reaches nothing else. A body read from a file is checked by gh_body_file.
# --delete-last deletes the last comment, which is a deletion this tier is not given, so it is refused.
function gh_write_form(top, sec, from, last,   ok, m, u) {
  ok = 0
  if (top == "pr") ok = (sec ~ /^(create|edit|comment|ready)$/)
  else if (top == "issue") ok = (sec ~ /^(create|comment|edit)$/)
  else if (top == "run") ok = (sec == "rerun")
  if (!ok) return 0
  gh_body_file(from, last)
  for (m = from; m <= last; m++) {
    if (w[m] == "") continue
    u = unq(w[m])
    if (u == "--delete-last")
      found("`gh " top " " sec " --delete-last` deletes the last comment; deletion is refused in the write tier")
  }
  return 1
}

# gh_version_form(from, last): true when the words are exactly `version` or `--version`, and nothing follows.
# gh prints its version and reads nothing else, so every tier may run it. A word after either is not this form.
function gh_version_form(from, last,   u) {
  if (last != from) return 0
  u = unq(w[from])
  return (u == "version" || u == "--version")
}

# gh_output_flags(from, last, top, sec): the output flags of one gh call, judged for every subcommand and for gh api,
# before any subcommand rule. sec is "" for gh api. Every word from the top word on is read, options or not, and no
# word is ever skipped or taken as the value of another, so the guard never has to know how pflag splits a cluster or
# which flag takes a value. A word that is only a value is therefore judged like any other word (over-refusal, by design).
# jq. A word is a possible jq flag when it is --jq, starts with --jq=, or is a single-dash word with a q anywhere in it
# (-q, -qX, -sq, -Rq...). When the call holds any such word, EVERY word of the call must pass gh_jq_refused: the
# program may be in the next word, in an attached value, or in a word a misread flag made look like a value, and the
# guard does not try to tell which. gh_jq_refused refuses env, input, import, include, module, $ and __loc__.
# Cost: in a call that also holds a possible jq flag, a title, search, label, repo name or endpoint that contains one
# of those substrings (environment, input, include, $) is refused.
# Templates. --template and --template=... are refused in every spelling. Where -t is --template (every read form and
# gh api), any single-dash word holding t or T is refused, except a word that starts with -R (a repo) or -X
# (a method, as in -XGET), whose rest is that flag's value.
# Where -t is --title (pr create, pr edit, issue create, issue edit), -t is allowed only as a standalone word, and any
# single-dash word holding T is refused (-T is --template on pr create and issue create). A cluster or attached value
# that holds a t, such as -ttitle or -bt, or a T, such as -bTEST, is refused: over-refusal, accepted so that no cluster
# has to be walked.
function gh_output_flags(from, last, top, sec,   q, u, tmpl_t, jqmode) {
  tmpl_t = !((top == "pr" || top == "issue") && sec ~ /^(create|edit)$/)
  jqmode = 0
  for (q = from; q <= last; q++) {
    if (w[q] == "") continue
    u = unq(w[q])
    if (u == "--jq" || u ~ /^--jq=/ || (u ~ /^-[^-]/ && index(u, "q") > 0)) jqmode = 1
    if (u ~ /^--template(=|$)/)
      found("`gh` --template formats output with a Go template program, which the guard does not read; output is read as plain text")
    if (u ~ /^-[^-]/ && u !~ /^-[RX]/) {
      if (index(u, "T") > 0) found("`gh` -T is --template (pr create, issue create), which formats output or sets a body from a Go template the guard does not read")
      if (index(u, "t") > 0 && (tmpl_t || u != "-t")) found("`gh` -t is --template on this form, which formats output with a Go template the guard does not read; output is read as plain text")
    }
  }
  if (!jqmode) return
  for (q = from; q <= last; q++) {
    if (w[q] == "") continue
    if (gh_jq_refused(unq(w[q]))) found("`gh` --jq or -q program names the environment, a file or a module (env, input, import, include, module, $ or __loc__); gh output is filtered with plain jq only")
  }
}

# gh_check(from, last): the arguments of gh. Global -R or --repo, with a value of at most one /, is a
# read target and is allowed. Then the output flags are judged (gh_output_flags), then the Never list, then the
# tier's forms. Every other word is refused, and so is any unknown subcommand, because aliases and extensions can
# run anything. See the header.
function gh_check(from, last,   m, u, top, sec, ok, q, s) {
  if (GH_TIER != "read" && GH_TIER != "write") found("the guard was given an unknown gh tier, so gh is refused")
  for (m = from; m <= last; m++) if (gh_escaped(m)) found("`gh` word with a backslash escape; the orchestrator reads gh commands with no escapes")
  # gh --version is a global option, which the loop below refuses, so the version forms are read before it.
  if (gh_version_form(from, last)) return
  gh_repo(from, last)
  m = from
  while (m <= last) {
    if (w[m] == "") { m++; continue }
    u = unq(w[m])
    if (u == "-R" || u == "--repo") { m += 2; continue }
    if (u ~ /^--repo=/ || u ~ /^-R./) { m++; continue }
    if (u ~ /^-/) found("`gh " u "` is a global option the guard does not read")
    break
  }
  if (m > last) found("`gh` with no subcommand; the orchestrator runs only the listed read forms")
  top = unq(w[m])
  gh_web(m, last)
  gh_text_flags()
  if (top == "api") { gh_output_flags(m, last, top, ""); gh_api(m + 1, last); return }
  # The subcommand is the first word after the top word that is not -R or --repo or the value of either, so
  # `gh pr -R o/r merge 1` reads merge. The only flag gh reads before the subcommand is -R or --repo, so any
  # other flag in that place is refused. Default-deny is the backstop: an unread sec fails the lists below.
  s = m + 1
  while (s <= last) {
    if (w[s] == "") { s++; continue }
    u = unq(w[s])
    if (u == "-R" || u == "--repo") { s += 2; continue }
    if (u ~ /^--repo=/ || u ~ /^-R./) { s++; continue }
    break
  }
  sec = (s <= last) ? unq(w[s]) : ""
  if (sec ~ /^-/) found("`gh " top "` has a flag before its subcommand; only -R or --repo may sit there")
  gh_never(m, last, top, sec)
  gh_output_flags(m, last, top, sec)
  ok = gh_read_form(top, sec)
  if (!ok && GH_TIER == "write") ok = gh_write_form(top, sec, m, last)
  # pr checks --watch and -i/--interval poll until the checks finish, so the command may not return.
  if (top == "pr" && sec == "checks") {
    for (q = m + 1; q <= last; q++) {
      if (w[q] == "") continue
      u = unq(w[q])
      if (u ~ /^--watch/ || u ~ /^--interval/ || u ~ /^-i/) found("`gh pr checks` with --watch or -i/--interval polls until the checks finish; the orchestrator reads them once")
    }
  }
  if (!ok) found("`gh " top " " sec "` is not on the gh read list for this tier (pr view, diff, checks, list, status; issue list, view, status; repo view; label list; release list, view; workflow list, view; project list, view, item-list, field-list; search prs, issues, code, commits, repos; auth status; run list, view; api; version and --version with no other word)")
}
