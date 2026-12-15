"""Planirani posao: dnevna sinkronizacija narudžbi s partnerskim API-jem.

Pokreće ga orders-sync.timer svaki dan u 02:00. U kopiji (bubble) timer se
gasi prije testa, jer bi inače kopija slala podatke partneru.
"""
import os
import sys

import httpx
import psycopg
from psycopg.rows import dict_row

DB_DSN = os.environ["DB_DSN"]
PARTNER_API = os.environ.get("PARTNER_API", "http://10.10.10.1:8080")

with psycopg.connect(DB_DSN, row_factory=dict_row, connect_timeout=5) as conn:
    rows = conn.execute(
        "SELECT id FROM orders WHERE created_at > now() - interval '24 hours' ORDER BY id").fetchall()
ids = [r["id"] for r in rows]
r = httpx.post(f"{PARTNER_API}/sync", json={"count": len(ids), "ids": ids}, timeout=10)
print(f"sinkronizirano {len(ids)} narudžbi, partner: HTTP {r.status_code}")
sys.exit(0 if r.is_success else 1)
