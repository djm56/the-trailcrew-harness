# Environment: local

Copy this folder to `.claude/local/local/` (or `.claude/local/<name>/`), remove `.example` from
`secrets.env.example`, and replace every example value below with your own.
Everything under `.claude/local/` except `*.example` folders is gitignored.
This file is shown to Claude: keep secrets out of it and put them in `secrets.env`.

This session works against the local development site. It is non-production and safe to write to.

## Site
- **Site URL:** http://example.local
- **WordPress root:** /path/to/LocalSites/example/app/public
- **Plugin under work:** /path/to/LocalSites/example/app/public/wp-content/plugins/example-plugin
- **Never touch:** any staging or production host.

## Shell and database
- **LOCAL_SHELL:** `/Users/you/Library/Application Support/Local/ssh-entry/<site-id>.sh` (Local's site shell; run `wp` and other site commands through it)
- **DB_SOCKET:** `/Users/you/Library/Application Support/Local/run/<site-id>/mysql/mysqld.sock` (connect to MySQL through this socket, not a TCP port)
- These are not environment variables. Use the paths above as written, and quote them: they contain a space.

## Login
- WordPress admin login is in `WP_ADMIN_USER` and `WP_ADMIN_PASSWORD`. Database login is in `DB_USER`, `DB_PASSWORD`, `DB_NAME` and `DB_HOST`. Never print their values.

## Browser
- Playwright runs headless and isolated, with no saved login. Log in at http://example.local/wp-login.php with the variables above.
- The QA allow-list (`.claude/qa.conf`) must include `http://example.local`.
