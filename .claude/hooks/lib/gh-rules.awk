# gh-rules.awk
#
# The shared gh rules: the one place that says what `gh` may run, and at which tier. The
# orchestrator guard reads it now (tier "read"). A later step of the github-access-tiers mission adds
# gh-guard.sh for the subagents, which reads the same file (tier "write" for the developer agents).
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
#   read   gh_read_form: the listed read forms, and gh api as GET or query-only graphql (see gh_api).
#   write  everything read accepts, plus what gh_write_form accepts. gh_write_form is the hook point for
#          the write subcommands. It accepts nothing yet, so the write tier behaves exactly as read until
#          the write forms are added there.
#
# The Never list. gh_never, the merge text in gh_text_flags, and the merge endpoints in gh_merge_path are
# refused in every tier. gh_check runs them before it asks any tier for a form, so no tier can reach them.
#
# Portability. POSIX awk only: no gensub, no gawk-only functions, no -e. Runs under gawk, mawk and BSD awk.

# gh_web(from, last): --web opens a browser, and -w is its short form. Any short cluster holding w is
# refused too, because -w also names --workflow in some gh commands; over-refusal is the design here.
function gh_web(from, last,   q, u) {
  for (q = from; q <= last; q++) {
    if (w[q] == "") continue
    u = unq(w[q])
    if (u ~ /^--web/ || u ~ /^-[A-Za-z]*w/) found("`gh --web` (or -w) opens a browser; the orchestrator reads gh output in the terminal")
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

# gh_merge_path(p): true when a gh api endpoint names a merge: a /merges path segment, or /pulls/<n>/merge.
# The path is lower-cased and a %2f is read as a slash first, so the case and the encoding do not hide it.
# A leading slash is added so that a path with no leading slash matches the same way.
function gh_merge_path(p,   s) {
  s = "/" tolower(p)
  gsub(/%2f/, "/", s)
  return (s ~ /\/merges([\/?]|$)/ || s ~ /\/pulls\/[^\/]*\/merge([\/?]|$)/)
}

# gh_text_flags(): sets MUTX and MERGX from the whole command, in any letter case, quoted or not.
# MUTX: the word mutation; it blocks gh api graphql, the one place where query text could change the server.
# MERGX: mergePullRequest, enablePullRequestAutoMerge or mergeBranch; these name the merge mutations, so the
# text is refused in every tier even when it is not in a mutation. Called once per gh_check.
function gh_text_flags(   k, s) {
  MUTX = 0
  MERGX = 0
  for (k = 1; k <= nq; k++) {
    s = tolower(QT[k])
    if (s ~ /mutation/) MUTX = 1
    if (s ~ /mergepullrequest|enablepullrequestautomerge|mergebranch/) MERGX = 1
  }
  s = tolower(unq(sk0))
  if (s ~ /mutation/) MUTX = 1
  if (s ~ /mergepullrequest|enablepullrequestautomerge|mergebranch/) MERGX = 1
}

# gh_api(from, last): the arguments of `gh api`. A REST call is read-only only as GET, and it may carry
# no field and no --input, since those make it a request body. A graphql call may POST, but only with
# query=... text and plain name=value variables, never a file (a value starting with @), never --input,
# and never the word mutation. Option values are read as the shell passes them, quotes removed.
# The shorthand value flags are -X -F -f -H -q -t -p, and the long ones take the same values.
# GAF holds the -f, -F, --field and --raw-field values, in order. A merge endpoint is refused whatever the
# method, so the merge path check runs before the method check.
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
      u = unq(w[q])
      if (u ~ /^--(add-)?assignees?(=|$)/) {
        val = ""
        if (index(u, "=") > 0) val = substr(u, index(u, "=") + 1)
        else if (q + 1 <= last) val = unq(w[q + 1])
        if (tolower(val) ~ /copilot/)
          found("assigning an issue or PR to Copilot is refused in every tier: that stays with the operator")
      }
    }
  }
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

# gh_write_form(top, sec, from, last): the write tier's forms. This is the hook point. The write subcommands
# (pr create, edit, comment, ready; issue create, comment, edit; run rerun) are accepted here by the write
# step of the mission. Until then it accepts nothing, so the write tier equals the read tier.
# Returns 1 when the form is accepted, 0 when it is not.
function gh_write_form(top, sec, from, last) {
  return 0
}

# gh_check(from, last): the arguments of gh. Global -R or --repo, with a value of at most one /, is a
# read target and is allowed. Then the Never list is checked, then the tier's forms. Every other word is
# refused, and so is any unknown subcommand, because aliases and extensions can run anything. See the header.
function gh_check(from, last,   m, u, top, sec, ok, q) {
  if (GH_TIER != "read" && GH_TIER != "write") found("the guard was given an unknown gh tier, so gh is refused")
  for (m = from; m <= last; m++) if (gh_escaped(m)) found("`gh` word with a backslash escape; the orchestrator reads gh commands with no escapes")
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
  sec = (m + 1 <= last) ? unq(w[m + 1]) : ""
  gh_web(m, last)
  gh_text_flags()
  if (MERGX) found("`gh` text names a merge mutation (mergePullRequest, enablePullRequestAutoMerge or mergeBranch); merging stays with the operator in every tier")
  gh_never(m, last, top, sec)
  if (top == "api") { gh_api(m + 1, last); return }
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
  if (!ok) found("`gh " top " " sec "` is not on the gh read list for this tier (pr view, diff, checks, list, status; issue list, view, status; repo view; label list; release list, view; workflow list, view; project list, view, item-list, field-list; search prs, issues, code, commits, repos; auth status; run list, view; api)")
}
