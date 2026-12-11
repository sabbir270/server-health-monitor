# server-health-monitor

A lightweight Bash health monitor for Linux servers. It runs every 5 minutes as a **systemd timer**,
checks system resources, services and the network, and sends a **Telegram or e-mail alert** when a
check fails – and again when it recovers.

```
$ ./monitor.sh -n
OK    cpu                                      load 0.05 on 2 cores
OK    memory                                   41% used
CRIT  disk:/                                   91% used (>= 85%)
OK    service:docker                           active
OK    port:22                                  listening
CRIT  port:80                                  nothing listening
OK    dns:github.com                           resolves
OK    ping:1.1.1.1                             4 ms
OK    http:http://localhost/health/            HTTP 200
```

## Checks
| Check | How | Alert when |
|---|---|---|
| CPU | `/proc/loadavg` ÷ `nproc` | load per core > `CPU_LOAD_WARN` |
| Memory | `free` (total − available) | ≥ `MEM_WARN` % |
| Disk | `df` on all real filesystems | ≥ `DISK_WARN` % |
| Services | `systemctl is-active` | service not running |
| Ports | `ss -tln` | port not listening |
| DNS | `getent hosts` | name does not resolve |
| Network | `ping` | unreachable or latency > `PING_MAX_MS` |
| HTTP | `curl` status code | not 2xx |

**No alert spam:** the last state of every check is stored in `STATE_DIR`; alerts are sent only on a
state change (OK → CRIT or CRIT → OK). The exit code is `0` when everything is OK and `2` when a check
is critical (Nagios-style), so it can also be used by other tools.

## Install
```bash
git clone https://github.com/sabbir270/server-health-monitor.git
cd server-health-monitor
bash monitor.sh -n -c monitor.conf.example   # dry run, no alerts
sudo bash install.sh                         # installs to /opt, config in /etc, enables the timer
sudo nano /etc/server-health-monitor/monitor.conf
systemctl list-timers server-health-monitor.timer
journalctl -u server-health-monitor.service -n 30
```

## Telegram alerts
1. Create a bot with **@BotFather** and copy the token
2. Send the bot any message, then open `https://api.telegram.org/bot<TOKEN>/getUpdates` and copy `chat.id`
3. Put both into `monitor.conf`

## Tests
```bash
bash tests/test_monitor.sh     # unit tests with mocked system commands
shellcheck -x monitor.sh install.sh tests/test_monitor.sh
```
GitHub Actions runs ShellCheck, the unit tests and a dry-run smoke test on every push.

## Files
```
monitor.sh               the monitor
monitor.conf.example     configuration template
install.sh               installs files, systemd units and logrotate config
systemd/                 .service (oneshot) + .timer (every 5 min)
logrotate/               weekly log rotation
tests/test_monitor.sh    unit tests
```
