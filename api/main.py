"""API Horus: conecta el frontend (osint-portal), PostgreSQL y el Collector (Celery).

Ejecutar:  uvicorn main:app --reload --port 8000   (desde esta carpeta)
"""

import re
import threading
from datetime import datetime

from celery import Celery
from fastapi import Depends, FastAPI, HTTPException
from fastapi.middleware.cors import CORSMiddleware
from psycopg.types.json import Jsonb
from pydantic import BaseModel

import scoring
from auth import create_token, current_user, require_roles, verify_password
from config import CELERY_BROKER_URL, CELERY_RESULT_BACKEND, CORS_ORIGINS, SCAN_TIMEOUT_S
from db import connect
from reports import router as reports_router
from users import router as users_router

app = FastAPI(title="Horus API")
app.add_middleware(
    CORSMiddleware,
    allow_origins=CORS_ORIGINS,
    allow_methods=["*"],
    allow_headers=["*"],
)
app.include_router(users_router)
app.include_router(reports_router)

# Cliente Celery: solo publica la tarea; el worker vive en el Collector.
celery = Celery("horus_api", broker=CELERY_BROKER_URL, backend=CELERY_RESULT_BACKEND)

# Mismas reglas que Orquestador.validate_domain
DOMAIN_RE = re.compile(
    r"^(?=.{1,253}$)(?!-)[a-z0-9-]{1,63}(?<!-)(\.(?!-)[a-z0-9-]{1,63}(?<!-))+$"
)


# --------------------------------------------------------------------- auth
class LoginIn(BaseModel):
    username: str
    password: str


@app.post("/api/auth/login")
def login(body: LoginIn):
    with connect() as conn:
        row = conn.execute(
            "SELECT id, username, password_hash, rol::text AS rol FROM usuarios WHERE lower(username) = lower(%s)",
            (body.username.strip(),),
        ).fetchone()
    if not row or not verify_password(body.password, row["password_hash"]):
        raise HTTPException(401, "Usuario o contraseña incorrectos.")
    role = "user" if row["rol"] == "analista" else row["rol"]  # rol legado
    return {
        "token": create_token(row["id"], row["username"], role),
        "username": row["username"],
        "role": role,
    }


# ------------------------------------------------------------------ dominios
def _fmt_date(dt: datetime | None) -> str:
    return dt.astimezone().strftime("%d %b %Y, %H:%M") if dt else "Sin escanear"


def _domain_payload(conn, d: dict) -> dict:
    """Arma un dominio con la forma del tipo `Domain` del frontend."""
    did = d["id"]
    last_scan = conn.execute(
        "SELECT id, fecha_inicio, estado::text AS estado FROM escaneos WHERE dominio_id = %s "
        "ORDER BY fecha_inicio DESC LIMIT 1",
        (did,),
    ).fetchone()
    current = conn.execute(
        "SELECT escaneo_id, score_global, nivel_riesgo::text AS nivel FROM v_estado_actual_dominio WHERE dominio_id = %s",
        (did,),
    ).fetchone()

    categories = {c: 0 for c in scoring.CATEGORIES}
    findings = []
    score, risk = 0, "Bajo"
    if current:
        score = round(float(current["score_global"]))
        risk = current["nivel"].capitalize()
        for r in conn.execute(
            "SELECT categoria::text AS categoria, score FROM score_categoria WHERE escaneo_id = %s",
            (current["escaneo_id"],),
        ):
            categories[r["categoria"]] = round(float(r["score"]))
        for h in conn.execute(
            "SELECT id, titulo, categoria::text AS categoria, criticidad_ml FROM hallazgos "
            "WHERE escaneo_id = %s AND estado = 'abierto' ORDER BY criticidad_ml DESC NULLS LAST",
            (current["escaneo_id"],),
        ):
            findings.append(
                {
                    "id": str(h["id"]),
                    "title": h["titulo"],
                    "category": h["categoria"],
                    "severity": scoring.criticidad_to_label(h["criticidad_ml"]),
                }
            )

    history_rows = conn.execute(
        "SELECT fecha_inicio, score_global FROM v_score_historico WHERE dominio_id = %s "
        "ORDER BY fecha_inicio DESC LIMIT 6",
        (did,),
    ).fetchall()
    history = [
        {"date": r["fecha_inicio"].astimezone().strftime("%d %b"), "score": round(float(r["score_global"]))}
        for r in reversed(history_rows)
    ]
    return {
        "id": str(did),
        "name": d["nombre"],
        "score": score,
        "riskLabel": risk,
        "categories": categories,
        "findings": findings,
        "history": history,
        "lastScan": _fmt_date(last_scan["fecha_inicio"]) if last_scan else "Sin escanear",
        "scanStatus": last_scan["estado"] if last_scan else None,
    }


@app.get("/api/domains")
def list_domains(user: dict = Depends(current_user)):
    with connect() as conn:
        rows = conn.execute(
            "SELECT id, nombre FROM dominios WHERE estado = 'activo' ORDER BY nombre"
        ).fetchall()
        return [_domain_payload(conn, d) for d in rows]


class DomainIn(BaseModel):
    nombre: str


@app.post("/api/domains", status_code=201)
def authorize_domain(body: DomainIn, user: dict = Depends(require_roles("admin", "editor"))):
    name = body.nombre.strip().lower().rstrip(".")
    if not DOMAIN_RE.match(name):
        raise HTTPException(422, "Dominio inválido.")
    with connect() as conn:
        d = conn.execute(
            "INSERT INTO dominios (nombre, autorizado_por) VALUES (%s, %s) "
            "ON CONFLICT (nombre) DO UPDATE SET estado = 'activo' RETURNING id, nombre",
            (name, user["id"]),
        ).fetchone()
        return _domain_payload(conn, d)


