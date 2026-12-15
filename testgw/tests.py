#!/opt/rt/venv/bin/python
"""Funkcionalna validacija vraćene poslovne usluge (pokreće se na test-gw u bubbleu).

Upotreba: tests.py <run-id>
Na stdout ispisuje JSON s rezultatom svake provjere (zahtjev 4. poglavlja zadatka).
"""
import json
import sys
import time
from pathlib import Path

import psycopg
import requests
import smbclient

ENV = {}
for line in Path("/opt/rt/lab.env").read_text().splitlines():
    if "=" in line and not line.lstrip().startswith("#"):
        k, v = line.split("=", 1)
        ENV[k.strip()] = v.strip()

RUN_ID = sys.argv[1] if len(sys.argv) > 1 else time.strftime("%Y%m%d-%H%M%S")
DOMAIN = ENV["DOMAIN"]
BASE = f"https://app01.{DOMAIN}"
CA = "/usr/local/share/ca-certificates/lab-ca.crt"
AUTH = ("josip", ENV["JOSIP_PASS"])
CUSTOMER = f"RT-{RUN_ID}"

out = {"run_id": RUN_ID, "checks": []}
ctx = {}


def check(name):
    def wrap(fn):
        t = time.time()
        try:
            detail = fn()
            ok = True
        except Exception as e:  # noqa: BLE001 – svaki neuspjeh je rezultat testa
            detail, ok = f"{type(e).__name__}: {e}", False
        out["checks"].append({"name": name, "ok": ok, "detail": detail,
                              "ms": round((time.time() - t) * 1000)})
        return fn
    return wrap


# 0. čekanje da usluga bude spremna (mjeri se kao dio funkcionalnog oporavka)
t0 = time.time()
last = None
while time.time() - t0 < 240:
    try:
        r = requests.get(f"{BASE}/health", verify=CA, timeout=5)
        last = r.json()
        if r.status_code == 200:
            break
    except Exception as e:  # noqa: BLE001
        last = str(e)
    time.sleep(3)
out["ready_s"] = round(time.time() - t0, 1)
out["health"] = last


@check("1 prijava legitimnog korisnika")
def _():
    r = requests.get(f"{BASE}/api/me", auth=AUTH, verify=CA, timeout=15)
    r.raise_for_status()
    return f"prijavljen {r.json()['username']}"


@check("2 dohvat postojećih podataka")
def _():
    r = requests.get(f"{BASE}/api/orders?limit=1", auth=AUTH, verify=CA, timeout=15)
    r.raise_for_status()
    latest = r.json()[0]
    out["latest_before_test"] = {"id": latest["id"], "created_at": latest["created_at"]}
    r = requests.get(f"{BASE}/api/orders/{latest['id']}", auth=AUTH, verify=CA, timeout=15)
    r.raise_for_status()
    return f"zadnja narudžba #{latest['id']} od {latest['created_at']}"


@check("3 nova poslovna transakcija")
def _():
    r = requests.post(f"{BASE}/api/orders", auth=AUTH, verify=CA, timeout=30,
                      json={"customer": CUSTOMER, "item": "Test oporavka", "amount": "1.00"})
    r.raise_for_status()
    o = r.json()
    ctx["order"] = o
    out["new_order_id"] = o["id"]
    return f"narudžba #{o['id']}, status ovisnosti: {o['status']}"


@check("4 zapis u bazi (kopija db01)")
def _():
    oid = ctx["order"]["id"]
    with psycopg.connect(host=f"db01.{DOMAIN}", dbname="narudzbe", user="auditor",
                         password=ENV["DB_AUDIT_PASS"], connect_timeout=5) as c:
        row = c.execute("SELECT customer FROM orders WHERE id = %s", (oid,)).fetchone()
    assert row and row[0] == CUSTOMER, f"redak #{oid} nije pronađen"
    return f"redak #{oid} postoji"


@check("5 generirana datoteka (kopija fs01)")
def _():
    name = ctx["order"].get("pdf_path")
    assert name, f"aplikacija nije spremila PDF: {ctx['order']['status'].get('pdf')}"
    smbclient.register_session(f"fs01.{DOMAIN}", username=f"josip@{DOMAIN}",
                               password=ENV["JOSIP_PASS"])
    st = smbclient.stat(rf"\\fs01.{DOMAIN}\racuni\{name}")
    assert st.st_size > 0, "PDF je prazan"
    return f"{name}, {st.st_size} B"


@check("6 e-mail i API završili u zamjenama u bubbleu")
def _():
    m = requests.get("http://127.0.0.1:8025/api/v1/search", params={"query": CUSTOMER}, timeout=5).json()
    mails = len(m.get("messages") or [])
    calls = requests.get("http://127.0.0.1:8080/_calls", params={"contains": CUSTOMER}, timeout=5).json()["count"]
    assert mails >= 1, "e-mail nije stigao u Mailpit na test-gw"
    assert calls >= 1, "poziv nije stigao u mock-api"
    return f"Mailpit (bubble): {mails} poruka, mock-api: {calls} poziva"


out["ok"] = all(c["ok"] for c in out["checks"])
print(json.dumps(out, ensure_ascii=False, indent=2, default=str))
