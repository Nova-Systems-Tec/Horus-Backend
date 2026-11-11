"""Gestión de usuarios (solo admin): listar, crear y editar cuentas en PostgreSQL."""

import re
from typing import Literal, Optional

import psycopg.errors
from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel

from auth import hash_password, require_roles
from db import connect

router = APIRouter(prefix="/api/users", tags=["users"])

Role = Literal["admin", "editor", "user", "viewer"]

# Letras (con acentos), números y . _ @ -  ; se permiten espacios sueltos entre palabras
USERNAME_RE = re.compile(r"^[\w.@-]+(?: [\w.@-]+)*$")
USERNAME_MIN = 3
USERNAME_MAX = 50
PASSWORD_MIN = 8
PASSWORD_MAX = 64  # bcrypt ignora/rechaza lo que pase de 72 bytes; dejamos margen
SPECIAL_RE = re.compile(r"[^A-Za-z0-9]")


def validate_username(username: str) -> str:
    username = username.strip()
    if not USERNAME_MIN <= len(username) <= USERNAME_MAX:
        raise HTTPException(422, f"El usuario debe tener de {USERNAME_MIN} a {USERNAME_MAX} caracteres.")
    if not USERNAME_RE.match(username):
        raise HTTPException(
            422, "El usuario solo puede tener letras, números, espacios y . _ @ - (sin espacios dobles)."
        )
    return username


def validate_password(password: str) -> None:
    """Estándar: 8-64 caracteres con mayúscula, minúscula, número y carácter especial."""
    problems = []
    if len(password) < PASSWORD_MIN:
        problems.append(f"mínimo {PASSWORD_MIN} caracteres")
    if len(password) > PASSWORD_MAX:
        problems.append(f"máximo {PASSWORD_MAX} caracteres")
    if not re.search(r"[A-Z]", password):
        problems.append("una mayúscula")
    if not re.search(r"[a-z]", password):
        problems.append("una minúscula")
    if not re.search(r"\d", password):
        problems.append("un número")
    if not SPECIAL_RE.search(password):
        problems.append("un carácter especial (!@#$%...)")
    if re.search(r"\s", password):
        problems.append("sin espacios")
    if problems:
        raise HTTPException(422, "La contraseña requiere: " + ", ".join(problems) + ".")


def _to_dict(row: dict) -> dict:
    role = "user" if row["rol"] == "analista" else row["rol"]  # rol legado
    return {
        "id": row["id"],
        "username": row["username"],
        "role": role,
        "createdAt": row["fecha_creacion"].isoformat(),
    }


_SELECT = "SELECT id, username, rol::text AS rol, fecha_creacion FROM usuarios"


class UserCreate(BaseModel):
    username: str
    password: str
    role: Role


class UserUpdate(BaseModel):
    username: Optional[str] = None
    password: Optional[str] = None  # None o "" = no cambiar
    role: Optional[Role] = None


@router.get("")
def list_users(admin: dict = Depends(require_roles("admin"))):
    with connect() as conn:
        rows = conn.execute(f"{_SELECT} ORDER BY id").fetchall()
    return [_to_dict(r) for r in rows]


@router.post("", status_code=201)
def create_user(body: UserCreate, admin: dict = Depends(require_roles("admin"))):
    username = validate_username(body.username)
    validate_password(body.password)
    with connect() as conn:
        if conn.execute(
            "SELECT 1 FROM usuarios WHERE lower(username) = lower(%s)", (username,)
        ).fetchone():
            raise HTTPException(409, "Ya existe un usuario con ese nombre.")
        try:
            row = conn.execute(
                "INSERT INTO usuarios (username, password_hash, rol) "
                "VALUES (%s, %s, %s::rol_usuario) "
                "RETURNING id, username, rol::text AS rol, fecha_creacion",
                (username, hash_password(body.password), body.role),
            ).fetchone()
        except psycopg.errors.UniqueViolation:
            raise HTTPException(409, "Ya existe un usuario con ese nombre.")
    return _to_dict(row)


@router.patch("/{user_id}")
def update_user(user_id: int, body: UserUpdate, admin: dict = Depends(require_roles("admin"))):
    with connect() as conn:
        current = conn.execute(f"{_SELECT} WHERE id = %s", (user_id,)).fetchone()
        if not current:
            raise HTTPException(404, "Usuario no encontrado.")
        current_role = "user" if current["rol"] == "analista" else current["rol"]

        new_username = validate_username(body.username) if body.username is not None else None
        new_role = body.role

        # Un admin no puede cambiarse a sí mismo el nombre ni el rol:
        # evita quedarse sin administradores y mantiene válido su token.
        if user_id == admin["id"]:
            if new_username is not None and new_username != current["username"]:
                raise HTTPException(400, "No puedes cambiar tu propio nombre de usuario.")
            if new_role is not None and new_role != current_role:
                raise HTTPException(400, "No puedes cambiar tu propio rol.")

        sets, params = [], []
        if new_username is not None and new_username != current["username"]:
            if conn.execute(
                "SELECT 1 FROM usuarios WHERE lower(username) = lower(%s) AND id <> %s",
                (new_username, user_id),
            ).fetchone():
                raise HTTPException(409, "Ya existe un usuario con ese nombre.")
            sets.append("username = %s")
            params.append(new_username)
        if new_role is not None and new_role != current_role:
            sets.append("rol = %s::rol_usuario")
            params.append(new_role)
        if body.password:
            validate_password(body.password)
            sets.append("password_hash = %s")
            params.append(hash_password(body.password))

        if sets:
            try:
                conn.execute(
                    f"UPDATE usuarios SET {', '.join(sets)} WHERE id = %s", (*params, user_id)
                )
            except psycopg.errors.UniqueViolation:
                raise HTTPException(409, "Ya existe un usuario con ese nombre.")
        row = conn.execute(f"{_SELECT} WHERE id = %s", (user_id,)).fetchone()
    return _to_dict(row)


@router.delete("/{user_id}")
def delete_user(user_id: int, admin: dict = Depends(require_roles("admin"))):
    if user_id == admin["id"]:
        raise HTTPException(400, "No puedes eliminar tu propia cuenta.")
    with connect() as conn:
        target = conn.execute("SELECT id, username FROM usuarios WHERE id = %s", (user_id,)).fetchone()
        if not target:
            raise HTTPException(404, "Usuario no encontrado.")
        # Reasigna referencias históricas al admin que ejecuta la baja para no romper FKs ni perder dominios/escaneos
        conn.execute("UPDATE dominios SET autorizado_por = %s WHERE autorizado_por = %s", (admin["id"], user_id))
        conn.execute("UPDATE escaneos SET activado_por = %s WHERE activado_por = %s", (admin["id"], user_id))
        conn.execute(
            "UPDATE configuracion_pesos SET actualizado_por = %s WHERE actualizado_por = %s",
            (admin["id"], user_id),
        )
        conn.execute(
            "UPDATE politica_retencion SET actualizado_por = %s WHERE actualizado_por = %s",
            (admin["id"], user_id),
        )
        conn.execute("DELETE FROM usuarios WHERE id = %s", (user_id,))
    return {"ok": True, "deletedId": user_id, "username": target["username"]}


