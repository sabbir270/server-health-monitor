#!/usr/bin/env bash
# Install the monitor as a systemd timer.   Usage: sudo ./install.sh
set -euo pipefail

[[ $EUID -eq 0 ]] || { echo "Please run with sudo"; exit 1; }
cd "$(dirname "$0")"

install -d /opt/server-health-monitor /etc/server-health-monitor /var/lib/server-health-monitor
install -m 0755 monitor.sh /opt/server-health-monitor/monitor.sh
if [[ ! -f /etc/server-health-monitor/monitor.conf ]]; then
  install -m 0600 monitor.conf.example /etc/server-health-monitor/monitor.conf   # 0600: contains the bot token
fi
install -m 0644 systemd/server-health-monitor.service systemd/server-health-monitor.timer /etc/systemd/system/
install -m 0644 logrotate/server-health-monitor /etc/logrotate.d/server-health-monitor

systemctl daemon-reload
systemctl enable --now server-health-monitor.timer

echo "Installed. Edit /etc/server-health-monitor/monitor.conf, then check with:"
echo "  systemctl list-timers server-health-monitor.timer"
echo "  journalctl -u server-health-monitor.service -n 30"
