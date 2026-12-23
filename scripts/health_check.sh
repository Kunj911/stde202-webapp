#!/usr/bin/env bash
# STDE202 health check: disk, memory, CPU load and HTTP /health.
# Exit codes: 0 = OK, 1 = WARN, 2 = CRIT (threshold crossed or app unhealthy).
set -euo pipefail

DISK_PATH="${DISK_PATH:-/}"
DISK_WARN="${DISK_WARN:-80}"
DISK_CRIT="${DISK_CRIT:-90}"
MEM_WARN="${MEM_WARN:-80}"
MEM_CRIT="${MEM_CRIT:-90}"
LOAD_WARN_PER_CORE="${LOAD_WARN_PER_CORE:-1.0}"
LOAD_CRIT_PER_CORE="${LOAD_CRIT_PER_CORE:-2.0}"
HEALTH_URL="${HEALTH_URL:-http://localhost/health}"
HEALTH_TIMEOUT="${HEALTH_TIMEOUT:-5}"
LOG_FILE="${LOG_FILE:-/var/log/webapp/health_check.log}"

is_number() {
  [[ "$1" =~ ^[0-9]+([.][0-9]+)?$ ]]
}

for value in "$DISK_WARN" "$DISK_CRIT" "$MEM_WARN" "$MEM_CRIT" \
             "$LOAD_WARN_PER_CORE" "$LOAD_CRIT_PER_CORE" "$HEALTH_TIMEOUT"; do
  if ! is_number "$value"; then
    printf 'ERROR: threshold/timeout "%s" is not numeric\n' "$value" >&2
    exit 2
  fi
done

LOG_DIR="$(dirname "$LOG_FILE")"
if ! mkdir -p "$LOG_DIR" 2>/dev/null; then
  printf 'ERROR: cannot create log directory %s\n' "$LOG_DIR" >&2
  exit 2
fi
if [[ ! -e "$LOG_FILE" ]] && ! touch "$LOG_FILE" 2>/dev/null; then
  printf 'ERROR: cannot create log file %s\n' "$LOG_FILE" >&2
  exit 2
fi
if [[ ! -w "$LOG_FILE" ]]; then
  printf 'ERROR: log file %s is not writable by %s\n' "$LOG_FILE" "$(id -un)" >&2
  exit 2
fi

log() {
  local level="$1"
  shift
  printf '%s [%s] %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$level" "$*" | tee -a "$LOG_FILE"
}

overall="OK"
update_overall() {
  local level="$1"
  if [[ "$level" == "CRIT" ]]; then
    overall="CRIT"
  elif [[ "$level" == "WARN" && "$overall" == "OK" ]]; then
    overall="WARN"
  fi
  return 0
}

classify() {
  # Usage: classify <value> <warn> <crit> -> OK | WARN | CRIT
  awk -v v="$1" -v w="$2" -v c="$3" 'BEGIN {
    if (v + 0 >= c + 0) print "CRIT";
    else if (v + 0 >= w + 0) print "WARN";
    else print "OK";
  }'
}

log INFO "health check started host=$(hostname) user=$(id -un) url=${HEALTH_URL}"

# ---- Disk usage ------------------------------------------------------------
disk_pct="$(df -P "$DISK_PATH" | awk 'NR == 2 { gsub(/%/, "", $5); print $5 }')"
if ! [[ "$disk_pct" =~ ^[0-9]+$ ]]; then
  log CRIT "CRIT disk usage could not be determined for ${DISK_PATH}"
  update_overall CRIT
else
  disk_level="$(classify "$disk_pct" "$DISK_WARN" "$DISK_CRIT")"
  case "$disk_level" in
    OK)
      log OK "disk usage ${disk_pct}% on ${DISK_PATH} (warn=${DISK_WARN}%, crit=${DISK_CRIT}%)"
      ;;
    WARN)
      log WARN "WARN disk usage ${disk_pct}% on ${DISK_PATH} reached warn threshold ${DISK_WARN}% (crit=${DISK_CRIT}%)"
      update_overall WARN
      ;;
    CRIT)
      log CRIT "CRIT disk usage ${disk_pct}% on ${DISK_PATH} reached critical threshold ${DISK_CRIT}%"
      update_overall CRIT
      ;;
  esac
