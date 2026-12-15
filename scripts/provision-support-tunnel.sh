#!/bin/bash
# Remote support: the Chisel client that connects out to the support bastion, so that an
# administrator reaches this machine's SSH without any inbound port. Safe to run again.
#   S2_TUNNEL_URL=https://<edge host> S2_TUNNEL_FINGERPRINT=<server fingerprint> \
#   S2_TUNNEL_PORT=<device port> [S2_TUNNEL_MODE=on-demand|always] [S2_TUNNEL_HOURS=8] \
#   bash ~/s2-scripts/run.sh support-tunnel
# on-demand (default): off at boot. `sudo systemctl start chisel-client` opens it, it closes
#   by itself after S2_TUNNEL_HOURS, `sudo systemctl stop chisel-client` closes it at once.
# always: connected from boot. Only with the customer's written agreement.
# The credential is never a variable (it would show in `ps`): put it in
# ~/support-tunnel.env (mode 600, one line AUTH=<identity>:<secret>) first. This step moves
# it to /etc/chisel/client.env and deletes it. Without the file, the installed one is kept.
set -euo pipefail
V=1.12.0
MODE=${S2_TUNNEL_MODE:-on-demand}; HOURS=${S2_TUNNEL_HOURS:-8}
stop() { echo "STOP: $*"; exit 1; }
[[ "${S2_TUNNEL_URL:-}" =~ ^https://[a-z0-9.-]+$ ]] || stop "S2_TUNNEL_URL=https://<edge host> is missing or not valid"
[[ "${S2_TUNNEL_FINGERPRINT:-}" =~ ^[A-Za-z0-9+/]{43}=$ ]] || stop "S2_TUNNEL_FINGERPRINT is missing or not a Chisel fingerprint"
[[ "${S2_TUNNEL_PORT:-}" =~ ^[0-9]{4,5}$ ]] || stop "S2_TUNNEL_PORT=<device port on the bastion> is missing or not valid"
[[ "$HOURS" =~ ^[1-9][0-9]?$ ]] || stop "S2_TUNNEL_HOURS is a whole number from 1 to 99"
case "$MODE" in on-demand|always) ;; *) stop "S2_TUNNEL_MODE is on-demand or always";; esac

echo "=== chisel $V"
if [ "$(/usr/local/bin/chisel --version 2>/dev/null || true)" != "$V" ]; then
  case "$(uname -m)" in x86_64) A=linux_amd64;; aarch64) A=linux_arm64;; *) stop "no build for $(uname -m)";; esac
  T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
  U=https://github.com/jpillora/chisel/releases/download/v$V
  # the file keeps its release name: the checksum list names it
  curl -fsSL --output-dir "$T" -O "$U/chisel_${V}_$A.gz" -O "$U/chisel_${V}_checksums.txt"
  (cd "$T" && grep " [*]\?chisel_${V}_$A.gz$" "chisel_${V}_checksums.txt" | sha256sum -c -)
  gzip -dc "$T/chisel_${V}_$A.gz" > "$T/chisel"
  install -o root -g root -m 0755 "$T/chisel" /usr/local/bin/chisel
fi
echo "installed: $(/usr/local/bin/chisel --version)"

echo "=== service account and credential"
id chisel >/dev/null 2>&1 || useradd --system --home-dir /var/lib/chisel --create-home --shell /usr/sbin/nologin chisel
install -d -o root -g chisel -m 0750 /etc/chisel
IN=$(getent passwd "${SUDO_USER:-root}" | cut -d: -f6)/support-tunnel.env
if [ -f "$IN" ]; then
  [ "$(grep -cE '^AUTH=[a-z0-9-]+:[^[:space:]]{32,}$' "$IN")" = 1 ] && [ "$(grep -c '' "$IN")" = 1 ] \
    || stop "$IN must hold exactly one line AUTH=<identity>:<secret>"
  install -o root -g chisel -m 0640 "$IN" /etc/chisel/client.env
  rm -f "$IN"
fi
[ -s /etc/chisel/client.env ] || stop "no credential: $IN is missing"
echo "identity: $(sed -E 's/^AUTH=([^:]+):.*/\1/' /etc/chisel/client.env)"

echo "=== service, mode $MODE"
CMD="/usr/local/bin/chisel client --fingerprint $S2_TUNNEL_FINGERPRINT --keepalive 25s $S2_TUNNEL_URL R:127.0.0.1:$S2_TUNNEL_PORT:127.0.0.1:22"
if [ "$MODE" = always ]; then
  RUN="ExecStart=$CMD
Restart=always
RestartSec=5s"
else
  # No Restart=: it would start the hours again. The client reconnects by itself after a
  # network loss. timeout ends with 124, which is the planned end and not a failure.
  RUN="ExecStart=/usr/bin/timeout ${HOURS}h $CMD
SuccessExitStatus=124
Restart=no"
fi
cat > /etc/systemd/system/chisel-client.service <<UNIT
[Unit]
Description=Remote support tunnel (outbound Chisel client, $MODE)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=chisel
Group=chisel
EnvironmentFile=/etc/chisel/client.env
$RUN
NoNewPrivileges=true
PrivateTmp=true
PrivateDevices=true
ProtectSystem=strict
ProtectHome=true
ProtectKernelTunables=true
ProtectKernelModules=true
ProtectKernelLogs=true
ProtectControlGroups=true
ProtectClock=true
RestrictSUIDSGID=true
RestrictRealtime=true
LockPersonality=true
MemoryDenyWriteExecute=true
SystemCallArchitectures=native
RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX
CapabilityBoundingSet=
AmbientCapabilities=
UMask=0077

[Install]
WantedBy=multi-user.target
UNIT
systemd-analyze verify /etc/systemd/system/chisel-client.service
systemctl daemon-reload
if [ "$MODE" = always ]; then systemctl enable -q chisel-client; else systemctl disable -q chisel-client; fi

install -d -m 0755 /opt/customer-bastion-client
cat > /opt/customer-bastion-client/README.md <<DOC
# Remote support tunnel

This machine can open an outbound HTTPS connection to onprem.ai support
($S2_TUNNEL_URL, port 443). Through it, support reaches this machine's SSH.
Nothing listens for connections from outside, and no firewall port is opened.

Mode: $MODE$([ "$MODE" = always ] || echo " (off at boot, closes by itself after $HOURS hours)")

    sudo systemctl start chisel-client      # open
    sudo systemctl stop chisel-client       # close at once
    systemctl status chisel-client          # is it open?
    sudo journalctl -u chisel-client        # when it was open
    last -i                                 # who logged in

Credential: /etc/chisel/client.env (root only; never copy it).
DOC

echo "=== test: open, look, close"
SINCE=$(date '+%Y-%m-%d %H:%M:%S')
systemctl restart chisel-client
OK=0
for _ in $(seq 1 15); do
  sleep 2
  if journalctl -u chisel-client --since "$SINCE" --no-pager | grep -q ' Connected '; then OK=1; break; fi
done
journalctl -u chisel-client --since "$SINCE" --no-pager -o cat | tail -5
if ps -eo args | grep '[c]hisel client' | grep -q -- --auth; then echo "FAIL  the credential is on the command line"; OK=0; fi
if [ "$MODE" = on-demand ]; then systemctl stop chisel-client; fi
echo "now: $(systemctl is-active chisel-client || true), at boot: $(systemctl is-enabled chisel-client || true)"
[ $OK = 1 ] || { echo "=== FAILED: not connected (is the device registered on the bastion, and is outbound 443 open?)"; exit 1; }
echo "=== DONE"
