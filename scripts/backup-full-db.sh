#!/bin/zsh

set -euo pipefail
umask 077

# Backup format v2.
# Production database is explicitly selected.
# Supabase CLI link is not used to select the source.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

PROD_REF="zqanhujauejfaxywqckc"
PG_HOST="aws-0-eu-west-1.pooler.supabase.com"
PG_PORT="5432"
PG_DATABASE="postgres"
PG_USER="postgres.$PROD_REF"

PG_BIN="$(brew --prefix libpq@17)/bin"
CLI="$PROJECT_ROOT/node_modules/.bin/supabase"

BACKUP_ROOT="$HOME/Backups/english_classes"
TIMESTAMP="$(date +%Y-%m-%d_%H-%M-%S)"
STARTED_AT="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

export PGPASSFILE="$HOME/.config/english_classes/pgpass"
export PGCONNECT_TIMEOUT=15
export PGSSLMODE=require

fail() {
    echo "Помилка: $*" >&2
    exit 1
}

# ============================================================
# 1. Preflight checks
# ============================================================

echo "=== Preflight checks ==="

for cmd in git jq shasum mktemp; do
    command -v "$cmd" >/dev/null 2>&1 \
        || fail "Required command not found: $cmd"
done

for cmd in pg_dump pg_restore psql; do
    [[ -x "$PG_BIN/$cmd" ]] \
        || fail "PostgreSQL tool not found: $cmd"
done

[[ -x "$CLI" ]] \
    || fail "Supabase CLI not found"

[[ -f "$PGPASSFILE" && -r "$PGPASSFILE" ]] \
    || fail "PostgreSQL password file unavailable"

[[ -f "$SCRIPT_DIR/backup-metadata.sql" ]] \
    || fail "Metadata SQL file not found"

mkdir -p "$BACKUP_ROOT"

GIT_COMMIT="$(git -C "$PROJECT_ROOT" rev-parse HEAD)"
GIT_BRANCH="$(git -C "$PROJECT_ROOT" branch --show-current)"
GIT_STATUS="$(git -C "$PROJECT_ROOT" status --porcelain)"

if [[ -z "$GIT_STATUS" ]]; then
    GIT_DIRTY=false
else
    GIT_DIRTY=true
fi

PG_DUMP_VERSION="$("$PG_BIN/pg_dump" --version)"
PG_RESTORE_VERSION="$("$PG_BIN/pg_restore" --version)"
PSQL_VERSION="$("$PG_BIN/psql" --version)"
CLI_VERSION="$("$CLI" --version)"

# Explicit connection parameters.

PG_ARGS=(
    "--host=$PG_HOST"
    "--port=$PG_PORT"
    "--username=$PG_USER"
    "--dbname=$PG_DATABASE"
    "--no-password"
)

echo "PASS: preflight checks"

# ============================================================
# 2. Private staging directory
# ============================================================

STAGING_DIR="$(mktemp -d \
    "$BACKUP_ROOT/.full_${TIMESTAMP}.XXXXXXXX")"

chmod 700 "$STAGING_DIR"

cleanup() {
    if [[ -n "${STAGING_DIR:-}" && -d "$STAGING_DIR" ]]; then
        rm -rf -- "$STAGING_DIR"
    fi
}

trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

mkdir "$STAGING_DIR/infrastructure"

BACKUP_NAME="$(basename "$STAGING_DIR")"
BACKUP_NAME="${BACKUP_NAME#.}"
BACKUP_DIR="$BACKUP_ROOT/$BACKUP_NAME"

[[ ! -e "$BACKUP_DIR" ]] \
    || fail "Backup directory already exists"

# ============================================================
# 3. SQL metadata export
# ============================================================

export_metadata() {
    "$PG_BIN/psql" \
        "${PG_ARGS[@]}" \
        -X \
        -v ON_ERROR_STOP=1 \
        -qAt \
        -f "$SCRIPT_DIR/backup-metadata.sql" \
        > "$1"
}