fi

# ---- Memory usage ----------------------------------------------------------
mem_total_kb="$(awk '/^MemTotal:/ { print $2 }' /proc/meminfo)"
mem_available_kb="$(awk '/^MemAvailable:/ { print $2 }' /proc/meminfo)"
mem_pct="$(awk -v total="$mem_total_kb" -v avail="$mem_available_kb" 'BEGIN {
  if (total <= 0) { print "0.0"; exit }
  printf "%.1f", (total - avail) * 100 / total
}')"
mem_level="$(classify "$mem_pct" "$MEM_WARN" "$MEM_CRIT")"
case "$mem_level" in
  OK)
    log OK "memory usage ${mem_pct}% (warn=${MEM_WARN}%, crit=${MEM_CRIT}%)"
    ;;
  WARN)
    log WARN "WARN memory usage ${mem_pct}% reached warn threshold ${MEM_WARN}% (crit=${MEM_CRIT}%)"
    update_overall WARN
    ;;
  CRIT)
    log CRIT "CRIT memory usage ${mem_pct}% reached critical threshold ${MEM_CRIT}%"
    update_overall CRIT
    ;;
esac

# ---- CPU load --------------------------------------------------------------
read -r load1 load5 load15 _ < /proc/loadavg
cores="$(nproc)"
load_per_core="$(awk -v l="$load1" -v c="$cores" 'BEGIN { if (c <= 0) c = 1; printf "%.2f", l / c }')"
load_level="$(classify "$load_per_core" "$LOAD_WARN_PER_CORE" "$LOAD_CRIT_PER_CORE")"
case "$load_level" in
  OK)
    log OK "cpu load1=${load1} load5=${load5} load15=${load15} cores=${cores} per_core=${load_per_core} (warn=${LOAD_WARN_PER_CORE}, crit=${LOAD_CRIT_PER_CORE})"
    ;;
  WARN)
    log WARN "WARN cpu load per core ${load_per_core} (load1=${load1}, cores=${cores}) reached warn threshold ${LOAD_WARN_PER_CORE} (crit=${LOAD_CRIT_PER_CORE})"
    update_overall WARN
    ;;
  CRIT)
    log CRIT "CRIT cpu load per core ${load_per_core} (load1=${load1}, cores=${cores}) reached critical threshold ${LOAD_CRIT_PER_CORE}"
    update_overall CRIT
    ;;
esac

# ---- HTTP health endpoint --------------------------------------------------
body_file="$(mktemp)"
err_file="$(mktemp)"
cleanup() {
  rm -f "$body_file" "$err_file"
}
trap cleanup EXIT

curl_rc=0
curl_out="$(curl -sS --max-time "$HEALTH_TIMEOUT" -o "$body_file" \
  -w '%{http_code} %{time_total}' "$HEALTH_URL" 2>"$err_file")" || curl_rc=$?
http_code="000"
http_time="0"
if [[ -n "$curl_out" ]]; then
  read -r http_code http_time <<<"$curl_out" || true
fi

if [[ "$curl_rc" -eq 0 && "$http_code" == "200" ]] && \
   grep -Eq '"status"[[:space:]]*:[[:space:]]*"ok"' "$body_file"; then
  uptime_s="$(grep -Eo '"uptime_seconds"[[:space:]]*:[[:space:]]*[0-9]+' "$body_file" \
    | grep -Eo '[0-9]+$' || true)"
  log OK "http health ${HEALTH_URL} HTTP ${http_code} status=ok time=${http_time}s uptime_seconds=${uptime_s:-unknown}"
else
  curl_error="$(tr '\n' ' ' < "$err_file")"
  log CRIT "CRIT http health ${HEALTH_URL} failed (curl_rc=${curl_rc}, http_code=${http_code}, error=${curl_error:-response body did not contain status ok})"
  update_overall CRIT
fi

# ---- Summary and exit status -----------------------------------------------
log INFO "health check finished overall=${overall}"
case "$overall" in
  OK)   exit 0 ;;
  WARN) exit 1 ;;
  *)    exit 2 ;;
esac
