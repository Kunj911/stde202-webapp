#!/usr/bin/env bash
# STDE202 idempotent server setup for the Flask + Gunicorn + Nginx webapp.
# Target: Ubuntu 22.04/24.04 with systemd (WSL2 or a fresh VM).
# Run from the repository root as: sudo ./scripts/setup.sh
set -Eeuo pipefail

trap 'printf "[setup %s] ERROR: failed at line %s: %s\n" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$LINENO" "$BASH_COMMAND" >&2' ERR

APP_USER="${APP_USER:-appuser}"
APP_GROUP="${APP_GROUP:-appuser}"
APP_DIR="${APP_DIR:-/opt/webapp}"
LOG_DIR="${LOG_DIR:-/var/log/webapp}"
APP_HOST="${APP_HOST:-127.0.0.1}"
APP_PORT="${APP_PORT:-8000}"

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_DIR="$(cd -- "${SCRIPT_DIR}/.." && pwd -P)"

log()  { printf '[setup %s] %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*"; }
warn() { printf '[setup %s] WARN: %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >&2; }
die()  { printf '[setup %s] ERROR: %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >&2; exit 1; }

if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
  die "run as root: sudo ./scripts/setup.sh"
fi
if [[ "$(ps -p 1 -o comm= | tr -d '[:space:]')" != "systemd" ]]; then
  die "systemd is not PID 1. For WSL2 add [boot] systemd=true to /etc/wsl.conf, run 'wsl --shutdown', and retry."
fi

for required in \
  "$REPO_DIR/app/main.py" "$REPO_DIR/app/wsgi.py" "$REPO_DIR/app/requirements.txt" \
  "$REPO_DIR/deploy/systemd/webapp.service" "$REPO_DIR/deploy/nginx/webapp.conf" \
  "$REPO_DIR/scripts/health_check.sh" "$REPO_DIR/.env.example"; do
  [[ -f "$required" ]] || die "required repository file missing: $required"
done

log "starting idempotent setup (repo=$REPO_DIR, app=$APP_DIR, user=$APP_USER)"

# ---------------------------------------------------------------------------
# 1. Packages
# ---------------------------------------------------------------------------
log "installing operating system packages"
export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a
apt-get update -qq >/dev/null
APT_LOG="$(mktemp)"
if ! apt-get install -y -qq \
  python3 python3-venv python3-pip \
  nginx ufw openssh-server \
  git curl dnsutils iproute2 procps iputils-ping cron ca-certificates iptables \
  >"$APT_LOG" 2>&1; then
  cat "$APT_LOG" >&2
  rm -f "$APT_LOG"
  die "package installation failed"
fi
rm -f "$APT_LOG"

# ---------------------------------------------------------------------------
# 2. Dedicated service user/group and directories
# ---------------------------------------------------------------------------
user_created=0
if ! getent group "$APP_GROUP" >/dev/null; then
  groupadd --system "$APP_GROUP"
  log "created system group $APP_GROUP"
fi
if ! id -u "$APP_USER" >/dev/null 2>&1; then
  useradd --system --gid "$APP_GROUP" --home-dir "$APP_DIR" \
    --no-create-home --shell /usr/sbin/nologin "$APP_USER"
  user_created=1
  log "created non-login system user $APP_USER"
fi
if [[ "$user_created" -eq 0 ]]; then
  log "service user $APP_USER and group $APP_GROUP already exist"
fi

install -d -m 0750 -o root -g "$APP_GROUP" "$APP_DIR" "$APP_DIR/app" "$APP_DIR/scripts"
install -d -m 0750 -o "$APP_USER" -g "$APP_GROUP" "$LOG_DIR"
chown root:"$APP_GROUP" "$APP_DIR" "$APP_DIR/app" "$APP_DIR/scripts"
chmod 0750 "$APP_DIR" "$APP_DIR/app" "$APP_DIR/scripts"
chown "$APP_USER:$APP_GROUP" "$LOG_DIR"
chmod 0750 "$LOG_DIR"

# ---------------------------------------------------------------------------
# 3. Application files, virtual environment and configuration
# ---------------------------------------------------------------------------
log "deploying application source to $APP_DIR"
for file in __init__.py main.py wsgi.py; do
  install -m 0640 -o root -g "$APP_GROUP" "$REPO_DIR/app/$file" "$APP_DIR/app/$file"
done
install -m 0640 -o root -g "$APP_GROUP" "$REPO_DIR/app/requirements.txt" "$APP_DIR/requirements.txt"
chown root:"$APP_GROUP" "$APP_DIR/app" "$APP_DIR/requirements.txt"
chmod 0750 "$APP_DIR/app"
chmod 0640 "$APP_DIR/requirements.txt"

if [[ ! -x "$APP_DIR/venv/bin/python" ]]; then
  log "creating Python virtual environment"
  python3 -m venv "$APP_DIR/venv"
fi
log "installing pinned Python dependencies"
"$APP_DIR/venv/bin/pip" install --quiet --disable-pip-version-check --no-cache-dir \
  --requirement "$APP_DIR/requirements.txt"
chown -R -h root:"$APP_GROUP" "$APP_DIR/venv"
chmod -R g+rX,o-rwx "$APP_DIR/venv"
"$APP_DIR/venv/bin/python" -c \
  'from importlib.metadata import version; print("installed Flask", version("flask"), "| Gunicorn", version("gunicorn"))'

if [[ ! -f "$APP_DIR/.env" ]]; then
  install -m 0640 -o root -g "$APP_GROUP" "$REPO_DIR/.env.example" "$APP_DIR/.env"
  log "created $APP_DIR/.env from .env.example"
else
  log "preserving existing $APP_DIR/.env"
fi
chown root:"$APP_GROUP" "$APP_DIR/.env"
chmod 0640 "$APP_DIR/.env"
for key in APP_NAME APP_ENV APP_VERSION APP_HOST APP_PORT; do
  grep -q "^${key}=" "$APP_DIR/.env" || die "$APP_DIR/.env is missing required key $key"
done

# ---------------------------------------------------------------------------
# 4. systemd service
# ---------------------------------------------------------------------------
log "installing and starting webapp.service"
install -m 0644 -o root -g root "$REPO_DIR/deploy/systemd/webapp.service" /etc/systemd/system/webapp.service
systemctl daemon-reload
systemctl enable webapp.service >/dev/null
systemctl restart webapp.service

ready=0
for _ in $(seq 1 30); do
  if curl -fsS --max-time 2 "http://${APP_HOST}:${APP_PORT}/health" >/dev/null 2>&1; then
    ready=1
    break
  fi
  sleep 1
done
if [[ "$ready" -ne 1 ]]; then
  journalctl -u webapp.service -n 30 --no-pager >&2 || true
  die "webapp.service did not become HTTP-ready on ${APP_HOST}:${APP_PORT}"
fi
log "webapp.service is active and responding on http://${APP_HOST}:${APP_PORT}/health"

# ---------------------------------------------------------------------------
# 5. Nginx reverse proxy
# ---------------------------------------------------------------------------
log "installing Nginx reverse proxy configuration"
install -m 0644 -o root -g root "$REPO_DIR/deploy/nginx/webapp.conf" /etc/nginx/sites-available/webapp.conf
ln -sfn /etc/nginx/sites-available/webapp.conf /etc/nginx/sites-enabled/webapp.conf
rm -f /etc/nginx/sites-enabled/default
nginx -t
systemctl enable nginx >/dev/null
if systemctl is-active --quiet nginx; then
  systemctl reload nginx
else
  systemctl start nginx
fi

# ---------------------------------------------------------------------------
# 6. SSH key authentication and hardening
# ---------------------------------------------------------------------------
log "configuring SSH key authentication and hardening"
LOGIN_USER="${SUDO_USER:-}"
if [[ -z "$LOGIN_USER" || "$LOGIN_USER" == "root" ]]; then
  LOGIN_USER="$(getent passwd | awk -F: '$3 >= 1000 && $3 < 65534 { print $1; exit }')"
fi

if [[ -z "${LOGIN_USER:-}" ]]; then
  warn "no non-root login user found; skipping SSH key provisioning and password-login disable"
else
  LOGIN_HOME="$(getent passwd "$LOGIN_USER" | cut -d: -f6)"
  LOGIN_GROUP="$(id -gn "$LOGIN_USER")"
  if [[ -z "$LOGIN_HOME" || ! -d "$LOGIN_HOME" ]]; then
    warn "home directory for $LOGIN_USER not found; skipping SSH hardening"
  else
    install -d -m 0700 -o "$LOGIN_USER" -g "$LOGIN_GROUP" "$LOGIN_HOME/.ssh"
    chown "$LOGIN_USER:$LOGIN_GROUP" "$LOGIN_HOME/.ssh"
    chmod 0700 "$LOGIN_HOME/.ssh"
    AUTH_KEYS="$LOGIN_HOME/.ssh/authorized_keys"
    touch "$AUTH_KEYS"

    if [[ ! -s "$AUTH_KEYS" ]]; then
      # Fresh local instance: generate a key for the login user so disabling
      # password authentication cannot lock us out. On a remote VM, install
      # your own public key into authorized_keys before running this script.
      LOGIN_KEY="$LOGIN_HOME/.ssh/id_ed25519"
      if [[ ! -f "$LOGIN_KEY" ]]; then
        sudo -u "$LOGIN_USER" -H ssh-keygen -q -t ed25519 -N "" \
          -C "stde202-${LOGIN_USER}@$(hostname)" -f "$LOGIN_KEY"
        log "generated SSH key pair at $LOGIN_KEY"
      fi
      cat "$LOGIN_KEY.pub" >> "$AUTH_KEYS"
    fi
    chown "$LOGIN_USER:$LOGIN_GROUP" "$AUTH_KEYS"
    chmod 0600 "$AUTH_KEYS"

    if [[ -s "$AUTH_KEYS" ]]; then
      cat > /etc/ssh/sshd_config.d/00-stde202-hardening.conf <<'EOF'
# STDE202 SSH hardening. Loaded first through "Include /etc/ssh/sshd_config.d/*.conf".
PubkeyAuthentication yes
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
PermitEmptyPasswords no
MaxAuthTries 3
LoginGraceTime 20
X11Forwarding no
AllowAgentForwarding no
EOF
      chown root:root /etc/ssh/sshd_config.d/00-stde202-hardening.conf
      chmod 0644 /etc/ssh/sshd_config.d/00-stde202-hardening.conf

      install -d -m 0755 -o root -g root /run/sshd
      sshd -t
      EFFECTIVE_SSHD="$(sshd -T)"
      for expected in \
        "pubkeyauthentication yes" \
        "passwordauthentication no" \
        "kbdinteractiveauthentication no" \
        "permitrootlogin no"; do
        if ! grep -qxF "$expected" <<<"$EFFECTIVE_SSHD"; then
          die "SSH effective configuration missing expected setting: $expected"
        fi
      done

      if systemctl cat ssh.socket >/dev/null 2>&1; then
        systemctl enable --now ssh.socket >/dev/null 2>&1 || systemctl start ssh.socket
        if systemctl is-active --quiet ssh.service; then
          systemctl reload ssh.service
        fi
      else
        systemctl enable --now ssh.service >/dev/null 2>&1 || systemctl start ssh.service
        systemctl reload ssh.service
      fi
      log "SSH hardened for $LOGIN_USER: key login only, password and root login disabled"
    else
      warn "authorized_keys is empty for $LOGIN_USER; leaving password authentication unchanged"
    fi
  fi
fi

# ---------------------------------------------------------------------------
# 7. UFW firewall (with WSL2 iptables backend fallback)
# ---------------------------------------------------------------------------
log "configuring UFW: deny incoming by default; allow only 22, 80, 443"
apply_ufw() (
  set -euo pipefail
  ufw --force reset >/dev/null
  ufw default deny incoming >/dev/null
  ufw default allow outgoing >/dev/null
  ufw allow 22/tcp >/dev/null
  ufw allow 80/tcp >/dev/null
  ufw allow 443/tcp >/dev/null
  ufw --force enable >/dev/null
)

if ! apply_ufw; then
  warn "UFW failed with the default nftables iptables backend; switching to iptables-legacy"
  update-alternatives --set iptables /usr/sbin/iptables-legacy
  update-alternatives --set ip6tables /usr/sbin/ip6tables-legacy
  if ! apply_ufw; then
    die "UFW failed even with iptables-legacy; inspect 'iptables -L' and 'ufw status verbose'"
  fi
fi
if ! ufw status | grep -q '^Status: active$'; then
  die "UFW is not active after configuration"
fi
log "UFW active; allowed inbound: $(ufw status verbose | awk '$2 == "ALLOW" && $3 == "IN" && $0 !~ /\(v6\)/ { printf "%s ", $1 }')"

# ---------------------------------------------------------------------------
# 8. Monitoring script and cron schedule
# ---------------------------------------------------------------------------
log "installing health_check.sh and cron schedule"
install -m 0750 -o root -g "$APP_GROUP" "$REPO_DIR/scripts/health_check.sh" "$APP_DIR/scripts/health_check.sh"
chown root:"$APP_GROUP" "$APP_DIR/scripts/health_check.sh"
chmod 0750 "$APP_DIR/scripts/health_check.sh"

if [[ ! -f "$LOG_DIR/health_check.log" ]]; then
  install -m 0640 -o "$APP_USER" -g "$APP_GROUP" /dev/null "$LOG_DIR/health_check.log"
else
  chown "$APP_USER:$APP_GROUP" "$LOG_DIR/health_check.log"
  chmod 0640 "$LOG_DIR/health_check.log"
fi

cat > /etc/cron.d/webapp-healthcheck <<EOF
# STDE202: run the health check as the unprivileged service user every 5 minutes.
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
*/5 * * * * ${APP_USER} ${APP_DIR}/scripts/health_check.sh >/dev/null 2>&1
EOF
chown root:root /etc/cron.d/webapp-healthcheck
chmod 0644 /etc/cron.d/webapp-healthcheck

if systemctl list-unit-files cron.service >/dev/null 2>&1; then
  systemctl enable --now cron.service >/dev/null 2>&1 || warn "cron.service could not be enabled"
else
  warn "cron.service not found; health_check.sh is available for manual scheduling"
fi

health_rc=0
sudo -u "$APP_USER" -H "$APP_DIR/scripts/health_check.sh" || health_rc=$?
if [[ "$health_rc" -eq 2 ]]; then
  die "initial health_check.sh returned CRIT (exit 2); inspect $LOG_DIR/health_check.log"
elif [[ "$health_rc" -eq 1 ]]; then
  warn "initial health_check.sh returned WARN (exit 1); inspect $LOG_DIR/health_check.log"
else
  log "initial health_check.sh returned OK (exit 0)"
fi

# ---------------------------------------------------------------------------
# 9. Final end-to-end verification
# ---------------------------------------------------------------------------
log "running final verification"
systemctl is-active --quiet webapp.service || die "webapp.service is not active"
systemctl is-active --quiet nginx.service || die "nginx.service is not active"
nginx -t >/dev/null
if ! curl -fsS --max-time 5 http://localhost/health >/dev/null; then
  systemctl status webapp.service nginx.service --no-pager >&2 || true
  die "public health endpoint http://localhost/health is not healthy"
fi

log "setup complete (idempotent): webapp=$(systemctl is-active webapp.service) nginx=$(systemctl is-active nginx.service) ufw=$(ufw status | awk 'NR==1 {print $2}') cron=$(systemctl is-active cron.service 2>/dev/null || echo unknown) health_log=$LOG_DIR/health_check.log"
