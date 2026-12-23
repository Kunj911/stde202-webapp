<div align="center">

<h1>STDE202 DevOps 1 — End-Term Project Report</h1>

<p><strong>Student:</strong> Kunj Mistry &nbsp;·&nbsp; <strong>Date:</strong> 23 December 2026<br>
<strong>Repository:</strong> <a href="https://github.com/Kunj911/stde202-webapp">github.com/Kunj911/stde202-webapp</a><br>
<strong>Releases:</strong> annotated tags <code>v1.0</code> (delivery) &nbsp;·&nbsp; <code>v1.1</code> (docs polish)</p>

<p>
<a href="#"><img src="https://img.shields.io/badge/Ubuntu-24.04.5%20LTS-E95420?logo=ubuntu&amp;logoColor=white" alt="Ubuntu 24.04.5 LTS"></a>
<a href="#"><img src="https://img.shields.io/badge/WSL2-systemd%20enabled-0078D4?logo=windows&amp;logoColor=white" alt="WSL2 systemd enabled"></a>
<a href="#"><img src="https://img.shields.io/badge/report-6%20pages%20%C2%B7%20PDF-0b5cad" alt="Report 6 pages PDF"></a>
<a href="https://github.com/Kunj911/stde202-webapp/tree/v1.1"><img src="https://img.shields.io/badge/release-v1.1-2ea44f" alt="Release v1.1"></a>
</p>

</div>

---

## 1. Executive Summary

This project delivers a minimal Python Flask web application as a managed, secured, monitored and reproducible service on **WSL2 Ubuntu 24.04.5 LTS** (WSL 2.7.3.0, kernel `6.6.114.1-microsoft-standard-WSL2`, 12 CPUs, 7.6 GiB RAM). The app exposes a landing page at `/` and a JSON health endpoint at `/health`. Gunicorn serves the app on loopback `127.0.0.1:8000` under a hardened `systemd` unit; Nginx is the only public listener on port 80 and reverse-proxies requests to Gunicorn. OpenSSH is restricted to key-only authentication with root login disabled, and UFW defaults to denying inbound traffic while allowing only TCP 22, 80 and 443.

Operations concerns are automated: `scripts/health_check.sh` checks disk, memory, CPU load and the public health endpoint, logs ISO-8601 UTC records and returns exit codes `0` (OK), `1` (WARN) or `2` (CRIT); cron runs it every five minutes as the unprivileged `appuser`; `scripts/setup.sh` reproduces the whole deployment idempotently. A deliberate outage drill (`systemctl stop webapp.service`) produced a real HTTP 502, was diagnosed from the outside in, fixed and documented, including a subtle systemd `Type=simple` readiness race.

All work is tracked on GitHub: atomic commits on feature branches merged through eight pull requests, one deliberate and resolved README merge conflict, and annotated `v1.0` (delivery) and `v1.1` (docs polish) tags. The service was verified from both WSL and the Windows 11 browser at `http://localhost/`.

## 2. Architecture

```mermaid
%% System architecture on WSL2 Ubuntu 24.04.5
flowchart TB
    subgraph WIN["Windows 11"]
        B["Edge browser / curl.exe"]
    end
    subgraph WSL["WSL2 Ubuntu 24.04.5 · systemd PID 1 · UFW inbound allow 22/80/443"]
        N["Nginx :80<br/>reverse proxy + security headers"]
        G["Gunicorn 127.0.0.1:8000<br/>appuser · 1 worker / 2 threads"]
        F["Flask app<br/>GET / and GET /health"]
        C["cron every 5 min<br/>as appuser"] --> H["/opt/webapp/scripts/health_check.sh"]
        H -->|"GET http://localhost/health"| N
        H --> L["/var/log/webapp/health_check.log"]
        S["ssh.socket :22<br/>sshd · key-only"]
        E["/opt/webapp/.env<br/>root:appuser 0640"]
    end
    B -->|"http://localhost via WSL2 forwarding"| N
    N -->|"proxy_pass http://127.0.0.1:8000"| G
    G --> F
    E -.->|"EnvironmentFile"| G
```

