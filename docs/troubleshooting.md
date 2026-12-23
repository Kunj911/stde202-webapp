<div align="center">

# Troubleshooting Write-Up: Deliberate Webapp Outage

**Incident drill · HTTP 502 Bad Gateway · upstream Gunicorn stopped · recovered and verified**

[![Incident](https://img.shields.io/badge/incident-STDE202--DRILL--01-D22128?logo=github&logoColor=white)](#)
[![Symptom](https://img.shields.io/badge/symptom-HTTP%20502%20Bad%20Gateway-orange)](#)
[![Status](https://img.shields.io/badge/status-recovered%20%C2%B7%20verified-2ea44f)](#)
[![Readiness](https://img.shields.io/badge/readiness-poll%20%2Fhealth-0b5cad?logo=linux&logoColor=white)](#)

[README](../README.md) · [Security](security.md) · [Git Conflict Log](git-conflict-log.md) · [Report](report/report.md) · [Raw transcript](evidence/phase3-incident.txt)

</div>

---

| Field | Value |
|---|---|
| **Incident ID** | `STDE202-DRILL-01` |
| **Date (UTC)** | 2026-12-23T07:58:48Z (13:28:48 IST) |
| **Scope** | Local WSL2 Ubuntu 24.04.5 deployment (`webapp.service` → Nginx → public `:80`) |
| **Severity** | Simulated total application outage — public `/health` returned HTTP 502 |
| **Fault injected** | `sudo systemctl stop webapp.service` while Nginx, UFW and SSH stayed running |
| **Outcome** | Recovered in ~1–2 s; direct and public health returned HTTP 200; readiness race found and fixed in tooling |
| **Raw transcript** | [`docs/evidence/phase3-incident.txt`](evidence/phase3-incident.txt) |

> [!IMPORTANT]
> **Symptom:** public `/health` returned **502 Bad Gateway** from Nginx. **Root cause:** `webapp.service` was cleanly stopped, so nothing listened on upstream `127.0.0.1:8000` (`ECONNREFUSED`). **Fix:** `systemctl start webapp.service` **plus polling `/health` for HTTP readiness** — `systemctl is-active` alone returned success before Gunicorn bound the port. **Prevention:** cron-based health checks with CRIT exit code, Nginx error-log triage and this runbook.

---

## 1. Symptom

`GET http://localhost/health` through Nginx changed from `200 OK` to:

```http
HTTP/1.1 502 Bad Gateway
Server: nginx
Content-Type: text/html
Content-Length: 150
```

Nginx itself was alive and listening; the failure was behind the reverse proxy. The 502 response body is Nginx's generated Bad Gateway page (`<h1>502 Bad Gateway</h1>`).

## 2. Root cause

`webapp.service` (Gunicorn) was **inactive (dead)** after the deliberate stop, so nothing was listening on upstream `127.0.0.1:8000`. Nginx accepted the client connection on port 80, attempted to connect to its configured upstream, received TCP `ECONNREFUSED`, and correctly returned **502 Bad Gateway**.

> [!NOTE]
> The shutdown was a clean systemd stop (`status=0/SUCCESS`, Gunicorn log: `Handling signal: quit` / `Shutting down: Master`), not an application crash. `Restart=on-failure` therefore did not restart the service; that is expected behaviour for an operator-initiated stop.

## 3. Diagnostic sequence (symptom → probable layer → evidence)

The troubleshooting approach walks from the outside in: public HTTP → reverse proxy config/logs → upstream socket → process/service state → host firewall.

```mermaid
%% Outside-in 502 Bad Gateway triage decision tree
flowchart TD
    S["Symptom: GET http://localhost/health -> 502 Bad Gateway"] --> U{"curl http://127.0.0.1:8000/health"}
    U -->|"200 OK"| N["Inspect Nginx proxy_pass & nginx -t"]
    U -->|"Exit 7 (ECONNREFUSED)"| SS["Check listeners: ss -tulpn | grep 8000"]
    SS -->|"No :8000 listener"| SVC["systemctl status webapp.service & journalctl"]
    SVC -->|"Clean stop (status=0/SUCCESS)"| START["systemctl start webapp.service"]
    SVC -->|"Crash / non-zero exit"| LOG["Inspect /var/log/webapp/error.log"]
    START --> POLL["Poll /health until HTTP 200 (avoid Type=simple race)"]
    POLL --> OK["Recovered: 200 OK on :8000 and :80"]
```

| Step | Diagnostic command | Actual observation | Conclusion |
|---|---|---|---|
| 1 | `curl -sS -i http://localhost/health` | `502 Bad Gateway` from `Server: nginx` | Nginx is up; upstream or proxying is failing |
| 2 | `curl -sS -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8000/health` | `curl: (7) Failed to connect to 127.0.0.1 port 8000 ... Couldn't connect to server` (`http_code=000`, exit 7) | Upstream is not accepting connections |
| 3 | `ss -tulpn \| grep -E ':(80\|8000)\b'` | Only Nginx on `0.0.0.0:80` / `[::]:80`; **no listener on 8000** | Confirms the app process/socket is absent |
| 4 | `systemctl status webapp.service --no-pager` | `Active: inactive (dead) since ... 13:28:48 IST`; `Main PID ... code=exited, status=0/SUCCESS`; `Loaded: ... enabled` | Unit is enabled but stopped cleanly |
| 5 | `journalctl -u webapp.service -n 12 --no-pager` | `Stopping webapp.service...`, `Deactivated successfully`, `Stopped ...` | Process was stopped, no crash trace |
| 6 | `sudo nginx -t` | `syntax is ok`, `test is successful` | Rules out a broken Nginx configuration |
| 7 | `sudo tail -n 8 /var/log/nginx/webapp_error.log` | `connect() failed (111: Connection refused) while connecting to upstream ... upstream: "http://127.0.0.1:8000/health"` | Nginx error log pinpoints refused connection to upstream |
| 8 | `sudo tail -n 8 /var/log/webapp/error.log` | Gunicorn log ends with `Handling signal: quit`, `Worker exiting`, `Shutting down: Master` | Matches a clean SIGQUIT shutdown, not an exception |
| 9 | `sudo ufw status verbose` | `Status: active`; default `deny (incoming)`, `allow (outgoing)`; `80/tcp ALLOW IN Anywhere`, `22/tcp`, `443/tcp`; Nginx is still reachable on 80 | Firewall is not blocking HTTP |

Key evidence excerpts:

```text
# systemctl status webapp.service --no-pager
Active: inactive (dead) since Wed 2026-12-23 13:28:48 IST; 96ms ago
Process: 231 ExecStart=... gunicorn ... (code=exited, status=0/SUCCESS)

# /var/log/nginx/webapp_error.log
2026/12/23 13:28:48 [error] 247#247: *1 connect() failed (111: Connection refused)
while connecting to upstream, client: ::1, server: localhost, request: "GET /health HTTP/1.1",
upstream: "http://127.0.0.1:8000/health", host: "localhost"

# /var/log/webapp/error.log
[2026-12-23 13:28:45 +0530] [231] [INFO] Starting gunicorn 23.0.0
[2026-12-23 13:28:45 +0530] [231] [INFO] Listening at: http://127.0.0.1:8000 (231)
[2026-12-23 13:28:47 +0530] [231] [INFO] Handling signal: quit
[2026-12-23 13:28:47 +0530] [231] [INFO] Shutting down: Master
```

## 4. Resolution

```bash
sudo systemctl start webapp.service
```

> [!WARNING]
> **Readiness race (important nuance):** because the unit is `Type=simple`, systemd reports `active (running)` as soon as the Gunicorn master process is forked — **before** Gunicorn has finished binding TCP port 8000. In the first scripted recovery attempt (07:58:09 UTC), an immediate `curl` after `is-active` returned `active` still received `502`/connection refused. The fix is to poll the real health endpoint until it returns HTTP 200.

```bash
for i in $(seq 1 30); do
  curl -fsS --max-time 2 http://127.0.0.1:8000/health >/dev/null && break
  sleep 1
done
```

Recovery evidence from the rerun at 07:58:48 UTC:

```text
webapp.service: active (HTTP readiness confirmed after 2s)
upstream direct:
http_code=200
public via Nginx:
HTTP/1.1 200 OK
Server: nginx
Content-Type: application/json
...
{"app":"stde202-webapp","environment":"production","started_at":"2026-12-23T07:58:48.850080+00:00","status":"ok",...,"uptime_seconds":0,"version":"1.0.0"}

tcp LISTEN 0 2048 127.0.0.1:8000 ... users:(("gunicorn",pid=491,...),("gunicorn",pid=486,...))
tcp LISTEN 0 511 0.0.0.0:80 ... users:(("nginx",...))
```

Outcome: direct upstream health **200**, public health through Nginx **200**, listeners restored on `127.0.0.1:8000` and `0.0.0.0:80`. This readiness polling pattern is what `scripts/setup.sh` now uses in its deployment verification.

## 5. Prevention and detection

| Layer | Control already in place | Improvement / follow-up |
|---|---|---|
| Process supervision | `Restart=on-failure`, `RestartSec=3`; unit is `enabled` at boot | Add an alert when `systemctl is-active` changes; deliberate stops remain manual by design |
| Health monitoring | `scripts/health_check.sh` validates `http://localhost/health` returns HTTP 200 with `"status":"ok"`; non-200 or connection failure logs `CRIT` and exits `2` | Install `/etc/cron.d/webapp-healthcheck` every 5 minutes (done by `setup.sh`); forward CRIT logs to email/Slack/pager |
| Reverse proxy | Nginx error log records upstream refused connections | Add log-based alert on `connect() failed ... upstream`; serve a maintenance page if desired |
| Firewall | UFW default-deny inbound; only 22/80/443 allowed | Not the cause here; keep rule set minimal |
| Operator runbook | This symptom → diagnostic sequence → recovery checklist | Use `systemctl start` + readiness polling instead of assuming `is-active` means HTTP is ready |
| Load/scale | Single Gunicorn worker (1 worker, 2 threads) for deterministic uptime reporting | Multi-worker scaling requires a shared uptime store and Nginx upstream health checks |

## 6. Timeline (UTC)

| Time (UTC) | Event |
|---|---|
| 07:58:48 | `systemctl stop webapp.service` executed as the deliberate fault |
| 07:58:48 | `curl -i http://localhost/health` observed `502 Bad Gateway` |
| 07:58:48 | Triage: direct upstream refused (exit 7); no `:8000` in `ss`; unit `inactive (dead)`; `nginx -t` passed; Nginx log showed `connect() failed (111: Connection refused)`; app log showed clean SIGQUIT shutdown; UFW active with port 80 allowed |
| 07:58:48 | `systemctl start webapp.service` executed |
| 07:58:49 | Readiness confirmed after ~2 seconds; direct and public health returned `200 OK` with JSON `status: ok` |
| 07:58:49 | Verification complete; listeners on `:8000` and `:80` restored |

> [!NOTE]
> The first live run at 07:58:09 UTC exposed the readiness race described in section 4; the recovery procedure was amended to poll `/health` before the clean rerun recorded in `docs/evidence/phase3-incident.txt`.

## 7. Quick recovery checklist

- [ ] Confirm the symptom from the public endpoint: `curl -i http://localhost/health`
- [ ] Test the upstream directly: `curl -i http://127.0.0.1:8000/health` (exit 7 = refused)
- [ ] Check listeners: `sudo ss -tulpn | grep -E ':(80|8000)\b'`
- [ ] Check service state and clean/stop vs crash: `systemctl status webapp.service` and `journalctl -u webapp.service -n 20 --no-pager`
- [ ] Validate proxy config and logs: `sudo nginx -t`, `/var/log/nginx/webapp_error.log`
- [ ] Check host firewall: `sudo ufw status verbose`
- [ ] Start the service and **poll `/health` until HTTP 200** — do not rely on `is-active` alone
- [ ] Confirm both direct upstream and public Nginx health return `200 OK`

---

<div align="center">
<sub>STDE202 DevOps 1 · Incident drill STDE202-DRILL-01 · <a href="../README.md">Back to README</a></sub>
</div>
