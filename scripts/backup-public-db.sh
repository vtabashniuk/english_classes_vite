#!/bin/zsh

set -euo pipefail
umask 077

# Public schema backup v2.
# This is not a complete Disaster Recovery backup.

PROD_REF="zqanhujauejfaxywqckc"
PG_HOST="aws-0-eu-west-1.pooler.supabase.com"
PG_PORT="5432"
PG_DATABASE="postgres"
PG_USER="postgres.$PROD_REF"

PG_BIN="$(brew --prefix libpq@17)/bin"

BACKUP_ROOT="$HOME/Backups/english_classes"
TIMESTAMP="$(date +%Y-%m-%d_%H-%M-%S)"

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

for cmd in shasum mktemp grep; do
    command -v "$cmd" >/dev/null 2>&1 \
        || fail "Required command not found: $cmd"
done

for cmd in pg_dump pg_restore; do
    [[ -x "$PG_BIN/$cmd" ]] \
        || fail "PostgreSQL tool not found: $cmd"
done

[[ -f "$PGPASSFILE" && -r "$PGPASSFILE" ]] \
    || fail "PostgreSQL password file unavailable"

mkdir -p "$BACKUP_ROOT"

echo "PASS: preflight checks"

# ============================================================
# 2. Private staging directory
# ============================================================

STAGING_DIR="$(mktemp -d \
    "$BACKUP_ROOT/.public_${TIMESTAMP}.XXXXXXXX")"

chmod 700 "$STAGING_DIR"

cleanup() {
    if [[ -n "${STAGING_DIR:-}" && -d "$STAGING_DIR" ]]; then
        rm -rf -- "$STAGING_DIR"
    fi
}

trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

BACKUP_NAME="$(basename "$STAGING_DIR")"
BACKUP_NAME="${BACKUP_NAME#.}"

BACKUP_FILE="$BACKUP_ROOT/${BACKUP_NAME}.dump"
CHECKSUM_FILE="${BACKUP_FILE}.sha256"

[[ ! -e "$BACKUP_FILE" && ! -e "$CHECKSUM_FILE" ]] \
    || fail "Backup destination already exists"

TEMP_FILE="$STAGING_DIR/${BACKUP_NAME}.dump"

# ============================================================
# 3. Create public schema archive
# ============================================================

echo "=== Creating public schema backup ==="

"$PG_BIN/pg_dump" \
    --host="$PG_HOST" \
    --port="$PG_PORT" \
    --username="$PG_USER" \
    --dbname="$PG_DATABASE" \
    --schema=public \
    --format=custom \
    --no-owner \
    --no-acl \
    --no-password \
    --file="$TEMP_FILE"

[[ -s "$TEMP_FILE" ]] \
    || fail "Database archive is empty"

echo "PASS: database archive created"

# ============================================================
# 4. Archive verification
# ============================================================

echo "=== Verifying archive ==="

"$PG_BIN/pg_restore" \
    --file=/dev/null \
    "$TEMP_FILE"

"$PG_BIN/pg_restore" \
    --list \
    "$TEMP_FILE" \
    > "$STAGING_DIR/archive_contents.txt"

for required_object in \
    "TABLE DATA public profiles" \
    "TABLE DATA public lessons" \
    "TABLE DATA public payments" \
    "TABLE DATA public teacher_students"
do
    grep -F "$required_object" \
        "$STAGING_DIR/archive_contents.txt" >/dev/null \
        || fail "Required archive object missing: $required_object"
done

echo "PASS: archive readable; required objects present"

# ============================================================
# 5. SHA256 checksum
# ============================================================

echo "=== Creating SHA256 checksum ==="

(
    cd "$STAGING_DIR"

    shasum -a 256 "${BACKUP_NAME}.dump" \
        > "${BACKUP_NAME}.dump.sha256"

    shasum -a 256 -c "${BACKUP_NAME}.dump.sha256"
)

echo "PASS: checksum verified"

# ============================================================
# 6. Publish completed backup
# ============================================================

[[ ! -e "$BACKUP_FILE" && ! -e "$CHECKSUM_FILE" ]] \
    || fail "Backup destination already exists"

mv "$STAGING_DIR/${BACKUP_NAME}.dump.sha256" \
    "$CHECKSUM_FILE"

if ! mv "$TEMP_FILE" "$BACKUP_FILE"; then
    rm -f -- "$CHECKSUM_FILE"
    fail "Could not publish database archive"
fi

echo
echo "=========================================="
echo "PUBLIC BACKUP V2 COMPLETED"
echo "=========================================="

ls -lh "$BACKUP_FILE" "$CHECKSUM_FILE"

echo
echo "Note: this backup contains only the public schema."
echo "For Disaster Recovery use npm run backup:full."
