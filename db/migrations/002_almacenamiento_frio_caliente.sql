-- =====================================================================
-- 002_almacenamiento_frio_caliente.sql
--
-- CALIENTE = esquema public  -> escaneos recientes, consultas rápidas (dashboard)
-- FRÍO     = esquema frio    -> escaneos antiguos, solo consulta histórica
--
-- La unidad de archivado es el ESCANEO COMPLETO: se mueve junto con sus
-- hallazgos, score_categoria y score_global, en una sola transacción.
-- =====================================================================
BEGIN;

CREATE SCHEMA IF NOT EXISTS frio;

-- ---------------------------------------------------------------------
-- 1. Política de retención (una sola fila, id = 1)
-- ---------------------------------------------------------------------
CREATE TABLE politica_retencion (
    id                      SMALLINT PRIMARY KEY DEFAULT 1 CHECK (id = 1),
    dias_caliente           INT NOT NULL DEFAULT 90 CHECK (dias_caliente >= 0),
        -- un escaneo pasa a frío cuando es más antiguo que estos días...
    min_escaneos_calientes  INT NOT NULL DEFAULT 3  CHECK (min_escaneos_calientes >= 1),
        -- ...pero siempre se conservan los N más recientes de cada dominio en caliente
    dias_purga_frio         INT CHECK (dias_purga_frio IS NULL OR dias_purga_frio > 0),
        -- NULL = nunca se borra el frío automáticamente
    actualizado_por         BIGINT REFERENCES usuarios(id),
    fecha_actualizacion     TIMESTAMPTZ NOT NULL DEFAULT now()
);
INSERT INTO politica_retencion DEFAULT VALUES;

-- ---------------------------------------------------------------------
-- 2. Bitácora de movimientos entre capas
-- ---------------------------------------------------------------------
CREATE TABLE archivado_log (
    id                  BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    ejecutado_en        TIMESTAMPTZ NOT NULL DEFAULT now(),
    accion              TEXT NOT NULL CHECK (accion IN ('archivar', 'restaurar', 'purgar')),
    escaneos_afectados  INT  NOT NULL,
    hallazgos_afectados INT  NOT NULL DEFAULT 0,
    detalle             JSONB
);

-- ---------------------------------------------------------------------
-- 3. Tablas frías (mismas columnas; conservan los IDs originales)
--    Sin FK hacia usuarios/dominios a propósito: el histórico no debe
--    bloquear el borrado de un usuario o dominio.
--    OJO: si una migración futura agrega columnas a las tablas calientes,
--    agrégalas también aquí y en las funciones de abajo.
-- ---------------------------------------------------------------------
CREATE TABLE frio.escaneos (
    id                 BIGINT PRIMARY KEY,
    dominio_id         BIGINT         NOT NULL,
    tipo_disparo       tipo_disparo   NOT NULL,
    activado_por       BIGINT,
    fecha_inicio       TIMESTAMPTZ    NOT NULL,
    fecha_fin          TIMESTAMPTZ,
    estado             estado_escaneo NOT NULL,
    modulos_ejecutados JSONB          NOT NULL,
    archivado_en       TIMESTAMPTZ    NOT NULL DEFAULT now()
);
CREATE INDEX idx_frio_escaneos_dominio_fecha ON frio.escaneos(dominio_id, fecha_inicio DESC);
CREATE INDEX idx_frio_escaneos_archivado     ON frio.escaneos(archivado_en);

CREATE TABLE frio.hallazgos (
    id               BIGINT PRIMARY KEY,
    escaneo_id       BIGINT           NOT NULL REFERENCES frio.escaneos(id) ON DELETE CASCADE,
    modulo_origen    TEXT             NOT NULL,
    categoria        categoria_riesgo NOT NULL,
    detalle          TEXT             NOT NULL,
    fecha_deteccion  TIMESTAMPTZ      NOT NULL,
    criticidad_ml    NUMERIC(5,2),
    explicacion_shap JSONB,
    titulo           TEXT             NOT NULL,
    activo_afectado  TEXT,
    evidencia        JSONB,
    recomendacion    TEXT,
    modelo_ml_id     BIGINT           REFERENCES modelo_ml(id),
    estado           estado_hallazgo  NOT NULL
);
CREATE INDEX idx_frio_hallazgos_escaneo ON frio.hallazgos(escaneo_id);

