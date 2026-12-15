"""Aplikacija za narudžbe – poslovna usluga za restore testiranje.

Ovisnosti (namjerno realne):
  dc01  – prijava korisnika preko LDAPS-a (servisni račun svc-app), DNS
  db01  – PostgreSQL baza narudzbe
  fs01  – SMB share za PDF račune
  SMTP  – e-mail potvrda (u produkciji "vanjski" Mailpit, u bubbleu test-gw)
  API   – partnerski API (u produkciji na hostu, u bubbleu mock-api)
  CA    – certifikat za HTTPS (nginx) i za LDAPS
"""
import html
import io
import logging
import os
import smtplib
import ssl
from decimal import Decimal
from email.message import EmailMessage
from urllib.parse import quote

import httpx
import psycopg
import smbclient
from fastapi import Depends, FastAPI, Form, HTTPException, Request
from fastapi.responses import HTMLResponse, RedirectResponse, Response
from fastapi.security import HTTPBasic, HTTPBasicCredentials
from ldap3 import Connection, Server, Tls
from ldap3.core.exceptions import LDAPException
from ldap3.utils.conv import escape_filter_chars
from psycopg.rows import dict_row
from pydantic import BaseModel, Field
from reportlab.lib.pagesizes import A4
from reportlab.pdfbase import pdfmetrics
from reportlab.pdfbase.ttfonts import TTFont
from reportlab.pdfgen import canvas
from starlette.middleware.sessions import SessionMiddleware

log = logging.getLogger("narudzbe")
logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")

E = os.environ.get
LDAP_URL = E("LDAP_URL", "ldaps://dc01.lab.internal")
LDAP_CA_FILE = E("LDAP_CA_FILE", "/etc/ssl/certs/ca-certificates.crt")
LDAP_BASE_DN = E("LDAP_BASE_DN", "DC=lab,DC=internal")
LDAP_BIND_USER = E("LDAP_BIND_USER", "svc-app@lab.internal")
LDAP_BIND_PASSWORD = E("LDAP_BIND_PASSWORD", "")
DB_DSN = E("DB_DSN", "postgresql://app@db01.lab.internal/narudzbe")
SMB_SERVER = E("SMB_SERVER", "fs01.lab.internal")
SMB_SHARE = E("SMB_SHARE", "racuni")
SMB_USER = E("SMB_USER", LDAP_BIND_USER)
SMB_PASSWORD = E("SMB_PASSWORD", LDAP_BIND_PASSWORD)
SMTP_HOST = E("SMTP_HOST", "10.10.10.1")
SMTP_PORT = int(E("SMTP_PORT", "1025"))
MAIL_TO = E("MAIL_TO", "prodaja@lab.internal")
PARTNER_API = E("PARTNER_API", "http://10.10.10.1:8080")
SESSION_SECRET = E("SESSION_SECRET", "promijeni-me")

FONT = "Helvetica"
for path in ("/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",):
    if os.path.exists(path):
        pdfmetrics.registerFont(TTFont("DejaVu", path))
        FONT = "DejaVu"

app = FastAPI(title="Narudžbe – lab.internal")
app.add_middleware(SessionMiddleware, secret_key=SESSION_SECRET, https_only=True)
basic = HTTPBasic(auto_error=False)


# ---------------------------------------------------------------- ovisnosti
def ldap_server() -> Server:
    tls = Tls(validate=ssl.CERT_REQUIRED, ca_certs_file=LDAP_CA_FILE)
    return Server(LDAP_URL, use_ssl=LDAP_URL.startswith("ldaps"), tls=tls, connect_timeout=5)


def svc_connection() -> Connection:
    """Veza sa servisnim računom; diže iznimku ako lozinka ili LDAPS ne valja."""
    return Connection(ldap_server(), user=LDAP_BIND_USER, password=LDAP_BIND_PASSWORD,
                      auto_bind=True, receive_timeout=5)


def authenticate(username: str, password: str) -> dict | None:
    if not username or not password:
        return None
    try:
        svc = svc_connection()
    except LDAPException as e:
        log.error("LDAP servisni račun ne radi: %s", e)
        raise HTTPException(503, f"Prijava nedostupna (LDAP servisni račun): {e}")
    flt = f"(&(objectClass=user)(sAMAccountName={escape_filter_chars(username)}))"
    svc.search(LDAP_BASE_DN, flt, attributes=["displayName"])
    if not svc.entries:
        svc.unbind()
        return None
    dn = svc.entries[0].entry_dn
    svc.unbind()
    user = Connection(ldap_server(), user=dn, password=password, receive_timeout=5)
    ok = user.bind()
    user.unbind()
    return {"username": username, "dn": dn} if ok else None


