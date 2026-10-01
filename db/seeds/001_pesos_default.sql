-- Datos iniciales (solo desarrollo). No incluye contraseñas reales.
-- El hash es un PLACEHOLDER: reemplázalo por un hash generado por tu backend (bcrypt/argon2).
BEGIN;

INSERT INTO usuarios (username, password_hash, rol)
VALUES ('admin', 'CAMBIAR_POR_HASH_REAL', 'admin')
ON CONFLICT (username) DO NOTHING;

-- Pesos por defecto globales (dominio_id NULL): 25% x 4 categorías = 100%
INSERT INTO configuracion_pesos (dominio_id, categoria, peso, actualizado_por)
SELECT NULL, c, 25, (SELECT id FROM usuarios WHERE username = 'admin')
FROM unnest(enum_range(NULL::categoria_riesgo)) AS c
ON CONFLICT DO NOTHING;

COMMIT;
