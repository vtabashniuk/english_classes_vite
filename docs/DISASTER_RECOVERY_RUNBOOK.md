# Disaster Recovery Runbook — English Classes CRM

**Gate S0 / 86.5.C–D | 2026-12-07 | Draft for repository review**

Companion files: [Production inventory](PRODUCTION_CONFIGURATION_INVENTORY.md), [Recovery checklist](DISASTER_RECOVERY_CHECKLIST.md).

## 1. Scope and safety

Backup V2 is a CRM database recovery package, not a complete Supabase project clone. Recovery of the older dump was exercised in a separate Supabase project; full restoration from V2 remains untested. No recovery write to the existing Production project is authorized by this runbook. A real incident cutover requires separate approval. Preserve old backups and evidence. Never use real user passwords or send invitations to real users during drills. Treat dumps, SQL metadata and restored personal data as confidential. Restrict test access and outbound mail, integrations and scheduled jobs before restoring data. Do not link the local CLI to a recovery target.

## 2. Backup and verification (implemented)

macOS, zsh, Homebrew libpq@17, git, jq, shasum, mktemp, local `node_modules/.bin/supabase` and authenticated CLI required. The scripts use `brew --prefix libpq@17`, `~/.config/english_classes/pgpass`, SSL mode require, and explicit source `postgres.zqanhujauejfaxywqckc@aws-0-eu-west-1.pooler.supabase.com:5432`, database postgres. Protect pgpass with mode 600; never print it. Backup commands read Production, not the linked CLI target. Do not run them when intending to back up a test project.

```sh
cd "$HOME/Projects/english_classes_vite" || exit 1
npm run backup:full
# Use the exact completed directory printed by the script.
npm run backup:verify -- "$HOME/Backups/english_classes/full_2026-12-06_22-08-11.ddRd1b3q"
```

`npm run backup:db` creates a public-only custom archive and SHA256 sidecar; it is NOT a DR backup. Full backup uses private staging (`umask 077`, directory mode 700), validates then publishes a uniquely named directory. Failed staging is removed by the script. The public backup publishes two files separately. Neither script encrypts its output. Keep encrypted off-device copies, restricted access, retention and periodic restore drills; do not store dumps in Git. Define RPO/RTO and retention with owner; not yet measured/agreed.

## 3. Backup V2 layout and limits

| File | Purpose |
|---|---|
| database.dump | custom-format public, auth, crm_private schema and data |
| database.sha256 | dump SHA256 |
| archive_contents.txt | pg_restore TOC |
| migration_history.sql | transactional INSERTs into supabase_migrations.schema_migrations (not migration execution) |
| manifest.json | versions, source, local Git state, counts, limitations |
| SHA256SUMS | exact 12-file checksum inventory |
| infrastructure/extensions.json | extension names, versions, schemas |
| infrastructure/cron_jobs.json | timezone and allowed job metadata |
| infrastructure/storage_inventory.json | bucket/object counts, bucket settings, storage policies |
| infrastructure/database_security.json | schemas, relations, column ACLs, routines, types, policies, default ACLs |
| infrastructure/edge_functions.json | deployment metadata, verify_jwt, entrypoint, digest where available |
| infrastructure/secrets_inventory.json | names and updated_at only |
| infrastructure/auth_config.json | manual configuration requirements, not actual Auth settings |

13 required files. Metadata queries use separate repeatable-read read-only transactions before/after pg_dump; equality checks cover migrations, extensions, cron, storage and security, not a shared snapshot. Edge and secret inventories collected afterward. Source code, secret values, Storage bytes, roles/memberships as a complete cluster dump, full Auth/API configuration and external services are not backed up. Owner/ACL are omitted from dump; JSON is evidence, not executable restore script. SHA256 detects corruption but is not a signature. Verifier checks exact checksum coverage, archive readability, eight critical TABLE DATA entries, manifest and inventory shapes/counts; it does not restore data or prove semantic correctness. Migration count is checked, not independently recomputed migration fingerprint from INSERT contents.

Storage must have zero buckets AND zero objects; unknown cron commands fail backup. Update backup capability before using nonempty Storage or adding new cron commands. Supported cron commands (exact strings):

```sql
select public.process_lesson_outcome_automation();
select public.process_recurring_series_horizons();
select public.expire_pending_lesson_reschedule_requests();
select public.dispatch_due_assignment_reminders();
delete from public.notifications where created_at < now() - interval '30 days'
```

## 4. Recovery preflight (offline)

