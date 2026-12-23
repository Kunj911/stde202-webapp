<div align="center">

# Security, SSH Hardening & Firewall Notes

**Least-privilege runtime · key-only SSH · default-deny UFW firewall · verified network exposure**

[![Ubuntu](https://img.shields.io/badge/Ubuntu-24.04.5%20LTS-E95420?logo=ubuntu&logoColor=white)](#)
[![SSH](https://img.shields.io/badge/SSH-Ed25519%20key--only%20%C2%B7%20no%20passwords-2ea44f?logo=openssh&logoColor=white)](#)
[![UFW](https://img.shields.io/badge/UFW-active%20%C2%B7%2022%2F80%2F443-D22128?logo=ubuntu&logoColor=white)](#)
[![Verified](https://img.shields.io/badge/evidence-captured-0b5cad?logo=readthedocs&logoColor=white)](#)

[README](../README.md) · [Troubleshooting](troubleshooting.md) · [Git Conflict Log](git-conflict-log.md) · [Report](report/report.md) · [Evidence](evidence/)

</div>

---

> [!NOTE]
> This document records the security controls applied to the STDE202 WSL2 Ubuntu 24.04.5 deployment and the evidence used to verify them. Raw command output is in [`docs/evidence/`](evidence/).

| Control area | Implemented control | Verified evidence |
|---|---|---|
| **Process isolation** | Non-login system user `appuser`; root-owned read-only code; writable logs only | [phase1-server.txt](evidence/phase1-server.txt) |
| **systemd sandbox** | `NoNewPrivileges`, `PrivateTmp`, `ProtectSystem=strict`, `ProtectHome`, empty capability set | `deploy/systemd/webapp.service` |
| **SSH** | Ed25519 key login only; password, keyboard-interactive and root login disabled | [phase3-ssh.txt](evidence/phase3-ssh.txt) |
| **Host firewall** | UFW active; default deny incoming; allow only `22/tcp`, `80/tcp`, `443/tcp` | [phase3-ufw.txt](evidence/phase3-ufw.txt) |
| **Network exposure** | Gunicorn loopback-only `127.0.0.1:8000`; only Nginx public on `:80` | [phase3-network.txt](evidence/phase3-network.txt) |
| **Deployed snapshot** | Services active, endpoints 200, permissions and hardening rechecked | [phase5-release-verification.txt](evidence/phase5-release-verification.txt) |

### Trust Boundaries & Isolation

```mermaid
%% Network trust boundaries and least-privilege process isolation
flowchart LR
    EXT["Windows Host / Local Client"] -->|"TCP :22, :80 (WSL2 relay)"| UFW{"UFW Firewall<br/>Default Deny Inbound"}
    UFW -->|"22/tcp ALLOW"| SSH["ssh.socket -> sshd<br/>Ed25519 key-only, no root"]
    UFW -->|"80/tcp ALLOW"| NGX["Nginx :80<br/>Security headers + proxy"]
    UFW -.->|"443/tcp ALLOW"| TLS["Reserved for future TLS"]
    NGX -->|"127.0.0.1:8000 loopback"| GUN["webapp.service (appuser)<br/>ProtectSystem=strict"]
    GUN -->|"read-only 0640"| ENV["/opt/webapp/.env"]
    GUN -->|"write 0750"| LOG["/var/log/webapp/"]
```

## 1. Service isolation and least privilege

| Control | Implementation | Verification |
|---|---|---|
| Dedicated non-login account | System user `appuser` (group `appuser`, shell `/usr/sbin/nologin`, no home directory created) owns the process | `getent passwd appuser` |
| Read-only application code | `/opt/webapp`, `/opt/webapp/app` and `/opt/webapp/scripts` are `root:appuser` mode `0750`; source files are `0640` | `appuser` cannot write `/opt/webapp` |
| Secrets/config protected | `/opt/webapp/.env` is `root:appuser` mode `0640`; `.env` is ignored by Git; `.env.example` is the only committed template | `stat`, `git check-ignore -v` |
| Writable logs only | `/var/log/webapp` is `appuser:appuser` mode `0750` | `appuser` can write the log directory |
| systemd sandboxing | `NoNewPrivileges=true`, `PrivateTmp=true`, `ProtectSystem=strict`, `ProtectHome=true`, `ReadWritePaths=/var/log/webapp`, `ProtectKernelTunables=true`, `ProtectKernelModules=true`, `ProtectControlGroups=true`, `RestrictSUIDSGID=true`, `LockPersonality=true`, empty `CapabilityBoundingSet` | `systemctl cat webapp.service`, `systemd-analyze security` optional |

> [!TIP]
> Least-privilege checks are executable, not just descriptive: `appuser` was verified **unable** to write `/opt/webapp` and **able** to write `/var/log/webapp`. See [`evidence/phase1-server.txt`](evidence/phase1-server.txt).

## 2. SSH key authentication and hardening

### What was configured

1. Installed `openssh-server` (OpenSSH 9.6p1 on Ubuntu 24.04).
2. Generated an Ed25519 key pair for the login user `kunj_mistry` at `/home/kunj_mistry/.ssh/id_ed25519` and added the public key to `/home/kunj_mistry/.ssh/authorized_keys`.
3. Restricted ownership/permissions:

   ```text
   drwx------ kunj_mistry:kunj_mistry /home/kunj_mistry/.ssh
   -rw------- kunj_mistry:kunj_mistry /home/kunj_mistry/.ssh/id_ed25519
   -rw-r--r-- kunj_mistry:kunj_mistry /home/kunj_mistry/.ssh/id_ed25519.pub
   -rw------- kunj_mistry:kunj_mistry /home/kunj_mistry/.ssh/authorized_keys
   ```

4. Added `/etc/ssh/sshd_config.d/00-stde202-hardening.conf`. Ubuntu's `/etc/ssh/sshd_config` includes `Include /etc/ssh/sshd_config.d/*.conf` at line 12; the `00-` prefix means our file is parsed first, and OpenSSH uses the first value obtained for each keyword:

   ```sshdconfig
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

### Validation before closing anything

```bash
sudo install -d -m 0755 /run/sshd   # needed for sshd -t on a socket-activated install
sudo sshd -t                        # syntax check
sudo sshd -T | grep -Ei '^(passwordauthentication|permitrootlogin|pubkeyauthentication|kbdinteractiveauthentication|maxauthtries) '
```

Effective values:

```text
maxauthtries 3
permitrootlogin no
pubkeyauthentication yes
passwordauthentication no
kbdinteractiveauthentication no
```

> [!IMPORTANT]
> Ubuntu 24.04 starts OpenSSH via `ssh.socket` (socket activation), so `ssh.service` is not necessarily running between connections. New sessions read the updated configuration. Keep an existing session open while validating so a mistake cannot lock you out.

### Positive and negative tests

Run against the local WSL instance (`localhost` / `127.0.0.1`):

| Test | Command | Observed result |
|---|---|---|
| Key login succeeds | `ssh -i ~/.ssh/id_ed25519 -o BatchMode=yes -o IdentitiesOnly=yes kunj_mistry@127.0.0.1 'echo SSH_KEY_LOGIN_OK; id -un'` | Prints `SSH_KEY_LOGIN_OK` and `kunj_mistry` |
| Password-only login refused | `ssh -o BatchMode=yes -o PubkeyAuthentication=no -o PreferredAuthentications=password -o PasswordAuthentication=yes kunj_mistry@127.0.0.1 true` | `Permission denied (publickey).` |
| Root login refused | `ssh -i ~/.ssh/id_ed25519 -o BatchMode=yes root@127.0.0.1 true` | `Permission denied (publickey).` |
| Localhost name works | `ssh -i ~/.ssh/id_ed25519 kunj_mistry@localhost 'echo SSH_LOCALHOST_OK'` | `SSH_LOCALHOST_OK` |

Full transcript: [`docs/evidence/phase3-ssh.txt`](evidence/phase3-ssh.txt).

### WSL2 vs cloud VM differences

- In WSL2, `sshd` listens inside the distro's NAT namespace. Unless a Windows `portproxy` or mirrored-network option is configured, port 22 is not exposed to the LAN/Internet. That makes localhost testing safe, but it also means WSL2 has no cloud security group/NSG layer.
- On a cloud VM, also restrict port 22 in the provider's security group/NSG, and keep a second SSH session or the provider console open while testing. The provided hardening can lock out anyone who has not installed a key.
- `scripts/setup.sh` generates a key for the invoking user only when `~/.ssh/authorized_keys` is empty (useful for a fresh local WSL instance). On a remote VM, add your own public key to `~/.ssh/authorized_keys` before running the script, or run setup from console first.
- Do not expose this WSL SSH service to Windows/LAN unless required. If that is ever done, also apply Windows Firewall rules.

> [!WARNING]
> The current SSH key is local to WSL and intended for localhost verification. For a real host, use a passphrase-protected key and avoid copying private keys into the repository (`.gitignore` excludes them).

## 3. Host firewall (UFW)

Policy applied by `scripts/setup.sh`:

- Default incoming: **deny**
- Default outgoing: **allow**
- Incoming allowed only: `22/tcp` (SSH), `80/tcp` (HTTP), `443/tcp` (HTTPS, reserved for future TLS)

Verified state (`sudo ufw status verbose` and `sudo iptables -S ufw-user-input`):

```text
Status: active
Logging: on (low)
Default: deny (incoming), allow (outgoing), disabled (routed)
New profiles: skip

To                         Action      From
--                         ------      ----
22/tcp                     ALLOW IN    Anywhere
80/tcp                     ALLOW IN    Anywhere
443/tcp                    ALLOW IN    Anywhere
22/tcp (v6)                ALLOW IN    Anywhere (v6)
80/tcp (v6)                ALLOW IN    Anywhere (v6)
443/tcp (v6)               ALLOW IN    Anywhere (v6)

-A ufw-user-input -p tcp -m tcp --dport 22 -j ACCEPT
-A ufw-user-input -p tcp -m tcp --dport 80 -j ACCEPT
-A ufw-user-input -p tcp -m tcp --dport 443 -j ACCEPT
```

### WSL2 iptables backend nuance

On this machine (WSL 2.7.3.0, kernel `6.6.114.1-microsoft-standard-WSL2`), UFW works with the default `iptables v1.8.10 (nf_tables)` backend. Some WSL2 installations fail at `ufw enable` with an nftables/iptables compatibility error (for example `Could not fetch rule set generation id: Invalid argument`). `scripts/setup.sh` handles that case by switching the alternatives and retrying:

```bash
sudo update-alternatives --set iptables  /usr/sbin/iptables-legacy
sudo update-alternatives --set ip6tables /usr/sbin/ip6tables-legacy
```

> [!NOTE]
> The script resets UFW before applying the three rules, so repeated runs produce the same allow-list rather than accumulating duplicate or stale rules. UFW protects the WSL virtual interface; it is separate from Windows Defender Firewall. Windows access to `http://localhost` uses WSL2's localhost forwarding, so it should not be confused with exposing port 80 to the LAN.

Raw output: [`docs/evidence/phase3-ufw.txt`](evidence/phase3-ufw.txt).

## 4. Network reachability verification

| Check | Command | Result |
|---|---|---|
| Listening sockets | `sudo ss -tulpn` | Nginx `0.0.0.0:80` / `[::]:80`; Gunicorn `127.0.0.1:8000` (loopback only); SSH socket `0.0.0.0:22` / `[::]:22` |
| Public app | `curl -i http://localhost/health` | `HTTP/1.1 200 OK`, `Server: nginx`, JSON `status: ok` with uptime |
| Upstream app | `curl -i http://127.0.0.1:8000/health` | `HTTP/1.1 200 OK`, `Server: gunicorn`, same JSON |
| DNS localhost | `dig +short localhost A` / `getent hosts localhost` | `127.0.0.1` |
| External DNS | `dig +short example.com A` | Resolves via WSL resolver `10.255.255.254` |
| Loopback reachability | `ping -c 2 127.0.0.1` | 2 transmitted, 2 received, 0% loss |
| External reachability | `ping -c 2 1.1.1.1` | 2 transmitted, 2 received, 0% loss |
| Addresses/routes | `ip -brief address`, `ip route` | `eth0 172.23.26.143/20`, default via `172.23.16.1` |

Gunicorn binding to `127.0.0.1` is deliberate: only Nginx on public port 80 can reach the app directly. Raw output: [`docs/evidence/phase3-network.txt`](evidence/phase3-network.txt).

## 5. Residual risks and next steps

> [!IMPORTANT]
> The current deployment is a **local WSL2 environment**, not an Internet-facing production server. The items below describe the boundary differences between this baseline and a public production host.

- **HTTP only:** port 80 serves plaintext HTTP without TLS termination. Port 443 is permitted in UFW for future HTTPS termination at Nginx with an HTTP-to-HTTPS redirect.
- **WSL lifecycle:** WSL2 stops the distro after idle timeouts, which stops all systemd services until WSL restarts. Keep an Ubuntu terminal open during demonstrations.
- **SSH key custody:** the current key is local to WSL and scoped to localhost verification. Production hosts require passphrase-protected keys and provider security-group rules on port 22.
- **Log rotation:** logs are written to `/var/log/webapp` and `/var/log/nginx` without a `logrotate` policy in this baseline.
- **Alert delivery:** cron and `health_check.sh` record `WARN`/`CRIT` results with exit codes `1`/`2`, without external pager, email, or Slack integration.
- **Host hardening extras:** `fail2ban`, `unattended-upgrades`, and `systemd-analyze security` audits are not configured in this local baseline.

---

<div align="center">
<sub>STDE202 DevOps 1 · Security notes · <a href="../README.md">Back to README</a></sub>
</div>