| Component | Responsibility | Evidence |
|---|---|---|
| Flask app (`app/main.py`, `app/wsgi.py`) | `/` HTML status page; `/health` JSON with `status`, `app`, `version`, `environment`, `uptime_seconds`, `started_at`, `timestamp` | `app/` in repo; HTTP responses below |
| Gunicorn 23.0.0 + Flask 3.0.3 | WSGI runtime in `/opt/webapp/venv`; binds loopback only `127.0.0.1:8000` | `ss -tulpn`: Gunicorn on `127.0.0.1:8000` ([phase3-network.txt](../evidence/phase3-network.txt)) |
| `webapp.service` | Runs as `appuser`; `Restart=on-failure`; sandbox flags (`NoNewPrivileges`, `PrivateTmp`, `ProtectSystem=strict`, `ReadWritePaths=/var/log/webapp`, empty capability set) | Deployed from `deploy/systemd/webapp.service` |
| Nginx 1.24.0 | Public listener `:80` (IPv4 + IPv6), `default_server`, `proxy_pass http://127.0.0.1:8000`, security headers, access/error logs | `deploy/nginx/webapp.conf`; `nginx -t` OK |
| UFW 0.36.2 | Default deny incoming / allow outgoing; only 22, 80, 443 allowed; `iptables-legacy` fallback for WSL2 | [phase3-ufw.txt](../evidence/phase3-ufw.txt) |
| OpenSSH 9.6p1 | Socket-activated `ssh.socket`; drop-in `00-stde202-hardening.conf`; key-only login | [phase3-ssh.txt](../evidence/phase3-ssh.txt) |
| Monitoring | `health_check.sh` + `/etc/cron.d/webapp-healthcheck` every 5 minutes as `appuser` | [phase4-cron-run.txt](../evidence/phase4-cron-run.txt) |
| Automation | `scripts/setup.sh` reproduces the full state including firewall, SSH, Nginx and cron | [phase4-setup-idempotence.txt](../evidence/phase4-setup-idempotence.txt) |

**Least-privilege layout (verified in [phase1-server.txt](../evidence/phase1-server.txt)):** `appuser` is a system account (`uid 999`, shell `/usr/sbin/nologin`). `/opt/webapp`, `/opt/webapp/app`, `/opt/webapp/scripts` and the venv are `root:appuser 0750`; source and `.env` are `root:appuser 0640`. Only `/var/log/webapp` is owned `appuser:appuser 0750`. Checks confirmed `appuser` cannot write `/opt/webapp` but can write `/var/log/webapp`.

## 3. Setup, Deployment and Verified Outputs

### 3.1 One-command reproduction

```bash
git clone https://github.com/Kunj911/stde202-webapp.git
cd stde202-webapp
sudo ./scripts/setup.sh
```

`setup.sh` (`set -Eeuo pipefail`, root check, `systemd` PID-1 check, ERR trap) is **idempotent**. It installs packages; creates `appuser` and directory modes; copies app files; builds/reuses the venv and installs pinned requirements; creates `.env` from `.env.example` only if absent; installs/restarts `webapp.service` and polls `/health` for HTTP readiness; configures the Nginx site, validates `nginx -t` and reloads; provisions an SSH key only when `authorized_keys` is empty, writes the hardening drop-in and validates with `sshd -t`/`sshd -T`; applies UFW with an `iptables-legacy` fallback; installs the health script and cron job; runs one health check; and performs a final endpoint check.

The script was executed three times on the same host. The third run ([phase4-setup-idempotence.txt](../evidence/phase4-setup-idempotence.txt)) completed in about 13 seconds with `setup_exit=0`, preserved the existing `.env`, and reported:

```text
[setup 2026-12-23T08:32:38Z] service user appuser and group appuser already exist
[setup 2026-12-23T08:32:39Z] preserving existing /opt/webapp/.env
[setup 2026-12-23T08:32:41Z] webapp.service is active and responding on http://127.0.0.1:8000/health
nginx: configuration file /etc/nginx/nginx.conf test is successful
[setup 2026-12-23T08:32:42Z] SSH hardened for kunj_mistry: key login only, password and root login disabled
[setup 2026-12-23T08:32:46Z] UFW active; allowed inbound: 22/tcp 80/tcp 443/tcp
[setup 2026-12-23T08:32:46Z] initial health_check.sh returned OK (exit 0)
[setup 2026-12-23T08:32:47Z] setup complete (idempotent): webapp=active nginx=active ufw=active cron=active health_log=/var/log/webapp/health_check.log
```

### 3.2 Deployed service checks

| Check | Command | Verified result |
|---|---|---|
| Public health via Nginx | `curl -i http://localhost/health` | `HTTP/1.1 200 OK`, `Server: nginx`, JSON `status: ok` |
| Public landing page | `curl -I http://localhost/` | `HTTP/1.1 200 OK`, `Content-Type: text/html; charset=utf-8` |
| Direct upstream (loopback) | `curl -i http://127.0.0.1:8000/health` | `HTTP/1.1 200 OK`, `Server: gunicorn` |
| Listening sockets | `sudo ss -tulpn` | Nginx `0.0.0.0:80`/`[::]:80`; Gunicorn `127.0.0.1:8000`; SSH socket `:22` |
| Service state | `systemctl is-active webapp nginx cron ssh.socket` | `active` for all |
| Nginx config | `sudo nginx -t` | `syntax is ok`, `test is successful` |
| Windows access | `curl.exe -D - http://localhost/health` (PowerShell) | `HTTP/1.1 200 OK`, `Server: nginx` ([phase2-windows-access.txt](../evidence/phase2-windows-access.txt)) |

Representative response (2026-12-23T08:32:47Z):

```http
HTTP/1.1 200 OK
Server: nginx
Content-Type: application/json
Content-Length: 198
X-Content-Type-Options: nosniff
X-Frame-Options: DENY
Referrer-Policy: no-referrer

{"app":"stde202-webapp","environment":"production","started_at":"2026-12-23T08:32:40.362947+00:00","status":"ok","timestamp":"2026-12-23T08:32:47.311657+00:00","uptime_seconds":6,"version":"1.0.0"}
```