validate_metadata() {
    jq -e '
        .database.read_only == "on"
        and .database.isolation_level == "repeatable read"
        and .migration_history.count > 0
        and .migration_history.latest_version != null
        and .migration_history.fingerprint != null
        and .migration_history.count ==
            (.migration_history.insert_statements | length)
        and (
            [.security.schemas[].schema] | sort
        ) == ["auth", "crm_private", "public"]
        and (.extensions | type) == "array"
        and (.cron.jobs | type) == "array"
        and (
            [.cron.jobs[] | select(.command == null)]
            | length
        ) == 0
        and .storage.bucket_count == 0
        and .storage.object_count == 0
    ' "$1" > /dev/null
}

echo "=== Exporting SQL metadata ==="

export_metadata "$STAGING_DIR/.metadata-before.json"

validate_metadata "$STAGING_DIR/.metadata-before.json" \
    || fail "Initial metadata validation failed"

echo "PASS: SQL metadata exported"

# ============================================================
# 4. Main database archive
# ============================================================

echo "=== Creating database archive ==="

"$PG_BIN/pg_dump" \
    "${PG_ARGS[@]}" \
    --schema=public \
    --schema=auth \
    --schema=crm_private \
    --format=custom \
    --no-owner \
    --no-acl \
    --file="$STAGING_DIR/database.dump"

[[ -s "$STAGING_DIR/database.dump" ]] \
    || fail "Database archive is empty"

echo "PASS: database archive created"

# ============================================================
# 5. Archive verification
# ============================================================

echo "=== Verifying database archive ==="

"$PG_BIN/pg_restore" \
    --file=/dev/null \
    "$STAGING_DIR/database.dump"

"$PG_BIN/pg_restore" \
    --list \
    "$STAGING_DIR/database.dump" \
    > "$STAGING_DIR/archive_contents.txt"

for required_object in \
    "TABLE DATA public lessons" \
    "TABLE DATA auth users" \
    "TABLE DATA crm_private pending_google_invitations" \
    "TABLE DATA crm_private email_invitation_admissions"
do
    grep -F "$required_object" \
        "$STAGING_DIR/archive_contents.txt" >/dev/null \
        || fail "Required archive object missing: $required_object"
done

# S0.7 tables are mandatory only for an archive captured after the foundation
# migration. Old verified V2 recovery packages remain verifiable.
S07_MIGRATION_VERSION="$(jq -er '.migration_history.latest_version | tostring | select(test("^[0-9]{14}$"))' "$STAGING_DIR/.metadata-before.json")"
if [[ "$S07_MIGRATION_VERSION" > "20261227229999" ]]; then
    for group_table in lesson_groups group_memberships group_rate_versions group_rate_tiers lesson_participants student_lesson_reservations group_settlement_revisions group_settlement_items student_group_finance_references; do
        grep -E "TABLE DATA public ${group_table}([[:space:]]|$)" "$STAGING_DIR/archive_contents.txt" >/dev/null \
            || fail "Required group archive object missing: $group_table"
    done
fi
echo "PASS: archive readable; required objects present"

# ============================================================
# 6. Verify metadata stability during backup
# ============================================================

echo "=== Checking metadata stability ==="

export_metadata "$STAGING_DIR/.metadata-after.json"

validate_metadata "$STAGING_DIR/.metadata-after.json" \
    || fail "Final metadata validation failed"

BEFORE_FINGERPRINT="$(jq -er \
    '.migration_history.fingerprint' \
    "$STAGING_DIR/.metadata-before.json")"

AFTER_FINGERPRINT="$(jq -er \
    '.migration_history.fingerprint' \
    "$STAGING_DIR/.metadata-after.json")"

[[ "$BEFORE_FINGERPRINT" == "$AFTER_FINGERPRINT" ]] \
    || fail "Migration history changed during backup"

for metadata_key in extensions cron storage security; do

    BEFORE_HASH="$(jq -Sc \
        --arg key "$metadata_key" '.[$key]' \
        "$STAGING_DIR/.metadata-before.json" \
        | shasum -a 256)"

    AFTER_HASH="$(jq -Sc \
        --arg key "$metadata_key" '.[$key]' \
        "$STAGING_DIR/.metadata-after.json" \
        | shasum -a 256)"

    [[ "$BEFORE_HASH" == "$AFTER_HASH" ]] \
        || fail "Metadata changed during backup: $metadata_key"

