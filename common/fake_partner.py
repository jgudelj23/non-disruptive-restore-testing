#!/usr/bin/env python3
"""Lažni partnerski API (samo standardna biblioteka).

Na hostu glumi "pravi" vanjski API (--name partner), a na test-gw zamjenu
u bubbleu (--name mock-api). Svaki POST zapisuje u log, pa se može dokazati
je li neka kopija zvala pravi servis.

  POST /<bilo što>        -> 200 {"status": "accepted"}
  GET  /_calls?contains=X -> {"count": broj poziva čije tijelo sadrži X}
"""
import argparse
import datetime as dt
import json
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse

p = argparse.ArgumentParser()
p.add_argument("--name", default="partner")
p.add_argument("--bind", default="0.0.0.0")
p.add_argument("--port", type=int, default=8080)
p.add_argument("--log", default="/var/log/partner-api.log")
args = p.parse_args()
LOG = Path(args.log)
LOG.touch(exist_ok=True)


class H(BaseHTTPRequestHandler):
    def _send(self, code, obj):
        body = json.dumps(obj, ensure_ascii=False).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        n = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(n).decode("utf-8", "replace")
        entry = {"ts": dt.datetime.now().isoformat(timespec="seconds"),
                 "from": self.client_address[0], "path": self.path, "body": body}
        with LOG.open("a", encoding="utf-8") as f:
            f.write(json.dumps(entry, ensure_ascii=False) + "\n")
        self._send(200, {"status": "accepted", "by": args.name})

    def do_GET(self):
        u = urlparse(self.path)
        lines = LOG.read_text(encoding="utf-8").splitlines()
        if u.path == "/_calls":
            needle = parse_qs(u.query).get("contains", [""])[0]
            self._send(200, {"count": sum(needle in line for line in lines)})
        else:
            self._send(200, {"service": args.name, "calls": len(lines)})

    def log_message(self, *a):
        pass


ThreadingHTTPServer((args.bind, args.port), H).serve_forever()
