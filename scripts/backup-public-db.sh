#!/bin/zsh
set -euo pipefail
umask 077

export PGPASSFILE="$HOME/.config/english_classes/pgpass"

if [[ ! -f "$PGPASSFILE" ]]; then
  echo "Помилка: файл пароля PostgreSQL не знайдено."
  exit 1
fi

PG_BIN="$(brew --prefix libpq@17)/bin"
BACKUP_DIR="$HOME/Backups/english_classes"
TIMESTAMP="$(date +%Y-%m-%d_%H-%M-%S)"
BACKUP_FILE="$BACKUP_DIR/public_$TIMESTAMP.dump"

mkdir -p "$BACKUP_DIR"
TEMP_FILE="$(mktemp "$BACKUP_DIR/.backup.XXXXXXXX")"
trap 'rm -f "$TEMP_FILE"' EXIT

echo "Створення резервної копії Supabase..."

PGCONNECT_TIMEOUT=15 "$PG_BIN/pg_dump" \
  --host=aws-0-eu-west-1.pooler.supabase.com \
  --port=5432 \
  --username=postgres.zqanhujauejfaxywqckc \
  --dbname=postgres \
  --schema=public \
  --format=custom \
  --no-owner \
  --no-acl \
  --no-password \
  --file="$TEMP_FILE"

echo "Перевірка архіву..."
"$PG_BIN/pg_restore" --file=/dev/null "$TEMP_FILE"

mv "$TEMP_FILE" "$BACKUP_FILE"

echo "Резервну копію успішно створено:"
ls -lh "$BACKUP_FILE"