def db():
    return psycopg.connect(DB_DSN, row_factory=dict_row, connect_timeout=5)


def smb_path(name: str) -> str:
    smbclient.register_session(SMB_SERVER, username=SMB_USER, password=SMB_PASSWORD)
    return rf"\\{SMB_SERVER}\{SMB_SHARE}\{name}"


def make_pdf(order: dict) -> bytes:
    buf = io.BytesIO()
    c = canvas.Canvas(buf, pagesize=A4)
    _, h = A4
    c.setFont(FONT, 18)
    c.drawString(60, h - 80, f"Račun za narudžbu #{order['id']}")
    c.setFont(FONT, 12)
    rows = [
        ("Kupac", order["customer"]),
        ("Stavka", order["item"]),
        ("Iznos", f"{order['amount']:.2f} EUR"),
        ("Datum", order["created_at"].strftime("%d.%m.%Y. %H:%M:%S")),
        ("Izdao", order["created_by"]),
    ]
    y = h - 130
    for k, v in rows:
        c.drawString(60, y, f"{k}:")
        c.drawString(160, y, str(v))
        y -= 22
    c.setFont(FONT, 9)
    c.drawString(60, 60, "Laboratorij lab.internal – Non-Disruptive Restore Testing")
    c.showPage()
    c.save()
    return buf.getvalue()


def send_mail(order: dict) -> str:
    msg = EmailMessage()
    msg["From"] = "narudzbe@lab.internal"
    msg["To"] = MAIL_TO
    msg["Subject"] = f"Narudžba #{order['id']} – {order['customer']}"
    msg.set_content(f"Zaprimljena je narudžba #{order['id']} ({order['item']}, "
                    f"{order['amount']:.2f} EUR) za kupca {order['customer']}.")
    with smtplib.SMTP(SMTP_HOST, SMTP_PORT, timeout=5) as s:
        s.send_message(msg)
    return "poslano"


def notify_partner(order: dict) -> str:
    r = httpx.post(f"{PARTNER_API}/orders", timeout=3, json={
        "id": order["id"], "customer": order["customer"],
        "item": order["item"], "amount": str(order["amount"]),
    })
    return f"HTTP {r.status_code}"


def create_order(customer: str, item: str, amount: Decimal, user: str) -> dict:
    with db() as conn:
        order = conn.execute(
            "INSERT INTO orders (customer, item, amount, created_by) VALUES (%s, %s, %s, %s) RETURNING *",
            (customer, item, amount, user)).fetchone()
        status = {}
        name = f"racun-{order['id']:06d}.pdf"
        try:
            with smbclient.open_file(smb_path(name), mode="wb") as f:
                f.write(make_pdf(order))
            conn.execute("UPDATE orders SET pdf_path = %s WHERE id = %s", (name, order["id"]))
            order["pdf_path"] = name
            status["pdf"] = "spremljen"
        except Exception as e:  # noqa: BLE001 – stanje ovisnosti se vraća klijentu
            log.error("PDF na fs01 nije spremljen: %s", e)
            status["pdf"] = f"greška: {e}"
    for key, fn in (("email", send_mail), ("partner", notify_partner)):
        try:
            status[key] = fn(order)
        except Exception as e:  # noqa: BLE001
            log.error("%s nije uspio: %s", key, e)
            status[key] = f"greška: {e}"
    order["status"] = status
    return order


# ---------------------------------------------------------------- autentikacija
def api_user(request: Request, creds: HTTPBasicCredentials | None = Depends(basic)) -> dict:
    if creds:
        user = authenticate(creds.username, creds.password)
        if user:
            return user
    elif request.session.get("user"):
        return {"username": request.session["user"]}
    raise HTTPException(401, "Potrebna je prijava", headers={"WWW-Authenticate": "Basic"})


# ---------------------------------------------------------------- API
class OrderIn(BaseModel):
    customer: str = Field(min_length=1, max_length=200)
    item: str = Field(default="Usluga", min_length=1, max_length=200)
    amount: Decimal = Field(gt=0, max_digits=10, decimal_places=2)


@app.get("/health")
def health():
    comp = {}
    try:
        with db() as conn:
            conn.execute("SELECT 1")
        comp["db01"] = "ok"
    except Exception as e:  # noqa: BLE001
        comp["db01"] = f"greška: {e}"
    try:
        svc_connection().unbind()
        comp["dc01"] = "ok"
    except Exception as e:  # noqa: BLE001
        comp["dc01"] = f"greška: {e}"
    try:
        smbclient.listdir(smb_path(""))
        comp["fs01"] = "ok"
    except Exception as e:  # noqa: BLE001
        comp["fs01"] = f"greška: {e}"
    ok = all(v == "ok" for v in comp.values())
    body = {"status": "ok" if ok else "degraded", "components": comp}
    if not ok:
        raise HTTPException(503, body)
    return body


