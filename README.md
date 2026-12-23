# STDE202 DevOps 1 — End-Term Project

Secure, monitored deployment of a minimal Python web application on **WSL2 Ubuntu 24.04** using **Gunicorn + systemd**, **Nginx reverse proxy**, **UFW**, **SSH hardening**, and idempotent automation.

Repository: <https://github.com/Kunj911/stde202-webapp>

| Public endpoint | Purpose | Example response |
|---|---|---|
| <http://localhost/> | Human-readable landing page | HTML status page (`stde202-webapp`, environment, version) |
| <http://localhost/health> | Machine-readable health check | JSON with `status`, `app`, `version`, `environment`, `uptime_seconds`, `started_at`, `timestamp` |

![Landing page through Nginx from Windows 11](docs/evidence/phase2-browser-root.png)

---

## 1. Purpose

This project takes a simple Flask app from source code to a managed, reachable, secured and observable service. It is the STDE202 DevOps 1 end-term project and demonstrates:

- **Server preparation:** dedicated non-login service user, least-privilege directory layout, package installation.
- **Deployment:** Gunicorn running under `systemd` as `appuser`, exposed only through an Nginx reverse proxy on port 80.
- **Security:** SSH key-only authentication, root login disabled, UFW default-deny inbound with only 22/80/443 allowed.
- **Reliability & operations:** deliberate failure drill, health monitoring script with threshold warnings and exit codes, cron schedule, and an idempotent `setup.sh`.
- **Version control:** atomic commits, feature branches merged through GitHub Pull Requests, a deliberate merge conflict resolution, and an annotated `v1.0` tag.

## 2. Architecture Overview

```text
Windows 11 browser / curl.exe
        │  http://localhost  (WSL2 localhost forwarding)
        ▼
┌──────────────────────────── WSL2 Ubuntu 24.04.5 (systemd = PID 1) ─────────────────────────────┐
│ UFW: default deny incoming, allow outgoing; inbound allow only 22/tcp, 80/tcp, 443/tcp         │
│                                                                                                │
│  Nginx :80 (reverse proxy, security headers)                                                   │
│      │  proxy_pass http://127.0.0.1:8000                                                       │
│      ▼                                                                                         │
│  webapp.service → Gunicorn (appuser, 1 worker / 2 threads) → Flask app (/, /health)            │
│      │  logs: /var/log/webapp/access.log, /var/log/webapp/error.log                            │
│      │                                                                                         │
│      ├── cron (*/5 min, as appuser) → /opt/webapp/scripts/health_check.sh                      │
│      │       └── logs to /var/log/webapp/health_check.log, exit 0 OK / 1 WARN / 2 CRIT         │
│      └── env config: /opt/webapp/.env (root:appuser 0640, loaded via systemd EnvironmentFile)  │
│                                                                                                │
│  ssh.socket :22 → sshd (public key only; PasswordAuthentication no; PermitRootLogin no)        │
└────────────────────────────────────────────────────────────────────────────────────────────────┘
```

| Component | Role | Where |
|---|---|---|
| Flask app | Serves `/` (HTML status) and `/health` (JSON status + uptime); reads env vars | `/opt/webapp/app/` from repo `app/` |
| Gunicorn | WSGI server binding loopback only `127.0.0.1:8000` | `/opt/webapp/venv/bin/gunicorn` |
| systemd `webapp.service` | Runs Gunicorn as `appuser`, `Restart=on-failure`, sandboxed; enabled at boot | `/etc/systemd/system/webapp.service` |
| Nginx | Public HTTP listener on `:80`, reverse proxy to `127.0.0.1:8000`, access/error logs, security headers | `/etc/nginx/sites-available/webapp.conf` |
| UFW | Host firewall: deny incoming except 22/80/443 | `/etc/ufw/` |
| OpenSSH | Key-based localhost SSH; socket activated on Ubuntu 24.04 | `ssh.socket`, `00-stde202-hardening.conf` |
| `health_check.sh` + cron | Disk/memory/CPU-load/HTTP monitoring with thresholds and logs | `/opt/webapp/scripts/health_check.sh`, `/etc/cron.d/webapp-healthcheck` |
| `setup.sh` | Reproduces the complete setup from a fresh clone, idempotently | `scripts/setup.sh` |

## 3. Repository Structure

