"""Cálculo de scores y conversiones de severidad.

Heurística inicial (sin modelo ML todavía):
  - Cada hallazgo abierto suma puntos a su categoría según severidad.
  - Score de categoría = min(100, suma de puntos).
  - Score global = promedio ponderado con los pesos vigentes (suman 100).
La severidad se guarda en hallazgos.criticidad_ml (0-100) hasta que exista el
modelo ML real; al leer se convierte de vuelta a Alta/Media/Baja.
"""

CATEGORIES = ("infraestructura", "identidad", "configuracion", "fugas")

SEVERITY_POINTS = {"alto": 35, "medio": 15, "bajo": 5}
SEVERITY_TO_CRITICIDAD = {"alto": 85, "medio": 50, "bajo": 15}


def criticidad_to_label(value) -> str:
    v = float(value or 0)
    return "Alta" if v >= 70 else "Media" if v >= 40 else "Baja"


def risk_level(score: float) -> str:
    """Umbrales idénticos a RISK_THRESHOLDS del frontend (mockData.ts)."""
    if score >= 80:
        return "crítico"
    if score >= 60:
        return "alto"
    if score >= 30:
        return "medio"
    return "bajo"


def category_scores(findings: list[dict]) -> dict[str, float]:
    totals = {c: 0.0 for c in CATEGORIES}
    for f in findings:
        if f["categoria"] in totals:
            totals[f["categoria"]] += SEVERITY_POINTS.get(f["severidad"], 0)
    return {c: min(100.0, v) for c, v in totals.items()}


def global_score(scores: dict[str, float], weights: dict[str, float]) -> float:
    total_w = sum(weights.get(c, 0) for c in CATEGORIES) or 1
    return round(sum(scores[c] * weights.get(c, 0) for c in CATEGORIES) / total_w, 2)

