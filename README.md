# Non-Disruptive Restore Testing in Virtualized IT Environments

Projekt na kolegiju **Sigurnost informacijskih sustava**, FOI Varaždin, 2026./27.
Autori: **Josip Gudelj**, **Anja Barle**

Cilj projekta je dokazati da se iz backupa može vratiti **cijela poslovna usluga**, a ne samo pojedini
poslužitelj, i to **bez utjecaja na produkciju**. Kopije sustava vraćaju se iz backupa u izoliranu mrežu
(„bubble“), tamo se pokreću redom ovisnosti i provjeravaju poslovnim testovima, a zatim se uklanjaju.

## Laboratorij

```
Windows 11 → Oracle VirtualBox → Proxmox VE 9 (host, 10.10.10.1) + Proxmox Backup Server
                                   ├─ vmbr0 produkcija: dc01 .11 · db01 .12 · fs01 .13 · app01 .14
                                   └─ vmbr1 bubble:     test-gw 10.10.10.1 + kopije 9101–9104
```

| Sustav | Uloga |
| --- | --- |
| dc01 | Samba Active Directory, DNS, interna CA (LDAPS) |
| db01 | PostgreSQL, baza narudžbi |
| fs01 | Samba share za PDF račune |
| app01 | aplikacija za narudžbe (FastAPI iza nginxa, HTTPS) |
| test-gw | u bubbleu zamjenjuje vanjski e-mail (Mailpit) i partnerski API; pokreće testove |

## Rezultati (14. 12. 2026.)

| Mjerenje (razina 5, cijela usluga) | Vrijednost |
| --- | --- |
| Točka oporavka | backup star 4,5 min |
| Trajanje restorea | 839 s (4 sustava) |
| Usluga ponovno radi | 1219 s od početka testa |
| Gubitak podataka | 1 narudžba |
| Funkcionalne provjere | 6/6 prošlo |
| Utjecaj na produkciju | 0 e-mailova, 0 API poziva |

Testirano je pet razina (datoteka, baza, VM, ovisni sustavi, cijela usluga) i tri kontrolirana kvara
(pogrešna lozinka servisnog računa, obrisan privatni ključ certifikata, obrisan DNS zapis).
Snimke zaslona su u mapi [`dokazi/`](dokazi/).

## Alati

Oracle VirtualBox · Proxmox VE 9 · Proxmox Backup Server · Debian 13 + cloud-init · Samba AD ·
PostgreSQL · FastAPI + nginx · Mailpit · Python · Bash

> Lozinke u `lab.env.example` služe samo za izolirani laboratorij. Prava konfiguracija (`lab.env`) nije u repozitoriju.

# Upute za pokretanje

Sve naredbe se pokreću u **ljusci Proxmox hosta** (web sučelje → čvor `pve` → **Shell**) kao root,
iz mape `/root/restore-lab`.

## 0. Prebaci paket na Proxmox

Na **Windowsima** u PowerShellu (IP je adresa tvog Proxmoxa):

```powershell
scp -P 2222 $HOME\Downloads\restore-lab.zip root@localhost:/root/
```

U **Proxmox Shellu**:

```bash
apt update && apt install -y unzip jq
cd /root && unzip -o restore-lab.zip && cd restore-lab
cp lab.env.example lab.env        # po želji promijeni lozinke: nano lab.env
```

## 1. Mreže (jednom)

```bash
ip -br link                        # ime mrežne kartice, u VirtualBoxu enp0s3
cat /etc/network/interfaces        # zapiši address i gateway koje je postavila instalacija
nano /etc/network/interfaces       # zamijeni sadržaj s host/interfaces.example (svoje ime kartice, IP, gateway)
ifreload -a
ip -br addr                        # vmbr0 = 10.10.10.1/24, vmbr1 bez adrese
```

Ako izgubiš web sučelje, u VirtualBox konzoli Proxmoxa popravi `/etc/network/interfaces` i ponovi `ifreload -a`.

## 2. Izgradnja laboratorija (redom)

