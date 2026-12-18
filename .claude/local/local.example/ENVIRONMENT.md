# Environment: local

Copy this folder to `.claude/local/local/` (or `.claude/local/<name>/`) and edit.
Everything under `.claude/local/` except `*.example` is gitignored.
Keep secrets out of this file: it is shown to Claude. Put them in `secrets.env`.

- **Kind:** local, non-production. Writes are allowed. Use `expected_environment: local` for Nexus MCP writes.
- **Site URL:** http://nexusdelta.local
- **WordPress root:** /Volumes/DATA/LocalSites/nexusdelta/app/public
- **Plugin under work:** /Volumes/DATA/LocalSites/nexusdelta/app/public/wp-content/plugins/airfleet-nexus-plugin
- **WP-CLI:** `wp --path=/Volumes/DATA/LocalSites/nexusdelta/app/public` (run only against this path)
- **MCP target:** nexuslocal
- **Never touch:** any staging or production host.
- **Credentials:** available as environment variables (see secrets.env.example); never print them.