done

echo "PASS: migration and infrastructure metadata stable"

# ============================================================
# 7. Extract database recovery metadata
# ============================================================

echo "=== Creating recovery metadata files ==="

METADATA="$STAGING_DIR/.metadata-before.json"

{
    printf '%s\n' \
        '-- Supabase migration history.' \
        '-- Restore only into the verified recovery target.' \
        '-- Do not execute against Production.' \
        'BEGIN;' \
        'SET LOCAL standard_conforming_strings = on;'

    jq -er \
        '.migration_history.insert_statements[]' \
        "$METADATA"

    printf '%s\n' 'COMMIT;'

} > "$STAGING_DIR/migration_history.sql"

jq '.extensions' "$METADATA" \
    > "$STAGING_DIR/infrastructure/extensions.json"

jq '.cron' "$METADATA" \
    > "$STAGING_DIR/infrastructure/cron_jobs.json"

jq '.storage' "$METADATA" \
    > "$STAGING_DIR/infrastructure/storage_inventory.json"

jq '.security' "$METADATA" \
    > "$STAGING_DIR/infrastructure/database_security.json"

echo "PASS: database recovery metadata created"

# ============================================================
# 8. Edge Functions inventory
# ============================================================

echo "=== Exporting Edge Functions metadata ==="

"$CLI" functions list \
    --project-ref "$PROD_REF" \
    --output json |
jq -e '
    if type != "array" then
        error("Unexpected Edge Functions JSON")
    else
        [
            .[] |
            {
                id,
                name,
                slug,
                version,
                status,
                verify_jwt,
                entrypoint_path,
                ezbr_sha256,
                created_at,
                updated_at
            }
        ] | sort_by(.slug)
    end
' > "$STAGING_DIR/infrastructure/edge_functions.json"

jq -e '
    length > 0
    and all(.[];
        (.slug | type) == "string"
        and .version != null
        and (.verify_jwt | type) == "boolean"
    )
' "$STAGING_DIR/infrastructure/edge_functions.json" \
    > /dev/null

echo "PASS: Edge Functions metadata exported"

# ============================================================
# 9. Secrets inventory: names and dates only
# ============================================================

echo "=== Exporting secrets inventory ==="

"$CLI" secrets list \
    --project-ref "$PROD_REF" \
    --output json |
jq -e '
    if type != "array" then
        error("Unexpected secrets JSON")
    else
        [
            .[] |
            {
                name,
                updated_at
            }
        ] | sort_by(.name)
    end
' > "$STAGING_DIR/infrastructure/secrets_inventory.json"

jq -e '
    all(.[];
        (.name | type) == "string"
        and (keys | sort) == ["name", "updated_at"]
    )
' "$STAGING_DIR/infrastructure/secrets_inventory.json" \
    > /dev/null

echo "PASS: secrets inventory exported without values"

# ============================================================
# 10. Manual configuration requirements
# ============================================================

jq -n '
{
    capture_status: "manual_capture_required",
    required_items: [
        "site_url",
        "redirect_urls",
        "signup_settings",
        "email_provider",
        "google_provider",
        "before_user_created_hook",
        "smtp_configuration",
        "send_email_hook"
    ],
    secret_values_included: false
}
' > "$STAGING_DIR/infrastructure/auth_config.json"

# ============================================================
# 11. Manifest
# ============================================================

echo "=== Creating backup manifest ==="

COMPLETED_AT="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

