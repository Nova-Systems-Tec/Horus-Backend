from datetime import datetime, timedelta, timezone

import bcrypt
import jwt
from fastapi import Depends, HTTPException
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer

from config import JWT_EXPIRE_HOURS, JWT_SECRET
from db import connect

_bearer = HTTPBearer(auto_error=False)


def hash_password(password: str) -> str:
    return bcrypt.hashpw(password.encode(), bcrypt.gensalt()).decode()


def verify_password(password: str, password_hash: str) -> bool:
    try:
        return bcrypt.checkpw(password.encode(), password_hash.encode())
    except ValueError:  # hash placeholder / inválido
        return False


def create_token(user_id: int, username: str, role: str) -> str:
    exp = datetime.now(timezone.utc) + timedelta(hours=JWT_EXPIRE_HOURS)
    return jwt.encode(
        {"sub": str(user_id), "username": username, "role": role, "exp": exp},
        JWT_SECRET,
        algorithm="HS256",
    )


def current_user(creds: HTTPAuthorizationCredentials = Depends(_bearer)) -> dict:
    if creds is None:
        raise HTTPException(401, "No autenticado")
    try:
        data = jwt.decode(creds.credentials, JWT_SECRET, algorithms=["HS256"])
        user_id = int(data["sub"])
    except (jwt.PyJWTError, KeyError, ValueError):
        raise HTTPException(401, "Token inválido o expirado")
    with connect() as conn:
        row = conn.execute(
            "SELECT id, username, rol::text AS rol FROM usuarios WHERE id = %s",
            (user_id,),
        ).fetchone()
    if not row:
        raise HTTPException(401, "El usuario ya no existe en la base de datos")
    role = "user" if row["rol"] == "analista" else row["rol"]
    return {"id": row["id"], "username": row["username"], "role": role}


def require_roles(*roles: str):
    def checker(user: dict = Depends(current_user)) -> dict:
        if user["role"] not in roles:
            raise HTTPException(403, "Permisos insuficientes")
        return user

    return checker

