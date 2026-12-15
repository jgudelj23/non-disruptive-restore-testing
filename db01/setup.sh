#!/usr/bin/env bash
# db01: PostgreSQL s bazom narudzbe.
source "$(dirname "$0")/../common/common.sh"

base
set_fqdn db01 "$DB_IP"
set_dns "$DC_IP"
set_ntp
log "PostgreSQL"
apt_install postgresql

PGV=$(ls /etc/postgresql | sort -V | tail -1)
CONF=/etc/postgresql/$PGV/main
sed -i "s/^#\?listen_addresses.*/listen_addresses = '*'/" "$CONF/postgresql.conf"
if ! grep -q "# lab-pristup" "$CONF/pg_hba.conf"; then
  cat >> "$CONF/pg_hba.conf" <<EOF
# lab-pristup: aplikacija s app01, revizorski račun za testove s 10.10.10.1 (u bubbleu test-gw)
host narudzbe app     $APP_IP/32 scram-sha-256
host narudzbe auditor $GW_IP/32  scram-sha-256
EOF
fi
systemctl restart postgresql

log "baza, uloge i tablica"
sudo -u postgres psql -v ON_ERROR_STOP=1 -q \
  -v app_pass="$DB_APP_PASS" -v audit_pass="$DB_AUDIT_PASS" <<'SQL'
SELECT 'CREATE ROLE app LOGIN' WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'app')\gexec
SELECT 'CREATE ROLE auditor LOGIN' WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'auditor')\gexec
ALTER ROLE app PASSWORD :'app_pass';
ALTER ROLE auditor PASSWORD :'audit_pass';
SELECT 'CREATE DATABASE narudzbe OWNER app' WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = 'narudzbe')\gexec
SQL

sudo -u postgres psql -v ON_ERROR_STOP=1 -q -d narudzbe <<'SQL'
CREATE TABLE IF NOT EXISTS orders (
  id          serial PRIMARY KEY,
  customer    text        NOT NULL,
  item        text        NOT NULL DEFAULT 'Usluga',
  amount      numeric(10,2) NOT NULL CHECK (amount > 0),
  created_by  text        NOT NULL DEFAULT 'sustav',
  created_at  timestamptz NOT NULL DEFAULT now(),
  pdf_path    text
);
ALTER TABLE orders OWNER TO app;
ALTER SEQUENCE orders_id_seq OWNER TO app;
GRANT CONNECT ON DATABASE narudzbe TO auditor;
GRANT USAGE ON SCHEMA public TO auditor;
GRANT SELECT ON orders TO auditor;
INSERT INTO orders (customer, item, amount, created_by)
SELECT * FROM (VALUES
  ('Kava i kolač d.o.o.', 'Održavanje', 120.00, 'sustav'),
  ('Tiskara Lipa', 'Licenca', 450.50, 'sustav'),
  ('Vrtni centar Breza', 'Savjetovanje', 80.00, 'sustav')) v
WHERE NOT EXISTS (SELECT FROM orders);
SQL
log "db01 gotov ($(sudo -u postgres psql -tA -d narudzbe -c 'SELECT count(*) FROM orders') narudžbi)"
