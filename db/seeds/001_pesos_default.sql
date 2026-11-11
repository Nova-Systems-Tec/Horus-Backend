-- Datos iniciales (solo desarrollo). No incluye contraseñas reales.
BEGIN;

-- Crea el usuario admin o restablece su contraseña con bcrypt usando:
--   python api/setup_admin.py
-- Pesos globales por defecto (25% x 4 categorías), si el admin ya existe.
INSERT INTO configuracion_pesos (dominio_id, categoria, peso, actualizado_por)
SELECT NULL, c, 25, admin.id
FROM unnest(enum_range(NULL::categoria_riesgo)) AS c
CROSS JOIN LATERAL (
    SELECT id FROM usuarios WHERE lower(username) = 'admin' ORDER BY id LIMIT 1
) AS admin
ON CONFLICT DO NOTHING;

COMMIT;
