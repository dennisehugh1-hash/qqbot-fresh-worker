#!/usr/bin/env bash
# Idempotent launcher for the QQ bot stack.
# Starts whatever is down; safe to run repeatedly. Logs to logs/supervise.log.
#   /etc/machine-id is restored from a home backup only when QQ is not
#   up, because a replaced host gets a random id and the platform sees
#   a new device with an old token and drops the session to QR wait.
#   Never pass -q (quick login) to QQ: the token is dead on essentially
#   every QQ restart, and a failed -q drags the login page into SMS
#   verification and poisons the QR endpoint until QQ fully restarts.
set -u
BASE="$HOME/workspace/qqbot"
LOG="$BASE/logs/supervise.log"
ts() { date '+%F %T'; }
say() { echo "[$(ts)] $*" >> "$LOG"; }

port_up() { (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null && exec 3>&- 3<&-; }

# Services are supervised by systemd (PID 1), NOT spawned from this
# script's process tree: processes launched inside a short-lived worker
# run are reaped silently when that run ends, even under setsid.
# Unit masters live in $BASE/systemd/ (persistent home); the system
# directory is wiped on host replacement, so re-install whenever missing
# or outdated and let systemd (Restart=always) own the processes.
ensure_unit() {
  local name="$1"
  if [ -f "$BASE/systemd/$name.service" ] && ! cmp -s "$BASE/systemd/$name.service" "/etc/systemd/system/$name.service" 2>/dev/null; then
    cp "$BASE/systemd/$name.service" "/etc/systemd/system/$name.service" 2>/dev/null && systemctl daemon-reload 2>/dev/null
    systemctl enable "$name" >/dev/null 2>&1
  fi
}

# 0) Device identity: QQ's machine id IS /etc/machine-id verbatim.
# The system directory is wiped on host replacement but home persists,
# so a new host gets a new random machine id. Fix: restore the backed-up
# machine id from home BEFORE QQ starts, so QQ presents the old device
# identity. Backup lives at $BASE/backups/machine-id.baseline (mode 0600,
# created from the registered value right after the first login).
# Safety: never overwrite a live system while QQ is already up (port 6099
# listening) - in that case log and leave it; the restore happens on the
# next QQ-down start (i.e. after a host replacement).
restore_machine_id() {
  local backup="$BASE/backups/machine-id.baseline"
  if [ ! -f "$backup" ]; then say "machine-id backup missing - skipping restore"; return 0; fi
  if [ -f /etc/machine-id ] && cmp -s "$backup" /etc/machine-id; then
    say "machine-id ok (matches backup)"; return 0
  fi
  if port_up 6099; then
    say "machine-id differs but qq already up - NOT overwriting live system"
    return 0
  fi
  if cp "$backup" /etc/machine-id 2>/dev/null; then
    chmod 644 /etc/machine-id 2>/dev/null
    say "machine-id restored from home backup (host replacement)"
  else
    say "machine-id restore FAILED (no write to /etc)"
  fi
}
restore_machine_id

# 1) Bridge (port 6198)
if port_up 6198; then say "bridge ok"; else
  ensure_unit qqbot-bridge
  if systemctl start qqbot-bridge 2>/dev/null; then say "bridge started (systemd)"; else
    (setsid python3 "$BASE/bridge/bridge.py" >> "$BASE/logs/bridge.log" 2>&1 < /dev/null &)
    say "bridge started (setsid fallback)"
  fi
fi

# 2) AstrBot panel (port 6185)
if port_up 6185; then say "astrbot ok"; else
  ensure_unit qqbot-astrbot
  if systemctl start qqbot-astrbot 2>/dev/null; then say "astrbot started (systemd)"; else
    (cd "$BASE" && setsid ./venv/bin/astrbot run >> "$BASE/logs/astrbot-run.log" 2>&1 < /dev/null &)
    say "astrbot started (setsid fallback)"
  fi
fi

# 3) QQ / NapCat (WebUI port 6099 + OneBot API 3000)
# QQ is held by systemd (qqbot-qq.service) in a permanent clean QR wait.
# A QQ started from any worker run dies when that run ends, so only a
# PID-1 service keeps the clean wait alive. The unit NEVER uses -q.
if port_up 6099; then say "qq ok"; else
  ensure_unit qqbot-qq
  if systemctl is-active -q qqbot-qq 2>/dev/null; then
    say "qq service active but 6099 down (booting or clean-wait) - leaving alone"
  elif systemctl start qqbot-qq 2>/dev/null; then
    say "qq started (systemd clean wait, no -q)"
  elif [ -x "$HOME/Napcat/opt/QQ/qq" ]; then
    # Non-systemd fallback only; a worker-started QQ will not survive run end.
    # Clean wait (no -q, no account argument). LD_PRELOAD blocks QQ's
    # official auto-update check (see scripts/block-qqpatch.c).
    (LD_PRELOAD="$BASE/block-qqpatch.so" setsid xvfb-run -a "$HOME/Napcat/opt/QQ/qq" --no-sandbox >> "$BASE/logs/napcat-run.log" 2>&1 < /dev/null &)
    say "qq started (setsid fallback, clean wait, no -q)"
  else
    say "qq MISSING: NapCat install not found"
  fi
fi
