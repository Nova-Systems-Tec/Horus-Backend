-- =====================================================================
-- 005_nivel_riesgo_critico.sql
-- Añade el nivel "crítico" a nivel_riesgo para igualar los 4 niveles
-- del frontend (Bajo/Medio/Alto/Crítico, ver RiskLabel en osint-portal).
-- ALTER TYPE ... ADD VALUE no se ejecuta dentro de BEGIN/COMMIT.
-- =====================================================================
ALTER TYPE nivel_riesgo ADD VALUE IF NOT EXISTS 'crítico';
