#!/usr/bin/env bash
# Unit tests for monitor.sh. External commands are replaced with fake functions,
# so the tests give the same result on any machine.   Run: bash tests/test_monitor.sh
set -u
# Test variables are read by the sourced functions; the fakes are called indirectly.
# shellcheck disable=SC2034,SC2329
cd "$(dirname "$0")/.." || exit 1
# shellcheck source=monitor.sh
source ./monitor.sh

PASS=0; FAIL=0
assert_contains() {  # assert_contains NAME EXPECTED
  if printf '%s\n' "${RESULTS[@]}" | grep -qF -- "$2"; then
    PASS=$((PASS + 1)); echo "ok   - $1"
  else
    FAIL=$((FAIL + 1)); echo "FAIL - $1 (expected '$2', got: ${RESULTS[*]})"
  fi
}
reset() { RESULTS=(); }

# --- memory ---
free() { printf '              total used free shared buff/cache available\nMem: 1000 900 50 0 50 50\n'; }
reset; MEM_WARN=90; check_memory; assert_contains "memory critical at 95%" "CRIT|memory|95% used"
free() { printf '              total used free shared buff/cache available\nMem: 1000 300 500 0 200 700\n'; }
reset; check_memory; assert_contains "memory ok at 30%" "OK|memory|30% used"

# --- disk ---
df() { printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\n/dev/sda1 100 91 9 91%% /\n/dev/sdb1 100 10 90 10%% /data\n'; }
reset; DISK_WARN=85; check_disk
assert_contains "disk / critical" "CRIT|disk:/|91% used"
assert_contains "disk /data ok" "OK|disk:/data|10% used"

# --- ports ---
ss() { printf 'LISTEN 0 4096 0.0.0.0:22 0.0.0.0:*\nLISTEN 0 511 [::]:80 [::]:*\n'; }
reset; PORTS="22 80 443"; check_ports
assert_contains "port 22 listening" "OK|port:22"
assert_contains "port 80 listening (IPv6)" "OK|port:80"
assert_contains "port 443 missing" "CRIT|port:443"

# --- services ---
systemctl() { [[ "$3" == "nginx" ]]; }
reset; SERVICES="nginx docker"; check_services
assert_contains "nginx active" "OK|service:nginx"
assert_contains "docker down" "CRIT|service:docker"

# --- state changes: alert only once ---
send_alert() { ALERTS=$((ALERTS + 1)); }
ALERTS=0; STATE_DIR="$(mktemp -d)"; LOG_FILE=/dev/null; DRY_RUN=0
RESULTS=("CRIT|disk:/|91% used"); process_results >/dev/null
RESULTS=("CRIT|disk:/|92% used"); process_results >/dev/null
RESULTS=("OK|disk:/|40% used");   process_results >/dev/null
if [[ $ALERTS -eq 2 ]]; then PASS=$((PASS + 1)); echo "ok   - alerts on change only (CRIT, then recovery)"
else FAIL=$((FAIL + 1)); echo "FAIL - expected 2 alerts, got $ALERTS"; fi

echo; echo "$PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]]
