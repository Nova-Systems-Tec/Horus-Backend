import psycopg
from psycopg.rows import dict_row

from config import DATABASE_URL


def connect():
    """Nueva conexión; usar como `with connect() as conn:` (commit al salir)."""
    return psycopg.connect(DATABASE_URL, row_factory=dict_row)

