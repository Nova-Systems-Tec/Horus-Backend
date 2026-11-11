# Horus Backend & Database

Base de datos PostgreSQL del sistema de escaneo y scoring de riesgo
(usuarios, dominios, escaneos, hallazgos, scores, pesos y modelo ML).

## Estructura

```
Horus-Backend/
├── db/
│   ├── migrations/001_schema.sql     # esquema completo (tablas, enums, índices, vista)
│   └── seeds/001_pesos_default.sql   # datos iniciales de desarrollo
├── scripts/migrate.sh                # aplica migraciones en orden
├── docker-compose.yml                # PostgreSQL 16 local
├── .env.example                      # plantilla de variables (copiar a .env)
└── .gitignore
```

## Levantar la base de datos en local

Requisitos: Docker y el cliente `psql` (paquete `postgresql-client`).

```bash
cp .env.example .env          # edita la contraseña
docker compose up -d          # levanta PostgreSQL
./scripts/migrate.sh --seed   # crea tablas + datos iniciales
python api/setup_admin.py     # crea admin o restablece su contraseña
```

El comando solicita la contraseña dos veces y la guarda con bcrypt. Para recuperar
el acceso a una base existente, ejecútalo desde `Horus-Backend`; actualiza la cuenta
`admin` existente, sin crear cuentas demo adicionales.

## Desplegar el frontend y los servicios

Desde `Horus-Backend`, construye y levanta los servicios con Docker Compose:

```powershell
docker compose up --build -d
```

Compose inicia PostgreSQL, Redis, la API y el frontend. La API espera a que la base
de datos y Redis estén listos; Nginx envía las peticiones `/api` a la API. La
interfaz queda disponible en `http://localhost:8081` (puerto configurable con
`FRONTEND_PORT`). Si `JWT_SECRET` no está configurado, el valor predeterminado es
solo para desarrollo y debe reemplazarse en despliegues reales.

El worker Celery del Collector no forma parte de este Compose; las funciones de
escaneo requieren que el Collector se ejecute por separado y use el mismo Redis.

Sin Docker: instala PostgreSQL 14+, crea la base (`createdb scanrisk`), ajusta `.env`,
ejecuta `./scripts/migrate.sh --seed` y después `python api/setup_admin.py`.

Verificar:

```bash
psql "postgresql://scanuser:TU_PASSWORD@localhost:5432/scanrisk" -c "\dt"
```

## Flujo de trabajo del equipo

1. **Nunca edites `001_schema.sql` una vez que alguien ya lo aplicó.** Cada cambio es un archivo nuevo: `002_agregar_campo_x.sql`, `003_...`.
2. Crea una rama por cambio: `git checkout -b feat/002-nuevo-campo`.
3. Prueba la migración en tu base local, abre un Pull Request y pide revisión.
4. Tras el merge, cada integrante hace `git pull && ./scripts/migrate.sh`.

## Notas de diseño

- `configuracion_pesos.dominio_id = NULL` es el peso por defecto global; si un dominio tiene su propio peso, tiene prioridad. La vista `v_pesos_efectivos` ya resuelve este fallback.
- `escaneos.activado_por` es obligatorio si `tipo_disparo = 'manual'` y `NULL` si es automático.
- `score_categoria.peso_aplicado` guarda el peso vigente al momento del cálculo (histórico inmutable).
- Que los pesos de las 4 categorías sumen 100 debe validarse en la aplicación.

## Pendientes de ajustar

- `categoria_riesgo`: están `categoria_1..4` como placeholder; reemplázalas por tus 4 categorías reales.
- `hallazgos`: 8 campos vienen de tu diseño; 6 son propuestos (marcados `PROPUESTO` en el SQL).
- `estado_dominio` y `estado_hallazgo`: valores asumidos.
- La cuenta inicial se crea o restablece con `python api/setup_admin.py`; los seeds SQL
  no almacenan contraseñas en texto plano.