CREATE TABLE frio.score_categoria (
    id            BIGINT PRIMARY KEY,
    escaneo_id    BIGINT           NOT NULL REFERENCES frio.escaneos(id) ON DELETE CASCADE,
    categoria     categoria_riesgo NOT NULL,
    score         NUMERIC(5,2)     NOT NULL,
    peso_aplicado NUMERIC(5,2)     NOT NULL,
    UNIQUE (escaneo_id, categoria)
);

CREATE TABLE frio.score_global (
    id                      BIGINT PRIMARY KEY,
    escaneo_id              BIGINT       NOT NULL UNIQUE REFERENCES frio.escaneos(id) ON DELETE CASCADE,
    score_global            NUMERIC(5,2) NOT NULL,
    nivel_riesgo            nivel_riesgo NOT NULL,
    crecimiento_vs_anterior NUMERIC(6,2)
);

-- Opcional: guardar el frío en un disco más barato y/o comprimirlo mejor.
-- Descomenta si aplica a tu infraestructura (no hace falta en desarrollo):
--   CREATE TABLESPACE ts_frio LOCATION '/ruta/al/disco/lento';
--   ALTER TABLE frio.hallazgos SET TABLESPACE ts_frio;
--   ALTER TABLE frio.hallazgos ALTER COLUMN explicacion_shap SET COMPRESSION lz4; -- PG14+ con lz4

-- ---------------------------------------------------------------------
-- 4. Mejoras de la capa caliente
-- ---------------------------------------------------------------------
-- Índice parcial: el dashboard casi siempre filtra hallazgos abiertos
CREATE INDEX idx_hallazgos_abiertos ON hallazgos(escaneo_id, categoria)
    WHERE estado = 'abierto';

-- Último score completado por dominio (lo que muestra el dashboard)
CREATE VIEW v_estado_actual_dominio AS
SELECT DISTINCT ON (e.dominio_id)
       e.dominio_id, d.nombre AS dominio, e.id AS escaneo_id, e.fecha_inicio,
       sg.score_global, sg.nivel_riesgo, sg.crecimiento_vs_anterior
FROM escaneos e
JOIN dominios d      ON d.id = e.dominio_id
JOIN score_global sg ON sg.escaneo_id = e.id
WHERE e.estado = 'completado'
ORDER BY e.dominio_id, e.fecha_inicio DESC;

-- ---------------------------------------------------------------------
-- 5. Vistas unificadas (caliente + frío) para el histórico completo
-- ---------------------------------------------------------------------
CREATE VIEW v_escaneos_historico AS
SELECT id, dominio_id, tipo_disparo, activado_por, fecha_inicio, fecha_fin,
       estado, modulos_ejecutados, 'caliente'::text AS almacenamiento
FROM escaneos
UNION ALL
SELECT id, dominio_id, tipo_disparo, activado_por, fecha_inicio, fecha_fin,
       estado, modulos_ejecutados, 'frio'
FROM frio.escaneos;

CREATE VIEW v_hallazgos_historico AS
SELECT id, escaneo_id, modulo_origen, categoria, detalle, fecha_deteccion,
       criticidad_ml, explicacion_shap, titulo, activo_afectado, evidencia,
       recomendacion, modelo_ml_id, estado, 'caliente'::text AS almacenamiento
FROM hallazgos
UNION ALL
SELECT id, escaneo_id, modulo_origen, categoria, detalle, fecha_deteccion,
       criticidad_ml, explicacion_shap, titulo, activo_afectado, evidencia,
       recomendacion, modelo_ml_id, estado, 'frio'
FROM frio.hallazgos;

-- Serie histórica de score por dominio (para la gráfica de evolución)
CREATE VIEW v_score_historico AS
SELECT e.dominio_id, e.id AS escaneo_id, e.fecha_inicio,
       sg.score_global, sg.nivel_riesgo, sg.crecimiento_vs_anterior,
       'caliente'::text AS almacenamiento
