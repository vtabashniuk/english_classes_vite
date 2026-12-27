#!/bin/zsh

set -euo pipefail
umask 077

# Independent offline verifier for Backup v2.
# No database connection and no Supabase API calls.

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

if [[ $# -ne 1 ]]; then
    echo "Usage: $0 /path/to/full_backup_directory"
    exit 2
fi

[[ -d "$1" ]] || fail "Backup directory not found"

BACKUP_DIR="$(cd "$1" && pwd -P)"
PG_BIN="$(brew --prefix libpq@17)/bin"

EXPECTED_PROJECT_REF="zqanhujauejfaxywqckc"

echo "=========================================="
echo "BACKUP V2 INDEPENDENT VERIFICATION"
echo "=========================================="
echo "Backup directory: $BACKUP_DIR"
echo

# ============================================================
# 1. Preflight
# ============================================================

for cmd in jq shasum grep sort cmp mktemp; do
    command -v "$cmd" >/dev/null 2>&1 \
        || fail "Required command not found: $cmd"
done

[[ -x "$PG_BIN/pg_restore" ]] \
    || fail "pg_restore not found"

echo "PASS: verifier dependencies"

# ============================================================
# 2. Required files
# ============================================================

REQUIRED_FILES=(
    database.dump
    database.sha256
    archive_contents.txt
    migration_history.sql
    manifest.json
    infrastructure/extensions.json
    infrastructure/cron_jobs.json
    infrastructure/storage_inventory.json
    infrastructure/database_security.json
    infrastructure/edge_functions.json
    infrastructure/secrets_inventory.json
    infrastructure/auth_config.json
)

[[ -d "$BACKUP_DIR/infrastructure" ]] \
    || fail "Infrastructure directory missing"

[[ ! -L "$BACKUP_DIR/infrastructure" ]] \
    || fail "Infrastructure directory must not be a symlink"

for relative_file in "${REQUIRED_FILES[@]}" SHA256SUMS; do

    [[ -f "$BACKUP_DIR/$relative_file" ]] \
        || fail "Missing file: $relative_file"

    [[ ! -L "$BACKUP_DIR/$relative_file" ]] \
        || fail "Unexpected symlink: $relative_file"

    [[ -s "$BACKUP_DIR/$relative_file" ]] \
        || fail "Empty file: $relative_file"

done

echo "PASS: all 13 required files present"

# ============================================================
# 3. Temporary verification workspace
# ============================================================

VERIFY_DIR="$(mktemp -d \
    "${TMPDIR:-/tmp}/crm-backup-verify.XXXXXXXX")"

cleanup() {
    if [[ -n "${VERIFY_DIR:-}" && -d "$VERIFY_DIR" ]]; then
        rm -rf -- "$VERIFY_DIR"
    fi
}

trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# ============================================================
# 4. Checksum coverage and integrity
# ============================================================

echo "=== Verifying SHA256 checksums ==="

# Generate checksums independently for the exact expected files.
# Do not trust paths provided by the backup checksum manifest.

(
    cd "$BACKUP_DIR"

    shasum -a 256 "${REQUIRED_FILES[@]}" \
        > "$VERIFY_DIR/actual.sha256"

    shasum -a 256 database.dump \
        > "$VERIFY_DIR/database.sha256"
)

LC_ALL=C sort "$VERIFY_DIR/actual.sha256" \
    > "$VERIFY_DIR/actual.sorted"

LC_ALL=C sort "$BACKUP_DIR/SHA256SUMS" \
    > "$VERIFY_DIR/expected.sorted"

cmp -s \
    "$VERIFY_DIR/actual.sorted" \
    "$VERIFY_DIR/expected.sorted" \
    || fail "Checksum mismatch or incomplete checksum coverage"

cmp -s \
    "$VERIFY_DIR/database.sha256" \
    "$BACKUP_DIR/database.sha256" \
    || fail "Database SHA256 mismatch"

echo "PASS: all 12 file checksums verified"

# ============================================================
# 5. Database archive
# ============================================================

echo "=== Verifying database archive ==="

"$PG_BIN/pg_restore" \
    --file=/dev/null \
    "$BACKUP_DIR/database.dump"

"$PG_BIN/pg_restore" \
    --list \
    "$BACKUP_DIR/database.dump" \
    > "$VERIFY_DIR/archive_contents.txt"

for required_object in \
    "TABLE DATA public profiles" \
    "TABLE DATA public lessons" \
    "TABLE DATA public payments" \
    "TABLE DATA public teacher_students" \
    "TABLE DATA auth users" \
    "TABLE DATA auth identities" \
    "TABLE DATA crm_private pending_google_invitations" \
    "TABLE DATA crm_private email_invitation_admissions"
do
    grep -F "$required_object" \
        "$VERIFY_DIR/archive_contents.txt" >/dev/null \
        || fail "Required archive object missing: $required_object"
done

# S0.7 tables are mandatory only for an archive captured after the foundation
# migration. Old verified V2 recovery packages remain verifiable.
S07_MIGRATION_VERSION="$(jq -er '.migrations.latest_version | tostring | select(test("^[0-9]{14}$"))' "$BACKUP_DIR/manifest.json")"
if [[ "$S07_MIGRATION_VERSION" > "20261227229999" ]]; then
    for group_table in lesson_groups group_memberships group_rate_versions group_rate_tiers lesson_participants student_lesson_reservations group_settlement_revisions group_settlement_items student_group_finance_references; do
        grep -E "TABLE DATA public ${group_table}([[:space:]]|$)" "$VERIFY_DIR/archive_contents.txt" >/dev/null \
            || fail "Required group archive object missing: $group_table"
    done
fi
echo "PASS: archive readable; critical objects present"

# ============================================================
# 6. Manifest
# ============================================================

MANIFEST="$BACKUP_DIR/manifest.json"

jq -e \
    --arg project_ref "$EXPECTED_PROJECT_REF" \
'
    .backup_format_version == 2
    and .backup_type == "crm_database_recovery_package"
    and .automated_capture_status == "completed"
    and .source.supabase_project_ref == $project_ref
    and (
        .source.schemas | sort
    ) == ["auth", "crm_private", "public"]
    and .source.database.read_only == "on"
    and .source.database.isolation_level == "repeatable read"
    and .migrations.count > 0
    and .migrations.latest_version != null
    and .migrations.unchanged_during_backup == true
    and .verification.archive_readability == true
    and .verification.required_archive_objects_present == true
    and .verification.metadata_stability == true
' "$MANIFEST" >/dev/null \
    || fail "Invalid or unexpected backup manifest"

echo "PASS: manifest validated"

# ============================================================
# 7. Migration history
# ============================================================

EXPECTED_MIGRATIONS="$(jq -er \
    '.migrations.count' "$MANIFEST")"

ACTUAL_MIGRATIONS="$(grep -c \
    '^INSERT INTO supabase_migrations.schema_migrations ' \
    "$BACKUP_DIR/migration_history.sql")"

[[ "$ACTUAL_MIGRATIONS" == "$EXPECTED_MIGRATIONS" ]] \
    || fail "Migration INSERT count mismatch"

echo "PASS: migration history count matches manifest"

# ============================================================
# 8. Infrastructure metadata
# ============================================================

INFRA="$BACKUP_DIR/infrastructure"

jq -e -s '
    .[0].infrastructure.extension_count ==
        (.[1] | length)
    and (.[1] | type) == "array"
    and all(.[1][];
        (.name | type) == "string"
        and (.version | type) == "string"
    )
' "$MANIFEST" "$INFRA/extensions.json" >/dev/null \
    || fail "Invalid extension inventory"

echo "PASS: extension inventory"

jq -e -s '
    .[0].infrastructure.cron_job_count ==
        (.[1].jobs | length)
    and (.[1].jobs | type) == "array"
    and all(.[1].jobs[];
        (.jobname | type) == "string"
        and (.schedule | type) == "string"
        and (.command | type) == "string"
        and (.command | length) > 0
        and (.active | type) == "boolean"
        and (.username | type) == "string"
        and (.database | type) == "string"
    )
' "$MANIFEST" "$INFRA/cron_jobs.json" >/dev/null \
    || fail "Invalid cron inventory"

echo "PASS: cron inventory"

jq -e -s '
    .[0].infrastructure.storage_bucket_count ==
        .[1].bucket_count
    and .[0].infrastructure.storage_object_count ==
        .[1].object_count
    and .[1].bucket_count == 0
    and .[1].object_count == 0
    and (.[1].buckets | length) == 0
' "$MANIFEST" "$INFRA/storage_inventory.json" >/dev/null \
    || fail "Unsupported or invalid Storage inventory"

echo "PASS: Storage inventory"

jq -e '
    ([.schemas[].schema] | sort) ==
        ["auth", "crm_private", "public"]
    and (.relations | type) == "array"
    and (.column_privileges | type) == "array"
    and (.routines | type) == "array"
    and (.types | type) == "array"
    and (.rls_policies | type) == "array"
    and (.default_privileges | type) == "array"
    and (.relations | length) > 0
    and (.routines | length) > 0
' "$INFRA/database_security.json" >/dev/null \
    || fail "Invalid database security inventory"

echo "PASS: database security inventory"

jq -e -s '
    .[0].infrastructure.edge_function_count ==
        (.[1] | length)
    and (.[1] | type) == "array"
    and all(.[1][];
        (.slug | type) == "string"
        and .version != null
        and (.verify_jwt | type) == "boolean"
    )
' "$MANIFEST" "$INFRA/edge_functions.json" >/dev/null \
    || fail "Invalid Edge Functions inventory"

echo "PASS: Edge Functions inventory"

jq -e -s '
    .[0].infrastructure.secret_name_count ==
        (.[1] | length)
    and (.[1] | type) == "array"
    and all(.[1][];
        (.name | type) == "string"
        and (keys | sort) == ["name", "updated_at"]
    )
' "$MANIFEST" "$INFRA/secrets_inventory.json" >/dev/null \
    || fail "Invalid secrets inventory or unexpected fields"

echo "PASS: secrets inventory"

jq -e '
    .capture_status == "manual_capture_required"
    and .secret_values_included == false
    and (.required_items | type) == "array"
    and (.required_items | length) > 0
' "$INFRA/auth_config.json" >/dev/null \
    || fail "Invalid Auth configuration metadata"

echo "PASS: Auth recovery requirements"

# ============================================================
# 9. Final report
# ============================================================

echo
echo "=========================================="
echo "BACKUP V2 VERIFICATION — PASS"
echo "=========================================="

jq '{
    backup_format_version,
    started_at,
    completed_at,
    source_project: .source.supabase_project_ref,
    database_version: .source.database.server_version,
    schemas: .source.schemas,
    local_git,
    migrations,
    infrastructure,
    recovery_readiness
}' "$MANIFEST"

echo
echo "Integrity and metadata checks: PASS"
echo "Actual database restoration: NOT TESTED by this verifier"
echo "Manual recovery configuration: STILL REQUIRED"
echo
echo "No database connection was used."
