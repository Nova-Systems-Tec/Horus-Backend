#!/usr/bin/env bash
# Aplica las migraciones en orden y registra cuáles ya se ejecutaron.
# Uso: ./scripts/migrate.sh [--seed]
set -euo pipefail
cd "$(dirname "$0")/.."
if [ -f .env ]; then set -a; . ./.env; set +a; fi
: "${DATABASE_URL:=postgresql://${POSTGRES_USER:-scanuser}:${POSTGRES_PASSWORD:-scanpass}@${POSTGRES_HOST:-localhost}:${POSTGRES_PORT:-5432}/${POSTGRES_DB:-scanrisk}}"

psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -q -c \
 "CREATE TABLE IF NOT EXISTS schema_migrations (nombre TEXT PRIMARY KEY, aplicada_en TIMESTAMPTZ DEFAULT now());"

for f in db/migrations/*.sql; do
  n=$(basename "$f")
  if [ "$(psql "$DATABASE_URL" -tAc "SELECT 1 FROM schema_migrations WHERE nombre='$n'")" = "1" ]; then
    echo "= $n (ya aplicada)"; continue
  fi
  echo "> Aplicando $n"
  psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -q -f "$f"
  psql "$DATABASE_URL" -q -c "INSERT INTO schema_migrations(nombre) VALUES ('$n')"
done

if [ "${1:-}" = "--seed" ]; then
  for f in db/seeds/*.sql; do
    echo "> Seed $(basename "$f")"
    psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -q -f "$f"
  done
fi
echo "Listo."
