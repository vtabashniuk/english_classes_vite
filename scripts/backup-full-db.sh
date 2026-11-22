#!/bin/zsh
set -euo pipefail
umask 077

PG_BIN="/opt/homebrew/opt/libpq@17/bin"
BACKUP_ROOT="$HOME/Backups/english_classes"
TIMESTAMP="$(date +%Y-%m-%d_%H-%M-%S)"
BACKUP_DIR="$BACKUP_ROOT/full_$TIMESTAMP"

export PGPASSFILE="$HOME/.config/english_classes/pgpass"
export PGCONNECT_TIMEOUT=15
export PGSSLMODE=require

if [[ ! -f "$PGPASSFILE" ]]; then
  echo "Помилка: файл пароля не знайдено."
  exit 1
fi

mkdir -p "$BACKUP_DIR"
chmod 700 "$BACKUP_DIR"

BACKUP_FILE="$BACKUP_DIR/database.dump"

echo "Створення комплексної резервної копії..."

if ! "$PG_BIN/pg_dump" \
    --host=aws-0-eu-west-1.pooler.supabase.com \
    --port=5432 \
    --username=postgres.zqanhujauejfaxywqckc \
    --dbname=postgres \
    --schema=public \
    --schema=auth \
    --format=custom \
    --no-owner \
    --no-acl \
    --no-password \
    --file="$BACKUP_FILE"; then
  echo "Помилка створення архіву."
  rm -f "$BACKUP_FILE"
  exit 1
fi

echo "Перевірка читабельності архіву..."

if ! "$PG_BIN/pg_restore" \
    --file=/dev/null "$BACKUP_FILE"; then
  echo "Помилка перевірки архіву."
  rm -f "$BACKUP_FILE"
  exit 1
fi

echo "Створення контрольної суми..."
cd "$BACKUP_DIR"
shasum -a 256 database.dump > database.sha256

echo "Резервне копіювання завершено."
ls -lh "$BACKUP_FILE" "$BACKUP_DIR/database.sha256"