![Landing page rendered in Microsoft Edge from Windows 11 via http://localhost/](../evidence/phase2-browser-root.png)

*Figure 1: Landing page through Nginx, captured from Edge on Windows 11 at `http://localhost/` ([PNG](../evidence/phase2-browser-root.png)). The health endpoint screenshot is [phase2-browser-health.png](../evidence/phase2-browser-health.png).*

## 4. HTTP Request Lifecycle Mapped to Network Layers

When a user opens `http://localhost/health` in Edge on Windows, the request crosses the Windows host, WSL2's virtual network and localhost relay, the UFW host firewall, Nginx, and a second loopback TCP connection to Gunicorn/Flask.

```mermaid
%% HTTP request lifecycle across network and proxy layers
sequenceDiagram
    autonumber
    participant Win as Windows Edge / curl.exe
    participant WSL as WSL2 Relay & UFW
    participant Nginx as Nginx (:80)
    participant Gun as Gunicorn (127.0.0.1:8000)
    participant App as Flask (/health)

    Win->>WSL: DNS localhost -> WSL2 relay (TCP :80)
    WSL->>Nginx: UFW allows 80/tcp inbound
    Nginx->>Gun: Loopback TCP proxy_pass + X-Forwarded-*
    Gun->>App: WSGI request
    App-->>Gun: 200 OK JSON (status, uptime_seconds)
    Gun-->>Nginx: HTTP/1.1 200 OK
    Nginx-->>Win: 200 OK + security headers
```

Mapping that path to network layers:

| Layer (TCP/IP / OSI) | What happens on this request | Evidence / configuration |
|---|---|---|
| Application — HTTP (L7) | Browser/curl creates `GET /health HTTP/1.1` with `Host: localhost`. Nginx receives it, matches the `default_server` on port 80, adds forwarding headers (`Host`, `X-Real-IP`, `X-Forwarded-For`, `X-Forwarded-Proto`), sends `proxy_pass http://127.0.0.1:8000`, then returns Gunicorn's JSON with added security headers. Flask routes `/health` and returns HTTP 200 JSON containing uptime. | `deploy/nginx/webapp.conf`, `app/main.py`, curl output above |
| Application — DNS / name resolution (L7 support) | `localhost` must resolve before any socket is opened. WSL `/etc/hosts` resolves `localhost` to loopback; `dig localhost A` → `127.0.0.1`; `getent hosts localhost` → `::1 localhost`. On Windows, the browser's `localhost` is intercepted by WSL2's localhost forwarding, which relays to the running distro. | [phase3-network.txt](../evidence/phase3-network.txt) (DNS section) |
| Transport — TCP (L4) | Two separate TCP connections: (1) Windows→Nginx listener on port 80 (reached via WSL2 forwarding); (2) Nginx→Gunicorn on `127.0.0.1:8000`. Port 8000 is never exposed beyond loopback. If Gunicorn is down, the second connection fails with `ECONNREFUSED` and Nginx maps that to HTTP 502. | `ss -tulpn`; incident Nginx error log `connect() failed (111: Connection refused)` |
| Network — IP (L3) | WSL2 uses a virtual Ethernet network: `eth0 172.23.26.143/20`, default gateway `172.23.16.1`. Windows-to-WSL localhost forwarding delivers traffic to the distro; inside WSL, the Nginx→Gunicorn hop is loopback `127.0.0.1`. `ping 127.0.0.1` and `ping 1.1.1.1` both showed 0% loss (2/2). External DNS via `10.255.255.254` and `dig example.com` resolved successfully, confirming general network reachability. | [phase3-network.txt](../evidence/phase3-network.txt) (addressing, ping, DNS) |
| Data link — Ethernet / loopback (L2) | Inside WSL, loopback frames carry `127.0.0.1:8000` traffic; `eth0` carries external traffic. UFW hooks into netfilter (`iptables`/`nf_tables`) at this boundary and filters inbound packets against the allow-list 22/80/443 before Nginx sees them. On the Windows side, WSL2's virtual switch and localhost relay sit below the browser. | `ufw status verbose`; `iptables -S ufw-user-input`; `ip -brief address` |
| Physical / virtual NIC (L1) | The Windows NIC and Hyper-V virtual switch carry packets externally; loopback never leaves the host. Not separately configured in this project beyond WSL2 defaults. | `ip route`; WSL2 environment |

**No TLS:** port 443 is permitted in UFW for future HTTPS, but Nginx currently serves plaintext HTTP on port 80 only; there is no certificate or TLS handshake in this flow. Adding TLS would insert a TLS termination step at Nginx (L6/L7) and a 301 redirect from 80 to 443.

**Useful failure semantics:** a 502 from Nginx means the proxy is up but the upstream TCP connection failed; exit code 7 from `curl` to port 8000 means connection refused; `systemctl is-active` only reports process state, not HTTP readiness (see Section 5.3).

## 5. Security, Firewall and Failure Troubleshooting

### 5.1 SSH hardening and access control

An Ed25519 key pair was generated for `kunj_mistry`; `~/.ssh` is `0700`, private key and `authorized_keys` are `0600`. A drop-in `/etc/ssh/sshd_config.d/00-stde202-hardening.conf` is parsed first (Ubuntu's `sshd_config` includes `sshd_config.d/*.conf`; OpenSSH keeps the first value per keyword) and sets:

```text
PubkeyAuthentication yes
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
PermitEmptyPasswords no
MaxAuthTries 3
LoginGraceTime 20
X11Forwarding no
AllowAgentForwarding no
```

`sshd -t` passed and `sshd -T` confirmed the effective values above. Tests ([phase3-ssh.txt](../evidence/phase3-ssh.txt)): key login to `127.0.0.1` printed `SSH_KEY_LOGIN_OK` and `kunj_mistry`; password-only login was refused with `Permission denied (publickey).`; root login was refused with the same message; `localhost` key login also succeeded. Ubuntu 24.04 uses `ssh.socket` activation, and `/run/sshd` had to exist for `sshd -t`/`sshd -T` — handled in `setup.sh`.

### 5.2 UFW firewall

UFW is active with default **deny incoming**, **allow outgoing**, and allow rules only for `22/tcp`, `80/tcp`, `443/tcp` (IPv4 and IPv6). The effective `ufw-user-input` chain ([phase3-ufw.txt](../evidence/phase3-ufw.txt)):

```text
-A ufw-user-input -p tcp -m tcp --dport 22 -j ACCEPT
-A ufw-user-input -p tcp -m tcp --dport 80 -j ACCEPT
-A ufw-user-input -p tcp -m tcp --dport 443 -j ACCEPT
```

On this WSL build UFW worked with the default `iptables v1.8.10 (nf_tables)` backend. Some WSL2 installations fail at `ufw enable` due to nftables compatibility, so `setup.sh` detects failure and switches alternatives to `iptables-legacy`, then reapplies the policy. UFW protects the WSL interface; it is not Windows Defender Firewall. Because WSL2 NATs the distro and only relays Windows `localhost`, ports are not exposed to the LAN without additional Windows configuration.

### 5.3 Deliberate failure drill: HTTP 502 Bad Gateway

**Fault injected:** `sudo systemctl stop webapp.service` at `2026-12-23T07:58:48Z` while Nginx, UFW and SSH remained running. Full write-up: [troubleshooting.md](../troubleshooting.md); raw transcript: [phase3-incident.txt](../evidence/phase3-incident.txt).

| Stage | Observation |
|---|---|
| Symptom | `curl -i http://localhost/health` returned `HTTP/1.1 502 Bad Gateway` from `Server: nginx` |
| Triage | Direct `127.0.0.1:8000` curl failed with exit 7 (`Couldn't connect to server`, `http_code=000`); `ss` showed Nginx on `:80` but no listener on `:8000`; `systemctl status webapp.service` showed `inactive (dead)` with `status=0/SUCCESS`; `journalctl` and `/var/log/webapp/error.log` showed a clean `Handling signal: quit` / `Shutting down: Master`; `nginx -t` was successful; `/var/log/nginx/webapp_error.log` showed `connect() failed (111: Connection refused) while connecting to upstream ... upstream: "http://127.0.0.1:8000/health"`; UFW was active and still allowed 80/tcp |
| Root cause | No process was listening on upstream `127.0.0.1:8000` because the app unit had been stopped. Nginx was healthy and correctly translated upstream connection refusal into 502. Since this was a clean stop (exit status 0), `Restart=on-failure` correctly did not restart it |
| Fix and recovery | `systemctl start webapp.service`, then poll `http://127.0.0.1:8000/health` until HTTP 200. Recovery completed at `07:58:49Z`; direct upstream and public Nginx health both returned HTTP 200 JSON and listeners on `8000`/`80` were restored |
| Readiness race found | Immediately after starting, systemd reported `active (running)` but Gunicorn had not yet bound port 8000, so an instant curl still received 502. `setup.sh` therefore polls the real health endpoint up to 30 s instead of trusting `is-active` |
| Prevention | Health check script detects non-200/connection failure and exits 2; cron records it every 5 minutes; Nginx error log captures upstream refused connections; runbook documents the symptom→diagnosis→fix sequence. Future improvements: alert delivery (email/Slack/pager) and monitoring of service state changes |

## 6. Automation and Monitoring

`scripts/health_check.sh` (`set -euo pipefail`) performs four checks and appends ISO-8601 UTC records to `/var/log/webapp/health_check.log`:

| Check | Default WARN | Default CRIT | Override variables |
|---|---|---|---|
| Disk usage on `/` (`df -P`) | 80% | 90% | `DISK_PATH`, `DISK_WARN`, `DISK_CRIT` |
| Memory usage from `/proc/meminfo` (`MemTotal` vs `MemAvailable`) | 80% | 90% | `MEM_WARN`, `MEM_CRIT` |
| 1-minute load average per core (`/proc/loadavg` ÷ `nproc`) | 1.0 | 2.0 | `LOAD_WARN_PER_CORE`, `LOAD_CRIT_PER_CORE` |
| HTTP `GET http://localhost/health` | — | non-200, connection error, body without `"status":"ok"` | `HEALTH_URL`, `HEALTH_TIMEOUT` |

Exit codes: **0 = OK**, **1 = at least one WARN**, **2 = CRIT/threshold or unhealthy endpoint**; invalid threshold values or an unwritable log path also exit 2. The script validates numeric configuration, computes overall severity with CRIT precedence, and logs a final `overall=` line.

Test evidence ([phase4-health-tests.txt](../evidence/phase4-health-tests.txt)):

| Test case | Configuration | Exit | Result |
|---|---|---|---|
| OK | Default thresholds | `0` | PASS |
| WARN | `DISK_WARN=0 DISK_CRIT=101 MEM_WARN=0 MEM_CRIT=101 LOAD_WARN_PER_CORE=0 LOAD_CRIT_PER_CORE=100` | `1` | PASS, all three WARN lines logged |
| CRIT HTTP | `HEALTH_URL=http://localhost/not-a-real-endpoint` (returns 404) | `2` | PASS, HTTP failure logged CRIT |
| CRIT disk | `DISK_WARN=0 DISK_CRIT=1` | `2` | PASS, `overall=CRIT` |

Sample OK log from the normal scheduled run at 08:35:01Z, executed by cron as `appuser` ([phase4-cron-run.txt](../evidence/phase4-cron-run.txt)):

```text
2026-12-23T08:35:01Z [INFO] health check started host=GTBOOK user=appuser url=http://localhost/health
2026-12-23T08:35:01Z [OK] disk usage 1% on / (warn=80%, crit=90%)
2026-12-23T08:35:01Z [OK] memory usage 7.1% (warn=80%, crit=90%)
2026-12-23T08:35:01Z [OK] cpu load1=0.44 load5=0.45 load15=0.21 cores=12 per_core=0.04 (warn=1.0, crit=2.0)
2026-12-23T08:35:01Z [OK] http health http://localhost/health HTTP 200 status=ok time=0.003213s uptime_seconds=23
2026-12-23T08:35:01Z [INFO] health check finished overall=OK
```

Cron definition (`/etc/cron.d/webapp-healthcheck`, mode `0644 root:root`):

```cron
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
*/5 * * * * appuser /opt/webapp/scripts/health_check.sh >/dev/null 2>&1
```

**Limitations:** health results are logged but there is no alert delivery or log rotation configured yet; these are natural next improvements for a production host.

## 7. Git Workflow Evidence

The repository uses `main` as the protected integration line and short-lived feature/docs branches merged through GitHub Pull Requests with merge commits. Commits follow Conventional Commit-style prefixes (`chore`, `feat`, `docs`, `test`, `fix`). `.env`, virtualenvs, logs, keys and caches are ignored via `.gitignore`; `.gitattributes` enforces LF; only `.env.example` is committed.

| PR | Branch | Purpose | State / merge commit |
|---|---|---|---|
| [#1](https://github.com/Kunj911/stde202-webapp/pull/1) | `feature/nginx-reverse-proxy` | Hardened systemd unit and Nginx reverse proxy | MERGED (`322a0e5`) |
| [#2](https://github.com/Kunj911/stde202-webapp/pull/2) | `feature/security-hardening` | Evidence, SSH/UFW/network docs, deliberate outage write-up | MERGED (`d9ba00e`) |
| [#3](https://github.com/Kunj911/stde202-webapp/pull/3) | `docs/readme-architecture` | Full README and evidence encoding normalization | MERGED (`b915e30`) |
| [#4](https://github.com/Kunj911/stde202-webapp/pull/4) | `docs/monitoring-runbook` | Monitoring cron/runbook notes (created the conflict with #5) | MERGED (`8b3cf53`) |
| [#5](https://github.com/Kunj911/stde202-webapp/pull/5) | `feature/health-monitor` | Health check script, exit-code tests, merged `main` and resolved README conflict | MERGED (`ba34f3f`) |
| [#6](https://github.com/Kunj911/stde202-webapp/pull/6) | `feature/setup-automation` | Idempotent `setup.sh`, idempotence and cron evidence | MERGED (`f4ba997`) |
| [#7](https://github.com/Kunj911/stde202-webapp/pull/7) | `docs/final-report` | This report, Git conflict log and final README/verification evidence | MERGED (`ab460b4`) |
| [#8](https://github.com/Kunj911/stde202-webapp/pull/8) | `docs/readme-polish` | Polished README/docs, badges, callouts and PDF report | MERGED (tag `v1.1`) |

**Commit history characteristics:** baseline and Flask app scaffold on `main` (`f1b1ad0`, `3e52b66`); feature commits for systemd, Nginx, docs/evidence, security, incident documentation, monitoring, setup automation, final report and docs polish; merge commits for every PR. The history is linear enough to audit but preserves branch context via `--graph`. The annotated release tags are:

```bash
git tag -a v1.0 -m "STDE202 DevOps 1 v1.0: secure, monitored webapp deployment"
git push origin v1.0
git tag -a v1.1 -m "STDE202 DevOps 1 v1.1: polished README and documentation"
git push origin v1.1
```

**Deliberate merge conflict:** `docs/monitoring-runbook` (merged as PR #4) and `feature/health-monitor` both rewrote the same README cron bullet. Merging `main` into the feature branch at `2026-12-23T08:36:22Z` produced a real content conflict in `README.md` (`UU README.md`, markers `<<<<<<< HEAD` / `=======` / `>>>>>>> main`). It was resolved by combining both improvements — the runbook wording plus the concrete exit-code test evidence link — and committed as `dce6d2e` (`merge: resolve README monitoring conflict keeping both docs`), then merged via PR #5. Markers, commands, rationale and verification are recorded in [git-conflict-log.md](../git-conflict-log.md) and [phase5-git-conflict.txt](../evidence/phase5-git-conflict.txt).

## 8. Limitations, WSL2 Differences and Conclusion

- **WSL2 lifecycle:** WSL2 may stop the distro after idle time; systemd services then stop until WSL restarts. Windows `http://localhost` depends on WSL2 localhost forwarding and only works while the distro is running. A cloud VM would instead have its own public IP or DNS name, provider security groups/NSGs, and persistent operation.
- **Firewall scope:** UFW runs inside the WSL virtual network; it does not replace Windows Defender Firewall. SSH/WSL ports are not LAN-exposed by default here.
- **No TLS yet:** port 80 is plaintext; 443 is only allowed for future configuration.
- **Single-worker app:** one Gunicorn worker with two threads keeps uptime reporting deterministic; scaling workers would require a shared uptime source.
- **Monitoring delivery:** cron, structured logs, and exit codes are active, while external alert delivery and log rotation are not configured in this local baseline.

Overall, the project meets the end-term goals: the app is deployed with separation between public proxy and loopback app server, managed by systemd, reachable from the Windows browser, hardened at SSH and firewall layers, observable via a tested health script and cron, reproducible via an idempotent setup script, and delivered through a documented GitHub workflow with PRs, a resolved merge conflict and an annotated release tag.