jq -n \
    --arg project_ref "$PROD_REF" \
    --arg started_at "$STARTED_AT" \
    --arg completed_at "$COMPLETED_AT" \
    --arg git_commit "$GIT_COMMIT" \
    --arg git_branch "$GIT_BRANCH" \
    --argjson git_dirty "$GIT_DIRTY" \
    --arg pg_dump_version "$PG_DUMP_VERSION" \
    --arg pg_restore_version "$PG_RESTORE_VERSION" \
    --arg psql_version "$PSQL_VERSION" \
    --arg cli_version "$CLI_VERSION" \
    --slurpfile metadata "$METADATA" \
    --slurpfile functions \
        "$STAGING_DIR/infrastructure/edge_functions.json" \
    --slurpfile secrets \
        "$STAGING_DIR/infrastructure/secrets_inventory.json" \
'
{
    backup_format_version: 2,
    backup_type: "crm_database_recovery_package",
    automated_capture_status: "completed",
    recovery_readiness: "manual_configuration_required",

    started_at: $started_at,
    completed_at: $completed_at,

    source: {
        supabase_project_ref: $project_ref,
        database: $metadata[0].database,
        schemas: ["public", "auth", "crm_private"]
    },

    local_git: {
        commit: $git_commit,
        branch: $git_branch,
        dirty: $git_dirty,
        source_code_included: false
    },

    production_frontend: {
        capture_status: "manual_capture_required",
        deployed_commit: null
    },

    migrations: {
        count: $metadata[0].migration_history.count,
        latest_version:
            $metadata[0].migration_history.latest_version,
        fingerprint:
            $metadata[0].migration_history.fingerprint,
        unchanged_during_backup: true
    },

    infrastructure: {
        extension_count:
            ($metadata[0].extensions | length),
        cron_job_count:
            ($metadata[0].cron.jobs | length),
        edge_function_count:
            ($functions[0] | length),
        secret_name_count:
            ($secrets[0] | length),
        storage_bucket_count:
            $metadata[0].storage.bucket_count,
        storage_object_count:
            $metadata[0].storage.object_count
    },

    tools: {
        pg_dump: $pg_dump_version,
        pg_restore: $pg_restore_version,
        psql: $psql_version,
        supabase_cli: $cli_version
    },

    verification: {
        archive_readability: true,
        required_archive_objects_present: true,
        metadata_stability: true
    },

    limitations: {
        database_acl_in_archive: false,
        security_inventory_included: true,
        automatic_acl_restore: false,
        storage_files_included: false,
        secret_values_exported_separately: false,
        edge_function_source_included: false,
        shared_snapshot_across_all_files: false,
        auth_configuration_complete: false,
        archive_encrypted_by_script: false
    }
}
' > "$STAGING_DIR/manifest.json"

# Raw combined metadata is no longer needed.

rm -f \
    "$STAGING_DIR/.metadata-before.json" \
    "$STAGING_DIR/.metadata-after.json"

echo "PASS: manifest created"

# ============================================================
# 12. Checksums
# ============================================================

echo "=== Creating SHA256 checksums ==="

(
    cd "$STAGING_DIR"

    shasum -a 256 database.dump \
        > database.sha256

    shasum -a 256 \
        database.dump \
        database.sha256 \
        archive_contents.txt \
        migration_history.sql \
        manifest.json \
        infrastructure/extensions.json \
        infrastructure/cron_jobs.json \
        infrastructure/storage_inventory.json \
        infrastructure/database_security.json \
        infrastructure/edge_functions.json \
        infrastructure/secrets_inventory.json \
        infrastructure/auth_config.json \
        > SHA256SUMS

    shasum -a 256 -c SHA256SUMS
)

echo "PASS: all checksums verified"

# ============================================================
# 13. Publish completed backup
# ============================================================

echo "=== Publishing completed backup ==="

[[ ! -e "$BACKUP_DIR" ]] \
    || fail "Destination already exists"

mv "$STAGING_DIR" "$BACKUP_DIR"

STAGING_DIR=""

echo
echo "=========================================="
echo "BACKUP V2 COMPLETED"
echo "=========================================="
echo "Backup directory: $BACKUP_DIR"
echo

du -sh "$BACKUP_DIR"

echo
echo "Manual recovery metadata still required:"
echo "- Production frontend deployment commit"
echo "- Production Auth configuration"
echo "- Secure access to original secret values"
echo "- Matching application and Edge Function source"