FROM escaneos e JOIN score_global sg ON sg.escaneo_id = e.id
UNION ALL
SELECT e.dominio_id, e.id, e.fecha_inicio,
       sg.score_global, sg.nivel_riesgo, sg.crecimiento_vs_anterior,
       'frio'
FROM frio.escaneos e JOIN frio.score_global sg ON sg.escaneo_id = e.id;

-- ---------------------------------------------------------------------
-- 6. archivar_escaneos(): caliente -> frío
--    Devuelve cuántos escaneos movió. Parámetros opcionales sobrescriben
--    la política. p_lote limita el trabajo por ejecución.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION archivar_escaneos(
    p_dias_caliente INT DEFAULT NULL,
    p_min_calientes INT DEFAULT NULL,
    p_lote          INT DEFAULT 500
) RETURNS INT
LANGUAGE plpgsql AS $$
DECLARE
    v_dias INT; v_min INT;
    v_ids  BIGINT[];
    v_esc  INT := 0;
    v_hall INT := 0;
BEGIN
    IF NOT pg_try_advisory_xact_lock(hashtext('horus_archivar')) THEN
        RAISE NOTICE 'Ya hay un archivado en curso; se omite esta ejecución.';
        RETURN 0;
    END IF;

    SELECT COALESCE(p_dias_caliente, dias_caliente),
           COALESCE(p_min_calientes, min_escaneos_calientes)
      INTO v_dias, v_min
      FROM politica_retencion WHERE id = 1;

    -- Elegibles: antiguos, ya terminados, y fuera de los N más recientes del dominio
    SELECT array_agg(id) INTO v_ids FROM (
        SELECT id FROM (
            SELECT id, estado, fecha_inicio,
                   row_number() OVER (PARTITION BY dominio_id
                                      ORDER BY fecha_inicio DESC, id DESC) AS rn
            FROM escaneos
        ) t
        WHERE rn > v_min
          AND estado <> 'en_progreso'
          AND fecha_inicio < now() - make_interval(days => v_dias)
        ORDER BY fecha_inicio
        LIMIT p_lote
    ) s;

    IF v_ids IS NULL THEN RETURN 0; END IF;

    INSERT INTO frio.escaneos (id, dominio_id, tipo_disparo, activado_por, fecha_inicio,
                               fecha_fin, estado, modulos_ejecutados)
    SELECT id, dominio_id, tipo_disparo, activado_por, fecha_inicio,
           fecha_fin, estado, modulos_ejecutados
    FROM escaneos WHERE id = ANY(v_ids);
    GET DIAGNOSTICS v_esc = ROW_COUNT;

    INSERT INTO frio.hallazgos (id, escaneo_id, modulo_origen, categoria, detalle, fecha_deteccion,
                                criticidad_ml, explicacion_shap, titulo, activo_afectado,
                                evidencia, recomendacion, modelo_ml_id, estado)
    SELECT id, escaneo_id, modulo_origen, categoria, detalle, fecha_deteccion,
           criticidad_ml, explicacion_shap, titulo, activo_afectado,
           evidencia, recomendacion, modelo_ml_id, estado
    FROM hallazgos WHERE escaneo_id = ANY(v_ids);
    GET DIAGNOSTICS v_hall = ROW_COUNT;

    INSERT INTO frio.score_categoria (id, escaneo_id, categoria, score, peso_aplicado)
    SELECT id, escaneo_id, categoria, score, peso_aplicado
    FROM score_categoria WHERE escaneo_id = ANY(v_ids);

    INSERT INTO frio.score_global (id, escaneo_id, score_global, nivel_riesgo, crecimiento_vs_anterior)
    SELECT id, escaneo_id, score_global, nivel_riesgo, crecimiento_vs_anterior
    FROM score_global WHERE escaneo_id = ANY(v_ids);

    -- hallazgos, score_categoria y score_global se borran en cascada
    DELETE FROM escaneos WHERE id = ANY(v_ids);

    INSERT INTO archivado_log (accion, escaneos_afectados, hallazgos_afectados, detalle)
    VALUES ('archivar', v_esc, v_hall,
            jsonb_build_object('dias_caliente', v_dias, 'min_calientes', v_min, 'lote', p_lote));

    RETURN v_esc;
END $$;

