-- =====================================================================
-- 001_schema.sql  |  Esquema principal  |  PostgreSQL 14+
-- =====================================================================



BEGIN;

-- ---------- Tipos ENUM ----------
CREATE TYPE rol_usuario       AS ENUM ('admin', 'analista');
CREATE TYPE estado_dominio    AS ENUM ('activo', 'inactivo', 'revocado');       -- AJUSTAR
CREATE TYPE tipo_disparo      AS ENUM ('manual', 'automatico');
CREATE TYPE estado_escaneo    AS ENUM ('en_progreso', 'completado', 'fallido');
CREATE TYPE nivel_riesgo      AS ENUM ('bajo', 'medio', 'alto');
CREATE TYPE estado_hallazgo   AS ENUM ('abierto', 'resuelto', 'falso_positivo'); -- AJUSTAR
-- TODO: reemplazar por las 4 categorías reales del proyecto
CREATE TYPE categoria_riesgo  AS ENUM ('categoria_1', 'categoria_2', 'categoria_3', 'categoria_4');

-- ---------- usuarios ----------
CREATE TABLE usuarios (
    id             BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    username       TEXT        NOT NULL UNIQUE,
    password_hash  TEXT        NOT NULL,
    rol            rol_usuario NOT NULL DEFAULT 'analista',
    fecha_creacion TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- ---------- dominios ----------
CREATE TABLE dominios (
    id                 BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    nombre             TEXT           NOT NULL UNIQUE,
    fecha_autorizacion TIMESTAMPTZ    NOT NULL DEFAULT now(),
    autorizado_por     BIGINT         NOT NULL REFERENCES usuarios(id),
    estado             estado_dominio NOT NULL DEFAULT 'activo'
);
CREATE INDEX idx_dominios_autorizado_por ON dominios(autorizado_por);

-- ---------- modelo_ml (independiente) ----------
CREATE TABLE modelo_ml (
    id                  BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    version             TEXT        NOT NULL UNIQUE,
    fecha_entrenamiento TIMESTAMPTZ NOT NULL DEFAULT now(),
    "precision"         NUMERIC(5,4) CHECK ("precision" BETWEEN 0 AND 1),
    recall              NUMERIC(5,4) CHECK (recall BETWEEN 0 AND 1),
    matriz_confusion    JSONB
);

-- ---------- escaneos ----------
CREATE TABLE escaneos (
    id                 BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    dominio_id         BIGINT          NOT NULL REFERENCES dominios(id),
    tipo_disparo       tipo_disparo    NOT NULL,
    activado_por       BIGINT          REFERENCES usuarios(id),   -- NULL si es automático
    fecha_inicio       TIMESTAMPTZ     NOT NULL DEFAULT now(),
    fecha_fin          TIMESTAMPTZ,
    estado             estado_escaneo  NOT NULL DEFAULT 'en_progreso',
    modulos_ejecutados JSONB           NOT NULL DEFAULT '[]'::jsonb,
    CONSTRAINT ck_escaneo_fechas CHECK (fecha_fin IS NULL OR fecha_fin >= fecha_inicio),
    CONSTRAINT ck_escaneo_manual CHECK (tipo_disparo <> 'manual' OR activado_por IS NOT NULL)
);
CREATE INDEX idx_escaneos_dominio_fecha ON escaneos(dominio_id, fecha_inicio DESC);
CREATE INDEX idx_escaneos_activado_por  ON escaneos(activado_por);

-- ---------- hallazgos ----------
-- Solo 8 de los 14 campos aparecían en las capturas (marcados CAPTURA).
-- Los otros 6 son PROPUESTOS: ajústalos a tu definición original.
CREATE TABLE hallazgos (
    id                BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    escaneo_id        BIGINT           NOT NULL REFERENCES escaneos(id) ON DELETE CASCADE, -- CAPTURA
    modulo_origen     TEXT             NOT NULL,                                           -- CAPTURA
    categoria         categoria_riesgo NOT NULL,                                           -- CAPTURA
    detalle           TEXT             NOT NULL,                                           -- CAPTURA
    fecha_deteccion   TIMESTAMPTZ      NOT NULL DEFAULT now(),                             -- CAPTURA
    criticidad_ml     NUMERIC(5,2)     CHECK (criticidad_ml BETWEEN 0 AND 100),            -- CAPTURA
    explicacion_shap  JSONB,                                                               -- CAPTURA
    titulo            TEXT             NOT NULL,                                           -- PROPUESTO
    activo_afectado   TEXT,                                                                -- PROPUESTO
    evidencia         JSONB,                                                               -- PROPUESTO
    recomendacion     TEXT,                                                                -- PROPUESTO
    modelo_ml_id      BIGINT           REFERENCES modelo_ml(id),                           -- PROPUESTO
    estado            estado_hallazgo  NOT NULL DEFAULT 'abierto'                          -- PROPUESTO
);
CREATE INDEX idx_hallazgos_escaneo   ON hallazgos(escaneo_id);
CREATE INDEX idx_hallazgos_categoria ON hallazgos(escaneo_id, categoria);
CREATE INDEX idx_hallazgos_modelo    ON hallazgos(modelo_ml_id);

-- ---------- score_categoria (4 filas por escaneo) ----------
CREATE TABLE score_categoria (
    id            BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    escaneo_id    BIGINT           NOT NULL REFERENCES escaneos(id) ON DELETE CASCADE,
    categoria     categoria_riesgo NOT NULL,
    score         NUMERIC(5,2)     NOT NULL CHECK (score BETWEEN 0 AND 100),
    peso_aplicado NUMERIC(5,2)     NOT NULL CHECK (peso_aplicado BETWEEN 0 AND 100),
    CONSTRAINT uq_score_categoria UNIQUE (escaneo_id, categoria)
);

-- ---------- score_global (1 a 1 con escaneos) ----------
CREATE TABLE score_global (
    id                      BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    escaneo_id              BIGINT       NOT NULL UNIQUE REFERENCES escaneos(id) ON DELETE CASCADE,
    score_global            NUMERIC(5,2) NOT NULL CHECK (score_global BETWEEN 0 AND 100),
    nivel_riesgo            nivel_riesgo NOT NULL,
    crecimiento_vs_anterior NUMERIC(6,2)  -- NULL en el primer escaneo del dominio
);

-- ---------- configuracion_pesos (dominio_id NULL = default global) ----------
CREATE TABLE configuracion_pesos (
    id                  BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    dominio_id          BIGINT           REFERENCES dominios(id) ON DELETE CASCADE,
    categoria           categoria_riesgo NOT NULL,
    peso                NUMERIC(5,2)     NOT NULL CHECK (peso BETWEEN 0 AND 100),
    actualizado_por     BIGINT           NOT NULL REFERENCES usuarios(id),
    fecha_actualizacion TIMESTAMPTZ      NOT NULL DEFAULT now()
);
-- Unicidad que tolera NULL (compatible con PG < 15)
CREATE UNIQUE INDEX uq_pesos_dominio ON configuracion_pesos(dominio_id, categoria)
    WHERE dominio_id IS NOT NULL;
CREATE UNIQUE INDEX uq_pesos_default ON configuracion_pesos(categoria)
    WHERE dominio_id IS NULL;

-- Pesos efectivos por dominio: usa el del dominio y, si no existe, el default.
CREATE VIEW v_pesos_efectivos AS
SELECT d.id AS dominio_id,
       c.categoria,
       COALESCE(pd.peso, pg.peso) AS peso
FROM dominios d
CROSS JOIN (SELECT unnest(enum_range(NULL::categoria_riesgo)) AS categoria) c
LEFT JOIN configuracion_pesos pd ON pd.dominio_id = d.id AND pd.categoria = c.categoria
LEFT JOIN configuracion_pesos pg ON pg.dominio_id IS NULL AND pg.categoria = c.categoria;

COMMIT;
