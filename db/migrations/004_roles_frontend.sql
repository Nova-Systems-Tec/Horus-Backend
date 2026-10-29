-- =====================================================================
-- 004_roles_frontend.sql
-- Amplía rol_usuario para igualar los 4 roles del frontend:
--   admin, editor, user, viewer   ('analista' se conserva por compatibilidad)
-- ALTER TYPE ... ADD VALUE no se ejecuta dentro de BEGIN/COMMIT.
-- =====================================================================
ALTER TYPE rol_usuario ADD VALUE IF NOT EXISTS 'editor';
ALTER TYPE rol_usuario ADD VALUE IF NOT EXISTS 'user';
ALTER TYPE rol_usuario ADD VALUE IF NOT EXISTS 'viewer';

