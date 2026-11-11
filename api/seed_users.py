"""Crea/actualiza los 4 usuarios demo del frontend con hash bcrypt real.

Uso (desde la carpeta api del backend):  python seed_users.py
Solo para desarrollo: cambia las contraseñas en cualquier entorno real.
"""

from auth import hash_password
from db import connect

USERS = [("admin", "admin123", "admin"), ("editor", "editor123", "editor"),
         ("user", "user123", "user"), ("viewer", "viewer123", "viewer")]

with connect() as conn:
    for username, password, rol in USERS:
        conn.execute(
            "INSERT INTO usuarios (username, password_hash, rol) VALUES (%s, %s, %s) "
            "ON CONFLICT (username) DO UPDATE SET password_hash = EXCLUDED.password_hash, rol = EXCLUDED.rol",
            (username, hash_password(password), rol),
        )
    # pesos globales por defecto si aún no existen (seed 001 los crea con el admin)
    admin_id = conn.execute("SELECT id FROM usuarios WHERE username = 'admin'").fetchone()["id"]
    conn.execute(
        "INSERT INTO configuracion_pesos (dominio_id, categoria, peso, actualizado_por) "
        "SELECT NULL, c, 25, %s FROM unnest(enum_range(NULL::categoria_riesgo)) AS c "
        "ON CONFLICT DO NOTHING",
        (admin_id,),
    )
print("Usuarios demo listos:", ", ".join(u[0] for u in USERS))