Use a trusted verified backup and matching database/application/Edge source. The manifest local Git commit is NOT the deployed frontend commit; dirty=true means the commit alone cannot reproduce local scripts. Capture exact source for each deployed Edge Function and matching migrations, package-lock and application config from Git. Verify access to secrets in a separate protected store. Inspect manifest, TOC and inventories locally, not in a public chat. Never assume new project Auth schemas match the old versions.

```sh
BACKUP_DIR="$HOME/Backups/english_classes/full_2026-12-06_22-08-11.ddRd1b3q"
PG_BIN="$(brew --prefix libpq@17)/bin"
npm run backup:verify -- "$BACKUP_DIR"
"$PG_BIN/pg_restore" --list "$BACKUP_DIR/database.dump" | less
jq '{source,local_git,migrations,infrastructure,limitations}' "$BACKUP_DIR/manifest.json"
```

Stop on any verification failure. Review archive SQL offline if needed using `pg_restore --file=<private-local-file> ...` without a database destination; generated SQL contains confidential data. Verify actual source backup date, not directory name alone.

## 5. Target selection and isolation (mandatory before writes)

Existing drill target `nkfhlzuawptyzlczobvk` already contains restored data; do not blindly restore over it. Prefer a fresh isolated recovery project for the V2 drill. Obtain session-mode connection parameters from that project's Dashboard (not transaction pooler); use a dedicated password file with 0600 permissions. Explicitly check Dashboard project ref and connection username/host; pooled hostname alone does not identify the tenant. Never use ambient DATABASE_URL, linked project, or a Production password for recovery. Example read-only preflight for an approved test target; replace placeholders locally, do not run until verified:

```zsh
# Run in a separate zsh subshell; no writes.
(
  set -eu
  export PGSSLMODE=require PGCONNECT_TIMEOUT=15
  unset PGSERVICE PGSERVICEFILE PGOPTIONS PGPASSWORD
  TARGET_REF='nkfhlzuawptyzlczobvk' # existing drill target, read-only inspection
  TARGET_HOST='<verified-test-session-pooler-host>'
  export PGPASSFILE='<absolute-path-to-test-only-pgpass>'
  [[ "$TARGET_REF" == 'nkfhlzuawptyzlczobvk' ]] || exit 1
  [[ "$TARGET_REF" != 'zqanhujauejfaxywqckc' ]] || exit 1
  [[ "$TARGET_HOST" != *'<'* && "$PGPASSFILE" != *'<'* ]] || exit 1
  [[ -r "$PGPASSFILE" ]] || exit 1
  "$(brew --prefix libpq@17)/bin/psql" -X -w -v ON_ERROR_STOP=1 \
    -h "$TARGET_HOST" -p 5432 -U "postgres.$TARGET_REF" -d postgres \
    -c "BEGIN READ ONLY; SELECT current_database(), current_user, version(); SELECT nspname FROM pg_namespace WHERE nspname IN ('public', 'auth', 'crm_private'); ROLLBACK;"
)
```

The SQL database/user output does not independently establish project identity; verify connection routing in the Dashboard first. For a newly approved target, update the allowlist deliberately. Disable public signups, public frontend access, mail delivery and outbound jobs during provisioning; keep test-only credentials. Confirm target data disposition and snapshot before any destructive operation. No automatic drop/clean/truncate commands are provided.

## 6. Database recovery plan (requires target-specific review)

