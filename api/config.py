"""Configuración de la API (variables de entorno; .env en la raíz del backend)."""

import os
from pathlib import Path

from dotenv import load_dotenv

load_dotenv(Path(__file__).resolve().parent.parent / ".env", encoding="utf-8-sig")

DATABASE_URL = os.getenv("DATABASE_URL") or (
    "postgresql://{u}:{p}@{h}:{port}/{db}".format(
        u=os.getenv("POSTGRES_USER", "scanuser"),
        p=os.getenv("POSTGRES_PASSWORD", ""),
        h=os.getenv("POSTGRES_HOST", "localhost"),
        port=os.getenv("POSTGRES_PORT", "5432"),
        db=os.getenv("POSTGRES_DB", "postgresHorus"),
    )
)

# Obligatorio en producción: openssl rand -hex 32
JWT_SECRET = os.getenv("JWT_SECRET", "dev-only-cambiar-en-produccion")
JWT_EXPIRE_HOURS = int(os.getenv("JWT_EXPIRE_HOURS", "8"))

CELERY_BROKER_URL = os.getenv("CELERY_BROKER_URL", "redis://localhost:6379/0")
CELERY_RESULT_BACKEND = os.getenv("CELERY_RESULT_BACKEND", "redis://localhost:6379/1")
SCAN_TIMEOUT_S = int(os.getenv("SCAN_TIMEOUT_S", "420"))

CORS_ORIGINS = os.getenv("CORS_ORIGINS", "http://localhost:5173").split(",")

