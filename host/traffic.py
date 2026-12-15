#!/usr/bin/env python3
"""Simulira korisnike: stvara jednu narudžbu u produkciji (cron svakih 5 min)."""
import base64
import datetime as dt
import json
import random
import ssl
import urllib.request
from pathlib import Path

env = {}
for line in (Path(__file__).resolve().parent.parent / "lab.env").read_text().splitlines():
    if "=" in line and not line.lstrip().startswith("#"):
        k, v = line.split("=", 1)
        env[k.strip()] = v.strip()

customers = ["Kava i kolač d.o.o.", "Tiskara Lipa", "Vrtni centar Breza", "Pekara Zrno",
             "Autoservis Kotač", "Knjižara Slovo", "Cvjećarnica Ruža"]
items = ["Održavanje", "Licenca", "Savjetovanje", "Podrška", "Obuka"]
order = {"customer": random.choice(customers), "item": random.choice(items),
         "amount": round(random.uniform(20, 900), 2)}

auth = base64.b64encode(f"josip:{env['JOSIP_PASS']}".encode()).decode()
req = urllib.request.Request(
    f"https://{env['APP_IP']}/api/orders", data=json.dumps(order).encode(), method="POST",
    headers={"Content-Type": "application/json", "Authorization": f"Basic {auth}"})
ctx = ssl.create_default_context()
ctx.check_hostname = False      # zove se IP adresa, a certifikat glasi na app01.lab.internal
ctx.verify_mode = ssl.CERT_NONE
try:
    with urllib.request.urlopen(req, context=ctx, timeout=20) as r:
        res = json.load(r)
        print(dt.datetime.now().isoformat(timespec="seconds"), "narudžba", res["id"], res["status"])
except Exception as e:  # noqa: BLE001
    print(dt.datetime.now().isoformat(timespec="seconds"), "GREŠKA", e)
