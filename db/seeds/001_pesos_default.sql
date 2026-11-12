-- Datos iniciales (solo desarrollo). El admin placeholder se crea en la
-- migración 005_admin_placeholder.sql y debe recibir su contraseña con setup_admin.py.
BEGIN;

-- Pesos globales por defecto (25% x 4 categorías), si el admin ya existe.
INSERT INTO configuracion_pesos (dominio_id, categoria, peso, actualizado_por)
SELECT NULL, c, 25, admin.id
FROM unnest(enum_range(NULL::categoria_riesgo)) AS c
CROSS JOIN LATERAL (
    SELECT id FROM usuarios WHERE lower(username) = 'admin' ORDER BY id LIMIT 1
) AS admin
ON CONFLICT DO NOTHING;

COMMIT;
