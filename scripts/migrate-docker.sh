#!/bin/sh
set -eu

psql -v ON_ERROR_STOP=1 -q -c \
  "CREATE TABLE IF NOT EXISTS schema_migrations (nombre TEXT PRIMARY KEY, aplicada_en TIMESTAMPTZ DEFAULT now());"

# Register the existing migration baseline for databases initialized before
# migration tracking was enabled.
baseline_ready=$(psql -tA -c "
  SELECT to_regclass('public.usuarios') IS NOT NULL
     AND to_regclass('public.politica_retencion') IS NOT NULL
     AND to_regclass('frio.escaneos') IS NOT NULL
     AND EXISTS (
       SELECT 1 FROM pg_enum e JOIN pg_type t ON t.oid = e.enumtypid
       WHERE t.typname = 'categoria_riesgo' AND e.enumlabel = 'fugas'
     )
     AND EXISTS (
       SELECT 1 FROM pg_enum e JOIN pg_type t ON t.oid = e.enumtypid
       WHERE t.typname = 'rol_usuario' AND e.enumlabel = 'viewer'
     )")
if [ "$baseline_ready" = "t" ]; then
  for name in 001_schema.sql 002_almacenamiento_frio_caliente.sql 003_actualizar_categorias_riesgo.sql 004_roles_frontend.sql; do
    psql -q -c "INSERT INTO schema_migrations(nombre) VALUES ('$name') ON CONFLICT DO NOTHING;"
  done
fi

for file in /migrations/*.sql; do
  name=${file##*/}
  applied=$(psql -tA -c "SELECT 1 FROM schema_migrations WHERE nombre = '$name'")
  if [ "$applied" = "1" ]; then
    echo "= $name (ya aplicada)"
    continue
  fi

  echo "> Aplicando $name"
  psql -v ON_ERROR_STOP=1 -q -f "$file"
  psql -q -c "INSERT INTO schema_migrations(nombre) VALUES ('$name') ON CONFLICT DO NOTHING;"
done

for file in /seeds/*.sql; do
  echo "> Seed ${file##*/}"
  psql -v ON_ERROR_STOP=1 -q -f "$file"
done

echo "Migraciones y seeds aplicados."