1. Inventory target managed auth/storage/public objects, extension versions, roles, grants and migration history. Compare archive TOC and inventories; resolve conflicts with pre-existing managed objects. Do not drop managed Auth/Storage schemas or restore their internals wholesale blindly.
2. Enable compatible required extensions on target only; review dependencies and version differences. Decide per TOC entry whether to restore, retain existing managed definition, or use reviewed data import. Prepare explicit reviewed TOC lists using `pg_restore --list`; pre-data, data and post-data order must account for auth/public/crm_private cross-schema FKs and triggers. Preserve UUIDs and references. Do not fire application automation or send mail during import; do not bypass constraints indiscriminately.
3. Review target-specific restore commands separately before execution. Use explicit connection args, `--no-owner --no-acl --exit-on-error`, and `--use-list=<reviewed-list>` where appropriate. Consider transaction boundaries; validate each stage and stop at first error. No ready-to-run full restore command exists in the supplied scripts. Do not use `--clean`, `--create`, `--disable-triggers` or restore into populated target without a separate reviewed plan.
4. Real recovery requires private invitation structure AND data; validate expiry/consumption and prevent replay of old tokens/links. For drills, exclude real invitation TABLE DATA and sanitize/isolate restored Auth data; do not overwrite populated private tables. Earlier selective private-schema restoration does not prove full V2 restore.
5. Restore/validate migration history separately: inspect target table and versions, ensure no conflicts, review generated SQL. The file contains BEGIN/COMMIT and plain INSERT, not upserts; execute with `psql -X -w -v ON_ERROR_STOP=1` using approved target connection only after reconciliation. Do not rerun all migrations over already-restored schema. Compare version set and fingerprint using source algorithm.
6. Reconstruct database security from reviewed inventory and matching migrations. Map managed owners and grantors to target roles safely; compare effective grants (including NULL ACL defaults, PUBLIC, memberships, schema USAGE, column grants, sequences, default privileges), SECURITY DEFINER owners/search_path, RLS enable/force, policy definitions and function execute permissions. Preserve managed service requirements. Verify anon/authenticated/service_role and supabase_auth_admin permissions; do not expose crm_private to client roles. Test cross-teacher isolation and negative cases before enabling access.
7. Compare source/target schema objects, row counts and suitable checksums, FK integrity, Auth/profile links and sequences. Older baseline (42 public tables, 8 auth users etc.) is historical, not a fixed V2 acceptance count. Use evidence from the actual selected backup. Do not leak user rows into reports.

## 7. Auth, Storage, Edge Functions and cron

Restore Auth settings from companion inventory manually. Keep signups blocked until `public.crm_before_user_created_hook` exists, access permissions verified and Before User Created Hook is enabled; test rejection of unauthorized signup and approved controlled invitation after enabling signup in isolated target. Confirm Email/Google, URLs, token settings, MFA, rate limits, templates. OAuth callback is target-specific; use separate test OAuth client, and never change existing Production OAuth during drill. Obtain original secrets securely or issue new target keys; old JWTs/sessions and existing MFA factors are not assumed portable. Plan re-login and controlled MFA recovery. Built-in SMTP has delivery restrictions; use isolated controlled recipients or mail sink for tests, not real learners. Test password reset and invite end-to-end before declaring readiness.

Storage: V2 supports empty buckets/objects only. Review Storage policy inventory and reconcile managed policies. If future backups contain Storage data, separately export object bytes, metadata, buckets and policies, restore via supported interfaces and validate checksums/access; current scripts do not implement this.

Edge Functions: retrieve matching source from Git, compare deployed metadata/version/digest and verify_jwt. Known names: resolve-payment-tax, refresh-finance-fx-rates, invite-student. Configure target-only secrets and APP_URL before deploying invite-student; code has Production fallback per prior review. Avoid outbound mail, webhooks and live integrations. Deployment must use explicit approved `--project-ref`, never rely on link. Example syntax (not executed): `./node_modules/.bin/supabase functions deploy <slug> --project-ref <approved-target-ref>`; confirm verify_jwt settings against inventory and CLI configuration. Test unauthenticated denial and authorized role-specific behavior. Secrets inventory is not a backup of secret values.

Cron: review jobs, schedules, timezone, active flags, roles and commands; recreate only after dependent functions/data/permissions are ready, with jobs inactive or otherwise prevented from running during drill. Never blindly replay job IDs. Validate effects with controlled data before enabling. Record duplicates/side effects and ensure old/new environments will not both process live tasks at cutover.

## 8. Frontend and cutover

Production Git baseline is `440246aee03fb0cc900729ac0013badd66c54dd5`; verify compatible source for restored database, which may be newer than frontend. Build with matching lockfile (`npm ci`, `npm run build`), verify Node version and SPA rewrites. Use isolated local Vite on 127.0.0.1:5174 with explicit test URL/key and no .env.local changes. Confirm network target before logging in; Vercel Preview may use Production credentials. Do not deploy/redeploy existing Production for a drill. Set target APP_URL, OAuth feature flag and Supabase public URL/key in isolated frontend; never expose service-role keys through VITE_ variables.

Run checklist with controlled test teacher/student; verify login/logout, routes, teacher settings, schedule, finance, students, invitation RPC, materials/assignments, RLS and external dependencies. Real incident cutover only after approved evidence: freeze source writes if available, assess data-loss window, reconcile outstanding changes, update frontend environment and rebuild, verify OAuth and domain, monitor logs and prepare rollback to known-good environment (only if available and safe). Record recovery point, elapsed time, errors and approval. Do not call a recovery successful merely because an archive verifier passed.
