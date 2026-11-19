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

Requisitos: Docker y Docker Compose.

```powershell
Copy-Item .env.example .env   # configura las variables locales
docker compose up -d --build  # construye e inicia los servicios
docker compose exec api python setup_admin.py
```

Ejecuta estos comandos desde `Horus-Backend`. Al iniciar, el servicio `migrate` espera
a que PostgreSQL esté listo, aplica las migraciones pendientes en orden y ejecuta los
seeds antes de que arranque la API. Esto sucede al levantar Compose, no durante
`docker build`, porque la base de datos no está disponible en la fase de construcción.
En una base que ya tenía aplicadas las migraciones 001–004 antes de usar este servicio,
se reconoce ese esquema y se registra como línea base para evitar reaplicarlas.

La migración `005_admin_placeholder.sql` inserta `admin` con rol administrador y
contraseña placeholder `admin` solo si no existe. PostgreSQL asigna el ID y la fecha
de creación automáticamente. Esa contraseña no es un hash bcrypt válido y no permite
iniciar sesión; `setup_admin.py` solo actualiza la contraseña del registro existente,
la solicita dos veces y la guarda con bcrypt. No crea usuarios.

Para restablecer la contraseña de un administrador después, con los servicios activos,
vuelve a ejecutar `docker compose exec api python setup_admin.py`.

## Desplegar el frontend y los servicios

Desde `Horus-Backend`, construye y levanta los servicios con Docker Compose:

```powershell
docker compose up --build -d
```

Compose inicia PostgreSQL, Redis, el worker del Collector, la API y el frontend. La API espera a que la base
de datos y Redis estén listos; Nginx envía las peticiones `/api` a la API. La
interfaz queda disponible en `http://localhost:8081` (puerto configurable con
`FRONTEND_PORT`). Si `JWT_SECRET` no está configurado, el valor predeterminado es
solo para desarrollo y debe reemplazarse en despliegues reales.

El worker Celery del Collector (servicio `collector`) forma parte de este Compose y se
construye desde `../Horus-Collector`, por lo que ambos repositorios deben estar en
carpetas hermanas. Comparte el mismo Redis que la API. Para activar la consulta de
brechas conocidas, define `HIBP_API_KEY` en el `.env`; sin ella ese módulo queda como
"no disponible" y el resto del escaneo funciona igual.

Sin Docker: instala PostgreSQL 14+, crea la base (`createdb scanrisk`), ajusta `.env`,
ejecuta `./scripts/migrate.sh --seed` y después `python api/setup_admin.py`. La
migración 005 crea el placeholder `admin`; el script solo actualiza su contraseña.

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
- La cuenta inicial placeholder se inserta en `005_admin_placeholder.sql`; configura
  su contraseña con `docker compose exec api python setup_admin.py` cuando se usa Docker.