-- ---------------------------------------------------------------------
-- 7. restaurar_escaneo(): frío -> caliente (para análisis puntuales)
--    Ojo: si sigue siendo antiguo, la siguiente corrida de
--    archivar_escaneos() lo volverá a mover a frío.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION restaurar_escaneo(p_escaneo_id BIGINT)
RETURNS VOID
LANGUAGE plpgsql AS $$
DECLARE v_hall INT;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM frio.escaneos WHERE id = p_escaneo_id) THEN
        RAISE EXCEPTION 'El escaneo % no existe en el almacenamiento frío', p_escaneo_id;
    END IF;

    INSERT INTO escaneos (id, dominio_id, tipo_disparo, activado_por, fecha_inicio, fecha_fin, estado, modulos_ejecutados)
    OVERRIDING SYSTEM VALUE
    SELECT id, dominio_id, tipo_disparo, activado_por, fecha_inicio, fecha_fin, estado, modulos_ejecutados
    FROM frio.escaneos WHERE id = p_escaneo_id;

    INSERT INTO hallazgos (id, escaneo_id, modulo_origen, categoria, detalle, fecha_deteccion, criticidad_ml, explicacion_shap, titulo, activo_afectado, evidencia, recomendacion, modelo_ml_id, estado)
    OVERRIDING SYSTEM VALUE
    SELECT id, escaneo_id, modulo_origen, categoria, detalle, fecha_deteccion, criticidad_ml,
           explicacion_shap, titulo, activo_afectado, evidencia, recomendacion, modelo_ml_id, estado
    FROM frio.hallazgos WHERE escaneo_id = p_escaneo_id;
    GET DIAGNOSTICS v_hall = ROW_COUNT;

    INSERT INTO score_categoria (id, escaneo_id, categoria, score, peso_aplicado)
    OVERRIDING SYSTEM VALUE
    SELECT id, escaneo_id, categoria, score, peso_aplicado
    FROM frio.score_categoria WHERE escaneo_id = p_escaneo_id;

    INSERT INTO score_global (id, escaneo_id, score_global, nivel_riesgo, crecimiento_vs_anterior)
    OVERRIDING SYSTEM VALUE
    SELECT id, escaneo_id, score_global, nivel_riesgo, crecimiento_vs_anterior
    FROM frio.score_global WHERE escaneo_id = p_escaneo_id;

    DELETE FROM frio.escaneos WHERE id = p_escaneo_id;   -- cascada al resto

    INSERT INTO archivado_log (accion, escaneos_afectados, hallazgos_afectados, detalle)
    VALUES ('restaurar', 1, v_hall, jsonb_build_object('escaneo_id', p_escaneo_id));
END $$;

-- ---------------------------------------------------------------------
-- 8. purgar_frio(): borrado DEFINITIVO de lo archivado hace más de N días.
--    Si no hay p_dias ni dias_purga_frio en la política, no hace nada.
--    Respalda (pg_dump / COPY) antes de usarla.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION purgar_frio(p_dias INT DEFAULT NULL)
RETURNS INT
LANGUAGE plpgsql AS $$
DECLARE
    v_dias INT;
    v_ids  BIGINT[];
    v_hall INT := 0;
    v_esc  INT := 0;
BEGIN
    SELECT COALESCE(p_dias, dias_purga_frio) INTO v_dias FROM politica_retencion WHERE id = 1;
    IF v_dias IS NULL THEN
        RAISE NOTICE 'Sin dias_purga_frio definido: no se borra nada.';
        RETURN 0;
    END IF;

    SELECT array_agg(id) INTO v_ids
    FROM frio.escaneos WHERE archivado_en < now() - make_interval(days => v_dias);
    IF v_ids IS NULL THEN RETURN 0; END IF;

    SELECT count(*) INTO v_hall FROM frio.hallazgos WHERE escaneo_id = ANY(v_ids);
    DELETE FROM frio.escaneos WHERE id = ANY(v_ids);
    GET DIAGNOSTICS v_esc = ROW_COUNT;

    INSERT INTO archivado_log (accion, escaneos_afectados, hallazgos_afectados, detalle)
    VALUES ('purgar', v_esc, v_hall, jsonb_build_object('dias', v_dias));

    RETURN v_esc;
END $$;

COMMIT;
