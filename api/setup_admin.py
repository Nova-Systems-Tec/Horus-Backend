"""Crea la cuenta admin localmente o restablece su contraseña de forma segura."""

from getpass import getpass
from typing import cast

from fastapi import HTTPException
from psycopg.rows import DictRow

from auth import hash_password
from db import connect
from users import validate_password


def main() -> None:
    password = getpass("Nueva contraseña para admin: ")
    confirmation = getpass("Confirma la contraseña: ")
    if password != confirmation:
        raise SystemExit("Las contraseñas no coinciden.")

    try:
        validate_password(password)
    except HTTPException as exc:
        raise SystemExit(exc.detail) from None

    with connect() as conn:
        existing = cast(
            DictRow | None,
            conn.execute(
                "SELECT id, rol::text AS rol FROM usuarios WHERE lower(username) = 'admin'"
            ).fetchone(),
        )
        if existing:
            if existing["rol"] != "admin":
                raise SystemExit("La cuenta admin existe, pero no tiene el rol admin.")
            admin_id = existing["id"]
            conn.execute(
                "UPDATE usuarios SET password_hash = %s WHERE id = %s",
                (hash_password(password), admin_id),
            )
        else:
            inserted = cast(
                DictRow | None,
                conn.execute(
                    "INSERT INTO usuarios (username, password_hash, rol) "
                    "VALUES ('admin', %s, 'admin') RETURNING id",
                    (hash_password(password),),
                ).fetchone(),
            )
            if inserted is None:
                raise RuntimeError("No se pudo crear la cuenta admin.")
            admin_id = inserted["id"]

        conn.execute(
            "INSERT INTO configuracion_pesos "
            "(dominio_id, categoria, peso, actualizado_por) "
            "SELECT NULL, c, 25, %s "
            "FROM unnest(enum_range(NULL::categoria_riesgo)) AS c "
            "ON CONFLICT DO NOTHING",
            (admin_id,),
        )

    print("Cuenta admin lista. No se crearon otras cuentas.")


if __name__ == "__main__":
    main()