```text
stde202-webapp/
├── .env.example                     # Safe template committed to Git (.env itself is ignored)
├── .gitattributes                   # LF line-ending policy and binary markers
├── .gitignore                       # Secrets, venv, pycache, logs, SSH keys, editor noise
├── README.md
├── app/
│   ├── __init__.py
│   ├── main.py                      # Flask app: / and /health
│   ├── requirements.txt             # Flask==3.0.3, gunicorn==23.0.0
│   └── wsgi.py                      # Gunicorn entry point: app.wsgi:app
├── deploy/
│   ├── nginx/webapp.conf            # Reverse proxy :80 -> 127.0.0.1:8000
│   └── systemd/webapp.service       # Managed Gunicorn service with hardening
├── docs/
│   ├── security.md                  # SSH/UFW/network verification and caveats
│   ├── troubleshooting.md           # Deliberate outage: symptom → root cause → fix → prevention
│   ├── git-conflict-log.md          # Merge conflict markers, resolution and rationale
│   ├── evidence/                    # Captured command outputs and browser screenshots
│   └── report/report.md             # 4–6 page technical report draft
└── scripts/
    ├── health_check.sh              # Disk/memory/CPU/HTTP checks, ISO-8601 logs, exit codes
    └── setup.sh                     # Idempotent one-command server bootstrap
```

## 4. Prerequisites

- **Windows 11** with **WSL2** and an **Ubuntu 24.04** distro (tested: WSL 2.7.3.0, kernel `6.6.114.1-microsoft-standard-WSL2`, Ubuntu 24.04.5 LTS).
- `systemd` active in WSL. `/etc/wsl.conf` must contain:

  ```ini
  [boot]
  systemd=true
  ```

  After changing it, run `wsl --shutdown` from PowerShell and reopen Ubuntu. Check with `ps -p 1 -o comm=` → `systemd`.
- A non-root user with `sudo` (tested as `kunj_mistry`).
- Internet access during setup (`apt` packages and PyPI wheels).
- Ports **22**, **80** and **8000** free inside WSL. If another Windows service already owns port 80, `http://localhost` may not reach WSL; stop that service or choose another port.
- **GitHub account/access** only if you want to push branches and open PRs (not needed for local deployment).

## 5. Exact Setup / Reproduction Steps

### One-command reproduction

```bash
git clone https://github.com/Kunj911/stde202-webapp.git
cd stde202-webapp
sudo ./scripts/setup.sh
```

> If the executable bit was lost (for example after copying from Windows), run `sudo bash scripts/setup.sh`.

`setup.sh` is safe to run repeatedly. On each run it:

1. Verifies root privileges, `systemd` as PID 1, and required repository files.
2. Installs OS packages (`python3`, `python3-venv`, `python3-pip`, `nginx`, `ufw`, `openssh-server`, `git`, `curl`, `dnsutils`, `iproute2`, `procps`, `iputils-ping`, `cron`, `ca-certificates`, `iptables`).
3. Creates the `appuser` group and non-login system user; enforces ownership/modes on `/opt/webapp` and `/var/log/webapp`.
4. Deploys app source to `/opt/webapp/app`, creates `/opt/webapp/venv`, and installs pinned dependencies.
5. Creates `/opt/webapp/.env` from `.env.example` **only if missing** (existing `.env` is preserved); forces mode `0640 root:appuser`.
6. Installs and restarts `webapp.service`, then waits until `http://127.0.0.1:8000/health` actually returns HTTP 200 (not just `systemctl is-active`).
7. Installs the Nginx site, removes the default site symlink, runs `nginx -t`, enables/reloads Nginx.
8. Provisions an SSH key for the invoking login user if `authorized_keys` is empty, writes the SSH hardening drop-in, validates with `sshd -t` and `sshd -T`, and enables `ssh.socket`.
9. Applies the UFW policy; if the default nftables backend fails on WSL2, switches to `iptables-legacy` and retries.
10. Installs `health_check.sh`, creates the log file owner/mode, installs `/etc/cron.d/webapp-healthcheck`, and runs one health check as `appuser`.
11. Verifies `webapp.service`, `nginx.service`, `nginx -t` and `curl -fsS http://localhost/health`.

Captured idempotence run (third consecutive execution, exit 0): [`docs/evidence/phase4-setup-idempotence.txt`](docs/evidence/phase4-setup-idempotence.txt). Scheduled cron execution evidence: [`docs/evidence/phase4-cron-run.txt`](docs/evidence/phase4-cron-run.txt).

> **Remote VM note:** `setup.sh` can disable password SSH login. Before running it on a cloud VM, place your own public key in `~/.ssh/authorized_keys` (or keep a provider console session open). On an empty fresh WSL instance it generates a local key for the invoking user so you are not locked out.