@app.get("/api/me")
def me(user: dict = Depends(api_user)):
    return user


@app.get("/api/orders")
def list_orders(limit: int = 20, user: dict = Depends(api_user)):
    limit = max(1, min(limit, 100))
    with db() as conn:
        return conn.execute("SELECT * FROM orders ORDER BY id DESC LIMIT %s", (limit,)).fetchall()


@app.get("/api/orders/{order_id}")
def get_order(order_id: int, user: dict = Depends(api_user)):
    with db() as conn:
        row = conn.execute("SELECT * FROM orders WHERE id = %s", (order_id,)).fetchone()
    if not row:
        raise HTTPException(404, "Narudžba ne postoji")
    return row


@app.post("/api/orders", status_code=201)
def post_order(data: OrderIn, user: dict = Depends(api_user)):
    return create_order(data.customer, data.item, data.amount, user["username"])


@app.get("/api/orders/{order_id}/pdf")
def get_pdf(order_id: int, user: dict = Depends(api_user)):
    order = get_order(order_id, user)
    if not order.get("pdf_path"):
        raise HTTPException(404, "Narudžba nema PDF")
    with smbclient.open_file(smb_path(order["pdf_path"]), mode="rb") as f:
        return Response(f.read(), media_type="application/pdf")


# ---------------------------------------------------------------- jednostavno sučelje
PAGE = """<!doctype html><html lang="hr"><head><meta charset="utf-8"><title>Narudžbe</title>
<style>body{{font-family:system-ui,sans-serif;max-width:860px;margin:40px auto;color:#1a2633}}
table{{border-collapse:collapse;width:100%}}td,th{{border-bottom:1px solid #ddd;padding:6px;text-align:left}}
input{{padding:6px;margin:4px}}button{{padding:6px 14px}}.err{{color:#b00}}</style></head>
<body><h1>Narudžbe <small style="font-size:14px;color:#888">{host}</small></h1>{body}</body></html>"""


def page(body: str) -> HTMLResponse:
    return HTMLResponse(PAGE.format(host=html.escape(os.uname().nodename), body=body))


@app.get("/", response_class=HTMLResponse)
def index(request: Request):
    user = request.session.get("user")
    if not user:
        return RedirectResponse("/login", 303)
    with db() as conn:
        rows = conn.execute("SELECT * FROM orders ORDER BY id DESC LIMIT 20").fetchall()
    trs = "".join(
        f"<tr><td>{r['id']}</td><td>{html.escape(r['customer'])}</td><td>{html.escape(r['item'])}</td>"
        f"<td>{r['amount']:.2f}</td><td>{r['created_at']:%d.%m. %H:%M}</td>"
        f"<td>{'<a href=/api/orders/%d/pdf>PDF</a>' % r['id'] if r['pdf_path'] else ''}</td></tr>"
        for r in rows)
    return page(f"""<p>Prijavljen: <b>{html.escape(user)}</b> · <a href="/logout">odjava</a></p>
<form method="post" action="/orders"><input name="customer" placeholder="Kupac" required>
<input name="item" placeholder="Stavka" value="Usluga"><input name="amount" placeholder="Iznos" required>
<button>Nova narudžba</button></form>
<table><tr><th>#</th><th>Kupac</th><th>Stavka</th><th>Iznos</th><th>Vrijeme</th><th></th></tr>{trs}</table>""")


@app.get("/login", response_class=HTMLResponse)
def login_form(err: str = ""):
    msg = f'<p class="err">{html.escape(err)}</p>' if err else ""
    return page(f"""{msg}<form method="post" action="/login"><input name="username" placeholder="Korisnik">
<input name="password" type="password" placeholder="Lozinka"><button>Prijava</button></form>""")


@app.post("/login")
def login(request: Request, username: str = Form(...), password: str = Form(...)):
    try:
        user = authenticate(username, password)
    except HTTPException as e:
        return RedirectResponse(f"/login?err={quote(str(e.detail))}", 303)
    if not user:
        return RedirectResponse(f"/login?err={quote('Neispravno korisničko ime ili lozinka')}", 303)
    request.session["user"] = user["username"]
    return RedirectResponse("/", 303)


@app.get("/logout")
def logout(request: Request):
    request.session.clear()
    return RedirectResponse("/login", 303)


@app.post("/orders")
def order_form(request: Request, customer: str = Form(...), item: str = Form("Usluga"),
               amount: str = Form(...)):
    user = request.session.get("user")
    if not user:
        return RedirectResponse("/login", 303)
    create_order(customer, item, Decimal(amount.replace(",", ".")), user)
    return RedirectResponse("/", 303)
