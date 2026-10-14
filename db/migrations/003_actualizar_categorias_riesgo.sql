BEGIN;

ALTER TYPE categoria_riesgo RENAME VALUE 'categoria_1' TO 'infraestructura';
ALTER TYPE categoria_riesgo RENAME VALUE 'categoria_2' TO 'identidad';
ALTER TYPE categoria_riesgo RENAME VALUE 'categoria_3' TO 'configuracion';
ALTER TYPE categoria_riesgo RENAME VALUE 'categoria_4' TO 'fugas';

COMMIT;