### Verify the deployment

```bash
# Public endpoints via Nginx
curl -i http://localhost/health
curl -i http://localhost/

# Direct upstream (loopback only)
curl -i http://127.0.0.1:8000/health

# Services, config, listeners, firewall
systemctl status webapp.service nginx.service --no-pager
sudo nginx -t
sudo ss -tulpn | grep -E ':(22|80|443|8000)\b'
sudo ufw status verbose

# Monitoring script and logs
sudo -u appuser /opt/webapp/scripts/health_check.sh; echo "exit=$?"
sudo tail -n 20 /var/log/webapp/health_check.log
sudo tail -n 20 /var/log/webapp/access.log
```

### Access from the Windows 11 browser

1. Keep the Ubuntu WSL session running (WSL2 may stop when idle, taking services offline).
2. Open **<http://localhost/>** and **<http://localhost/health>** in Edge/Chrome.
3. From PowerShell, the same check is `curl.exe -sS -D - http://localhost/health` — expected `HTTP/1.1 200 OK` with `Server: nginx` and JSON `"status":"ok"`.
4. If it fails right after boot, wait a couple of seconds for WSL2 localhost forwarding, confirm `curl -fsS http://127.0.0.1:8000/health` works inside WSL, and check that no other Windows process is listening on port 80.

Captured browser screenshots: [`docs/evidence/phase2-browser-root.png`](docs/evidence/phase2-browser-root.png), [`docs/evidence/phase2-browser-health.png`](docs/evidence/phase2-browser-health.png). Windows curl transcript: [`docs/evidence/phase2-windows-access.txt`](docs/evidence/phase2-windows-access.txt).

### Configuration

Runtime settings live in `/opt/webapp/.env` (mode `0640 root:appuser`, Git-ignored), loaded by systemd `EnvironmentFile`:

```dotenv
APP_NAME=stde202-webapp
APP_ENV=production
APP_VERSION=1.0.0
APP_HOST=127.0.0.1
APP_PORT=8000
```

Only [`.env.example`](.env.example) is committed. `APP_HOST`/`APP_PORT` are expanded into the Gunicorn `--bind` argument by systemd. If you change `APP_PORT`, also update `proxy_pass` in [`deploy/nginx/webapp.conf`](deploy/nginx/webapp.conf) and re-run `setup.sh`.

## 6. Monitoring & Security Notes

### Monitoring (`scripts/health_check.sh`)

- **Checks:** disk usage (`df -P /`), memory usage (`MemAvailable` from `/proc/meminfo`), CPU load average per core (`/proc/loadavg` ÷ `nproc`), and `GET http://localhost/health` (must be HTTP 200 and contain `"status":"ok"` and `uptime_seconds`).
- **Thresholds (environment-overridable):**

  | Check | WARN default | CRIT default | Override variables |
  |---|---|---|---|
  | Disk usage on `/` | 80% | 90% | `DISK_PATH`, `DISK_WARN`, `DISK_CRIT` |
  | Memory usage | 80% | 90% | `MEM_WARN`, `MEM_CRIT` |
  | 1-minute load per core | 1.0 | 2.0 | `LOAD_WARN_PER_CORE`, `LOAD_CRIT_PER_CORE` |
  | HTTP health | — | any non-200, connection error, malformed body | `HEALTH_URL`, `HEALTH_TIMEOUT` |

- **Logging:** ISO-8601 UTC timestamps to `/var/log/webapp/health_check.log` (override with `LOG_FILE`); sample:
  `2026-12-23T08:06:22Z [OK] http health http://localhost/health HTTP 200 status=ok time=0.003067s uptime_seconds=13`
- **Exit codes:** `0` = all OK, `1` = at least one WARN threshold, `2` = CRIT threshold or unhealthy HTTP endpoint. The script also exits `2` for invalid threshold values or an unwritable log path.
- **Cron and runbook:** `/etc/cron.d/webapp-healthcheck` schedules the check every 5 minutes as the unprivileged `appuser` and appends structured results to `/var/log/webapp/health_check.log` (cron stdout/stderr are suppressed). The health-monitor test run verified exit codes `0` (OK), `1` (WARN thresholds) and `2` (HTTP failure and disk CRIT); threshold overrides are listed above. See captured evidence in [`docs/evidence/phase4-health-tests.txt`](docs/evidence/phase4-health-tests.txt) and the cron-triggered run at 08:35:01Z in [`docs/evidence/phase4-cron-run.txt`](docs/evidence/phase4-cron-run.txt).