# ------------------------------------------------------------------ escaneos
def _persist_report(scan_id: int, dominio_id: int, report: dict) -> None:
    # "informativo" (p. ej. WHOIS "Sin hallazgos") no es un riesgo: no se guarda.
    findings = [
        h
        for h in report.get("hallazgos", [])
        if h.get("categoria") in scoring.CATEGORIES and h.get("severidad") in scoring.SEVERITY_POINTS
    ]
    ok_modules = [e["modulo"] for e in report.get("ejecuciones", []) if e["estado"] == "ok"]
    if not ok_modules:
        raise RuntimeError("Ningún módulo del collector terminó correctamente.")

    with connect() as conn:
        for h in findings:
            conn.execute(
                "INSERT INTO hallazgos (escaneo_id, modulo_origen, categoria, detalle, titulo, "
                "evidencia, criticidad_ml, recomendacion, activo_afectado) "
                "VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s)",
                (
                    scan_id,
                    h["modulo_origen"],
                    h["categoria"],
                    h.get("detalle") or h["titulo"],
                    h["titulo"],
                    Jsonb(h.get("evidencia") or {}),
                    scoring.SEVERITY_TO_CRITICIDAD[h["severidad"]],
                    h.get("recomendacion"),
                    h.get("activo_afectado"),
                ),
            )

        weights = {
            r["categoria"]: float(r["peso"] if r["peso"] is not None else 25)
            for r in conn.execute(
                "SELECT categoria::text AS categoria, peso FROM v_pesos_efectivos WHERE dominio_id = %s",
                (dominio_id,),
            )
        }
        scores = scoring.category_scores(findings)
        glob = scoring.global_score(scores, weights)
        for cat, val in scores.items():
            conn.execute(
                "INSERT INTO score_categoria (escaneo_id, categoria, score, peso_aplicado) VALUES (%s, %s, %s, %s)",
                (scan_id, cat, val, weights.get(cat, 25)),
            )
        prev = conn.execute(
            "SELECT score_global FROM v_score_historico WHERE dominio_id = %s AND escaneo_id <> %s "
            "ORDER BY fecha_inicio DESC LIMIT 1",
            (dominio_id, scan_id),
        ).fetchone()
        growth = round(glob - float(prev["score_global"]), 2) if prev else None
        conn.execute(
            "INSERT INTO score_global (escaneo_id, score_global, nivel_riesgo, crecimiento_vs_anterior) "
            "VALUES (%s, %s, %s, %s)",
            (scan_id, glob, scoring.risk_level(glob), growth),
        )
        conn.execute(
            "UPDATE escaneos SET estado = 'completado', fecha_fin = now(), modulos_ejecutados = %s WHERE id = %s",
            (Jsonb(ok_modules), scan_id),
        )


def _run_scan_job(scan_id: int, dominio_id: int, domain: str) -> None:
    """Hilo en segundo plano: lanza la tarea Celery, espera y guarda el resultado."""
    try:
        result = celery.send_task("horus_collector.run_scan", args=[domain])
        report = result.get(timeout=SCAN_TIMEOUT_S)
        _persist_report(scan_id, dominio_id, report)
    except Exception as exc:  # noqa: BLE001 - cualquier fallo marca el escaneo como fallido
        print(f"[scan {scan_id}] falló: {exc!r}")
        with connect() as conn:
            conn.execute(
                "UPDATE escaneos SET estado = 'fallido', fecha_fin = now() WHERE id = %s", (scan_id,)
            )


@app.post("/api/domains/{domain_id}/scan", status_code=202)
def start_scan(domain_id: int, user: dict = Depends(require_roles("admin", "editor", "user", "analista"))):
    with connect() as conn:
        d = conn.execute(
            "SELECT id, nombre FROM dominios WHERE id = %s AND estado = 'activo'", (domain_id,)
        ).fetchone()
        if not d:
            raise HTTPException(404, "Dominio no encontrado.")
        if conn.execute(
            "SELECT 1 FROM escaneos WHERE dominio_id = %s AND estado = 'en_progreso' "
            "AND fecha_inicio > now() - interval '30 minutes'",
            (domain_id,),
        ).fetchone():
            raise HTTPException(409, "Ya hay un escaneo en curso para este dominio.")
        scan = conn.execute(
            "INSERT INTO escaneos (dominio_id, tipo_disparo, activado_por) VALUES (%s, 'manual', %s) RETURNING id",
            (domain_id, user["id"]),
        ).fetchone()
    threading.Thread(
        target=_run_scan_job, args=(scan["id"], d["id"], d["nombre"]), daemon=True
    ).start()
    return {"scanId": scan["id"], "status": "en_progreso"}


@app.get("/api/scans/{scan_id}")
def scan_status(scan_id: int, user: dict = Depends(current_user)):
    with connect() as conn:
        row = conn.execute(
            "SELECT id, dominio_id, estado::text AS estado FROM escaneos WHERE id = %s", (scan_id,)
        ).fetchone()
    if not row:
        raise HTTPException(404, "Escaneo no encontrado.")
    return {"scanId": row["id"], "domainId": str(row["dominio_id"]), "status": row["estado"]}


@app.get("/api/health")
def health():
    return {"ok": True}