| Korak | Naredba | Što radi | Trajanje |
| --- | --- | --- | --- |
| 2.1 | `bash host/01-template.sh` | Debian 13 predložak 9999 | ~3 min |
| 2.2 | `bash host/02-clone.sh` | VM-ovi 101–104 i test-gw 9000 | ~2 min |
| 2.3 | `bash host/03-external.sh` | „vanjski“ Mailpit, partnerski API, NTP, promet | ~1 min |
| 2.4 | `bash host/04-deploy.sh` | dc01 → db01 → fs01 → app01 → test-gw | ~20–30 min |
| 2.5 | `bash host/05-pbs.sh` | Proxmox Backup Server, backup svaka 2 h, prvi backup | ~10 min |
| 2.6 | `bash host/06-testgw-to-bubble.sh` | test-gw seli u bubble (vmbr1, 10.10.10.1) | ~1 min |

Ako neki sustav padne u 2.4, popravi i ponovi samo njega: `bash host/04-deploy.sh fs01`.
Provjera produkcije: u pregledniku `https://10.10.10.14` ne radi s laptopa (interna mreža), pa:
`curl -sk -u josip:Lab-Josip-2026! https://10.10.10.14/health | jq`.

## 3. Testovi oporavka

| Razina | Naredba | Što bilježiš |
| --- | --- | --- |
| 1 Datoteka | Web sučelje: Datacenter → pbs-lab → Backups → fs01 → **File Restore** → `/srv/racuni/racun-….pdf` → Download. Usporedi `sha256sum` s originalom (`bash scripts/vm.sh 103 sha256sum /srv/racuni/racun-000004.pdf`) i dozvole (`bash scripts/vm.sh 103 getfacl /srv/racuni/racun-000004.pdf`) | hash, dozvole, trajanje |
| 2 Baza | `bash scripts/restore_only.sh 102` pa `bash scripts/vm.sh 9102 "sudo -u postgres psql -d narudzbe -c 'SELECT max(id), max(created_at) FROM orders'"` i isto na 102 | stvarni RPO = razlika |
| 3 VM | `bash scripts/teardown.sh; bash scripts/restore_only.sh 104` | kopija radi, original radi |
| 4 Ovisni | `bash scripts/teardown.sh; bash scripts/restore_only.sh 102 104 gw` pa `bash scripts/vm.sh 9104 "curl -sk https://localhost/health"` | koje ovisnosti fale |
| 5 Usluga | `bash scripts/run_restore_test.sh` | izvještaj u `reports/<vrijeme>/report.json` |

Nakon razina 2–4 uvijek `bash scripts/teardown.sh`.

## 4. Kontrolirani kvarovi

```bash
KEEP=1 bash scripts/run_restore_test.sh   # kopije ostaju upaljene
bash scripts/fault.sh inject k1           # pogrešna lozinka servisnog računa
bash scripts/fault.sh test                # simptomi: prijava pada
bash scripts/fault.sh fix k1
bash scripts/fault.sh test                # sve prolazi
# isto za k2 (privatni ključ) i k3 (DNS); k3 nakon ispravka ponovi test kao dokaz
bash scripts/teardown.sh
```

## 5. Završna demonstracija

1. `curl -sk -u josip:… https://10.10.10.14/api/me` – produkcija radi.
2. `bash scripts/run_restore_test.sh` – izolacija, restore, konfiguracija, validacija, dokazi, uklanjanje.
3. Pokaži `reports/<vrijeme>/report.json` i Mailpit produkcije (`http://<IP-hosta>:8025`): nema poruka s oznakom testa.

## Struktura

| Mapa | Sadržaj |
| --- | --- |
| `app/` | aplikacija za narudžbe (FastAPI), systemd i nginx |
| `common/` | zajedničke funkcije, lažni partnerski API |
| `dc01/ db01/ fs01/ app01/ testgw/` | setup skripta svakog sustava |
| `host/` | skripte na Proxmox hostu (01–06), promet |
| `scripts/` | test oporavka, restore pojedinih razina, kvarovi, uklanjanje |
| `reports/` | izvještaji testova (nastaju pri pokretanju) |
| `dokazi/` | snimke zaslona testova od 14. 12. 2026. |