### Security (details in [`docs/security.md`](docs/security.md))

- **Least privilege:** `appuser` has `/usr/sbin/nologin`; `/opt/webapp` code/config are root-owned (`0750`/`0640`, group `appuser`); only `/var/log/webapp` is writable by the service user.
- **systemd sandbox:** `NoNewPrivileges`, `PrivateTmp`, `ProtectSystem=strict`, `ProtectHome`, `ReadWritePaths=/var/log/webapp`, kernel/control-group protections, empty capability set.
- **SSH:** Ed25519 key login only (`PasswordAuthentication no`, `KbdInteractiveAuthentication no`, `PubkeyAuthentication yes`, `PermitRootLogin no`), validated with `sshd -t` / `sshd -T` and tested with positive key login plus negative password/root login.
- **UFW:** default deny incoming; only 22/tcp, 80/tcp, 443/tcp allowed; includes WSL2 `iptables-legacy` fallback.
- **Network exposure:** Gunicorn listens only on `127.0.0.1:8000`; only Nginx listens on `0.0.0.0:80`. Nginx adds `X-Content-Type-Options`, `X-Frame-Options`, `Referrer-Policy`, and hides its version.
- **WSL2 caveats:** UFW protects the WSL virtual interface only; SSH/HTTP are not exposed to the LAN without extra Windows portproxy/firewall configuration. No TLS certificate is configured yet (443 is allowed for future HTTPS); keep the Ubuntu session running for Windows browser access.

## 7. Git Workflow Summary

- **Main branch:** `main` contains only reviewed/merged work; initial scaffold was committed directly, all later features landed through PRs.
- **Atomic commits with Conventional Commit messages** (`chore`, `feat`, `fix`, `docs`, `test`): repository baseline and app scaffold; systemd unit; Nginx proxy; security/incident docs; README; monitoring; setup automation; final report.
- **Feature branches merged via GitHub Pull Requests:**
  - [#1](https://github.com/Kunj911/stde202-webapp/pull/1) `feature/nginx-reverse-proxy` — systemd unit + Nginx reverse proxy (merge `322a0e5`)
  - [#2](https://github.com/Kunj911/stde202-webapp/pull/2) `feature/security-hardening` — evidence, SSH/UFW/network docs and incident drill (merge `d9ba00e`)
  - [#3](https://github.com/Kunj911/stde202-webapp/pull/3) `docs/readme-architecture` — full README and transcript encoding normalization (merge `b915e30`)
  - [#4](https://github.com/Kunj911/stde202-webapp/pull/4) `docs/monitoring-runbook` — monitoring cron/runbook notes (merge `8b3cf53`)
  - [#5](https://github.com/Kunj911/stde202-webapp/pull/5) `feature/health-monitor` — health check script, exit-code tests and README conflict resolution (merge `ba34f3f`)
  - [#6](https://github.com/Kunj911/stde202-webapp/pull/6) `feature/setup-automation` — idempotent `setup.sh`, idempotence and cron evidence (merge `f4ba997`)
  - [#7](https://github.com/Kunj911/stde202-webapp/pull/7) `docs/final-report` — final report, Git conflict log and final verification evidence
- **Deliberate merge conflict:** `docs/monitoring-runbook` (PR #4) and `feature/health-monitor` both rewrote the same README cron bullet. Merging `main` into `feature/health-monitor` produced a real content conflict (`UU README.md`, `<<<<<<< HEAD` / `=======` / `>>>>>>> main`); it was resolved by combining the runbook wording with the exit-code test evidence and committed as `dce6d2e`. Markers, commands, and rationale are recorded in [`docs/git-conflict-log.md`](docs/git-conflict-log.md) and [`docs/evidence/phase5-git-conflict.txt`](docs/evidence/phase5-git-conflict.txt).
- **Release:** annotated tag `v1.0` (`git tag -a v1.0 -m "STDE202 DevOps 1 v1.0: secure, monitored webapp deployment"`) created on `main` after all PRs merged and verification passed, then pushed to `origin`.
- **Report:** the 4–6 page report draft is in [`docs/report/report.md`](docs/report/report.md).
- **Hygiene:** `.env`, `venv/`, `__pycache__/`, `*.log`, SSH keys and certificates are ignored; only `.env.example` is committed. See evidence in [`docs/evidence/phase0-git.txt`](docs/evidence/phase0-git.txt) and the repository history.
