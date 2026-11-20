$ErrorActionPreference = 'Stop'
foreach ($f in '001_schema','002_almacenamiento_frio_caliente','003_actualizar_categorias_riesgo','004_roles_frontend','005_nivel_riesgo_critico') {
  Write-Output "Aplicando $f"
  Get-Content -Raw "C:\BACK_NOVASYSTEMS\db\migrations\$f.sql" | docker exec -i horus_back sh -c 'psql -v ON_ERROR_STOP=1 -q -U "$POSTGRES_USER" -d "$POSTGRES_DB"'
  if ($LASTEXITCODE -ne 0) { throw "falló $f" }
}

