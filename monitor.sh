#!/usr/bin/env bash
# server-health-monitor: checks CPU, memory, disk, services, ports, DNS, network and HTTP endpoints
# on a Linux server and sends an alert (Telegram and/or e-mail) when a check changes state.
#
# Usage: monitor.sh [-c CONFIG] [-n]      -n = dry run (print only, no alerts)

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG="${SCRIPT_DIR}/monitor.conf"
DRY_RUN=0

# ---------- defaults (overridden by the config file) ----------
CPU_LOAD_WARN=1.5          # 1-minute load average per CPU core
MEM_WARN=90                # % memory used
DISK_WARN=85               # % used on any mounted filesystem
DISK_EXCLUDE_TYPES="tmpfs devtmpfs overlay squashfs"
SERVICES=""                # e.g. "ssh docker nginx"
PORTS=""                   # TCP ports that must be listening, e.g. "22 80"
DNS_NAMES="github.com"
PING_HOSTS="1.1.1.1"
PING_MAX_MS=200
HTTP_URLS=""               # e.g. "http://localhost/health/"
STATE_DIR="/var/lib/server-health-monitor"
LOG_FILE="/var/log/server-health-monitor.log"
TELEGRAM_BOT_TOKEN=""
TELEGRAM_CHAT_ID=""
EMAIL_TO=""

RESULTS=()   # lines of "STATUS|check|message"

log() { printf '%s %s\n' "$(date '+%F %T')" "$*" | tee -a "$LOG_FILE" >/dev/null 2>&1 || true; }

record() {  # record STATUS CHECK MESSAGE
  RESULTS+=("$1|$2|$3")
}

# ---------- checks ----------
check_cpu() {
  local load cores per_core
  read -r load _ < /proc/loadavg
  cores=$(nproc)
  per_core=$(awk -v l="$load" -v c="$cores" 'BEGIN { printf "%.2f", l / c }')
  if awk -v p="$per_core" -v w="$CPU_LOAD_WARN" 'BEGIN { exit !(p > w) }'; then
    record CRIT cpu "load ${load} on ${cores} cores (${per_core}/core > ${CPU_LOAD_WARN})"
  else
    record OK cpu "load ${load} on ${cores} cores"
  fi
}

check_memory() {
  local used
  used=$(free | awk '/^Mem:/ { printf "%d", ($2 - $7) * 100 / $2 }')   # total - available
  if (( used >= MEM_WARN )); then
    record CRIT memory "${used}% used (>= ${MEM_WARN}%)"
  else
    record OK memory "${used}% used"
  fi
}

check_disk() {
  local pct mount fstype exclude=()
  for fstype in $DISK_EXCLUDE_TYPES; do exclude+=(-x "$fstype"); done
  while read -r pct mount; do
    pct=${pct%\%}
    if (( pct >= DISK_WARN )); then
      record CRIT "disk:${mount}" "${pct}% used (>= ${DISK_WARN}%)"
    else
      record OK "disk:${mount}" "${pct}% used"
    fi
  done < <(df -P "${exclude[@]}" 2>/dev/null | awk 'NR > 1 { print $5, $6 }')
}

check_services() {
  local svc
  for svc in $SERVICES; do
    if systemctl is-active --quiet "$svc" 2>/dev/null; then
      record OK "service:${svc}" "active"
    else
      record CRIT "service:${svc}" "not running"
    fi
  done
}

check_ports() {
  local port listening
  listening=$(ss -tlnH 2>/dev/null | awk '{ print $4 }' | sed 's/.*://' | sort -u)
  for port in $PORTS; do
    if grep -qx "$port" <<< "$listening"; then
      record OK "port:${port}" "listening"
    else
      record CRIT "port:${port}" "nothing listening"
    fi
  done
}

check_dns() {
  local name
  for name in $DNS_NAMES; do
    if getent hosts "$name" >/dev/null; then
      record OK "dns:${name}" "resolves"
    else
      record CRIT "dns:${name}" "does not resolve"
    fi
  done
}

check_ping() {
  local host ms
  for host in $PING_HOSTS; do
    ms=$(ping -c 3 -W 2 "$host" 2>/dev/null | awk -F'/' '/^rtt|^round-trip/ { printf "%d", $5 }')
    if [[ -z "$ms" ]]; then
      record CRIT "ping:${host}" "unreachable"
    elif (( ms > PING_MAX_MS )); then
      record CRIT "ping:${host}" "${ms} ms (> ${PING_MAX_MS} ms)"
    else
      record OK "ping:${host}" "${ms} ms"
    fi
  done
}

check_http() {
  local url code
  for url in $HTTP_URLS; do
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$url" || true)
    if [[ "$code" =~ ^2 ]]; then
      record OK "http:${url}" "HTTP ${code}"
    else
      record CRIT "http:${url}" "HTTP ${code:-000}"
    fi
  done
}

# ---------- alerting ----------
send_alert() {
  local text="$1"
  (( DRY_RUN )) && { printf '[dry run] would alert:\n%s\n' "$text"; return; }
  if [[ -n "$TELEGRAM_BOT_TOKEN" && -n "$TELEGRAM_CHAT_ID" ]]; then
    curl -s --max-time 10 "https://api.telegram.org/bot${TELEGRAM_BOT_TOKEN}/sendMessage" \
      --data-urlencode "chat_id=${TELEGRAM_CHAT_ID}" --data-urlencode "text=${text}" >/dev/null \
      || log "ERROR telegram alert failed"
  fi
  if [[ -n "$EMAIL_TO" ]] && command -v mail >/dev/null; then
    printf '%s\n' "$text" | mail -s "[$(hostname)] server health" "$EMAIL_TO" || log "ERROR e-mail alert failed"
  fi
}

# Alert only when a check changes state (OK -> CRIT or CRIT -> OK), so you are not spammed every 5 minutes.
process_results() {
  local entry status check msg key prev changes=""
  mkdir -p "$STATE_DIR"
  for entry in "${RESULTS[@]}"; do
    IFS='|' read -r status check msg <<< "$entry"
    printf '%-5s %-40s %s\n' "$status" "$check" "$msg"
    log "$status $check $msg"
    key="${STATE_DIR}/$(tr -c 'A-Za-z0-9._-' '_' <<< "$check")"
    prev=$(cat "$key" 2>/dev/null || echo OK)
    if [[ "$status" != "$prev" ]]; then
      if [[ "$status" == CRIT ]]; then changes+="🔴 ${check}: ${msg}"$'\n'; else changes+="✅ ${check}: recovered (${msg})"$'\n'; fi
    fi
    (( DRY_RUN )) || echo "$status" > "$key"
  done
  [[ -n "$changes" ]] && send_alert "$(hostname): $(date '+%F %T')"$'\n'"${changes}"
  return 0
}

main() {
  while getopts "c:nh" opt; do
    case "$opt" in
      c) CONFIG="$OPTARG" ;;
      n) DRY_RUN=1 ;;
      *) sed -n '2,6p' "$0"; exit 0 ;;
    esac
  done
  # shellcheck source=monitor.conf.example
  [[ -f "$CONFIG" ]] && source "$CONFIG"
  if (( DRY_RUN )); then
    STATE_DIR="$(mktemp -d)"; LOG_FILE=/dev/null
  fi

  check_cpu; check_memory; check_disk; check_services; check_ports; check_dns; check_ping; check_http
  process_results

  # exit code like Nagios: 0 = all OK, 2 = at least one critical check
  printf '%s\n' "${RESULTS[@]}" | grep -q '^CRIT' && exit 2
  exit 0
}

[[ "${BASH_SOURCE[0]}" == "$0" ]] && main "$@"
