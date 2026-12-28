#!/bin/bash
# s2-server 04-provisioning.md Phase 7, "Two ports, one address", Rocky Linux 10:
# both Ethernet ports as one active-backup bond (bond0) with a fixed address, the ports
# named lan10g and lan2g5 by their permanent MAC. Run it through run.sh, with the address
# in S2_ variables:
#   S2_ADDRESS=<host address>/<prefix length> S2_GATEWAY=<gateway> [S2_DNS=<dns server>[,<dns server>]] \
#     bash ~/s2-scripts/run.sh bond
# Two runs, one reboot between them, and the network never drops while the script runs:
#   first run   (ports still have the installer's names): writes the names and the bond's
#               profiles. The active profiles stay untouched until the reboot.
#               Then reboot.
#   second run  (ports are named, no variables needed): removes the installer's profiles
#               and checks the bond.
# On a machine that already has the bond, a run with S2_ variables changes its address,
# gateway and DNS servers at once, without a reboot (an SSH session on the old address
# drops; the shared tmux session keeps running).
# The way back: run.sh bond-undo. Safe to run again.
set -euo pipefail
ADDRESS=${S2_ADDRESS:-}; GATEWAY=${S2_GATEWAY:-}; DNS=${S2_DNS:-}
BACKUP=/root/nm-connections-before-bond
command -v nmcli >/dev/null || { echo "STOP: nmcli not found (NetworkManager is not installed)"; exit 1; }
command -v ethtool >/dev/null || dnf -y -q install ethtool
command -v python3 >/dev/null || dnf -y -q install python3

if [ -n "$ADDRESS$GATEWAY$DNS" ]; then
  [ -n "$ADDRESS" ] && [ -n "$GATEWAY" ] || { echo "STOP: give both S2_ADDRESS=<host address>/<prefix length> and S2_GATEWAY=<gateway>"; exit 1; }
  python3 - "$ADDRESS" "$GATEWAY" "$DNS" <<'PY' || exit 1
import ipaddress, sys
address, gateway, dns = sys.argv[1:4]
try:
    if "/" not in address: raise ValueError("S2_ADDRESS needs a prefix length, for example /24")
    i = ipaddress.IPv4Interface(address); g = ipaddress.IPv4Address(gateway)
    for d in filter(None, dns.split(",")): ipaddress.IPv4Address(d)
    n = i.network
    if n.prefixlen < 31 and i.ip in (n.network_address, n.broadcast_address): raise ValueError(f"{i.ip} is the network or broadcast address of {n}")
    if g not in n: raise ValueError(f"the gateway {g} is not inside {n}")
    if g == i.ip: raise ValueError("the gateway equals the host address")
except ValueError as e:
    print(f"STOP: {e}"); sys.exit(1)
PY
fi

ports_by_driver() {   # prints the names of the Ethernet ports with this driver
  local n
  for n in /sys/class/net/*; do
    [ -e "$n/device/driver" ] || continue
    [ "$(basename "$(readlink "$n/device/driver")")" = "$1" ] && basename "$n"
  done
  return 0
}
one_port() {          # the single port of a driver, or stop
  local found; mapfile -t found < <(ports_by_driver "$1")
  [ "${#found[@]}" = 1 ] || { echo "STOP: expected exactly one $2 port (driver $1), found ${#found[@]}: ${found[*]:-none}" >&2; exit 1; }
  echo "${found[0]}"
}
P10=$(one_port atlantic "10 GbE"); P25=$(one_port igc "2.5 GbE")
M10=$(ethtool -P "$P10" | awk '{print tolower($3)}'); M25=$(ethtool -P "$P25" | awk '{print tolower($3)}')
[[ "$M10" =~ ^([0-9a-f]{2}:){5}[0-9a-f]{2}$ ]] && [[ "$M25" =~ ^([0-9a-f]{2}:){5}[0-9a-f]{2}$ ]] || { echo "STOP: could not read the ports' permanent MAC addresses ($P10: $M10, $P25: $M25)"; exit 1; }
echo "=== ports: 10 GbE $P10 ($M10), 2.5 GbE $P25 ($M25)"

has_profile() { nmcli -t -f NAME connection show | grep -qx "$1"; }
other_ethernet_profiles() {   # UUIDs of the saved Ethernet profiles that are not the bond's or the IPMI card's USB link
  # Saved profiles only (/etc). The profiles NetworkManager makes by itself for a port without
  # one ("Wired connection 1", in /run) are gone at the next boot; changing one would save it.
  nmcli -t -f UUID,TYPE,FILENAME,NAME connection show | awk -F: '$2 == "802-3-ethernet" && $3 ~ "^/etc/" && $4 != "lan10g" && $4 != "lan2g5" && $4 != "bmc-usb" {print $1}'
}
bond_settings() {
  nmcli connection modify bond0 ipv4.method manual ipv4.addresses "$ADDRESS" ipv4.gateway "$GATEWAY" ipv4.dns "$DNS" ipv6.method disabled
}

if [ "$P10" != lan10g ] || [ "$P25" != lan2g5 ]; then
  # ---- first run: the ports still have the installer's names
  [ -n "$ADDRESS" ] || { echo "STOP: first run on this machine: give S2_ADDRESS=<host address>/<prefix length> and S2_GATEWAY=<gateway>"; exit 1; }
  if [ ! -d "$BACKUP" ]; then cp -a /etc/NetworkManager/system-connections "$BACKUP"; echo "=== installer's profiles kept in $BACKUP"; fi
  printf '[Match]\nPermanentMACAddress=%s\n[Link]\nName=lan10g\n' "$M10" > /etc/systemd/network/10-lan10g.link
  printf '[Match]\nPermanentMACAddress=%s\n[Link]\nName=lan2g5\n' "$M25" > /etc/systemd/network/10-lan2g5.link
  echo "=== port names written; rebuilding the initramfs of every kernel (about a minute)"
  dracut -f --regenerate-all
  for p in lan10g lan2g5 bond0; do if has_profile "$p"; then nmcli connection delete "$p" >/dev/null; fi; done
  nmcli connection add type bond con-name bond0 ifname bond0 \
    bond.options "mode=active-backup,primary=lan10g,miimon=100" \
    ipv4.method manual ipv4.addresses "$ADDRESS" ipv4.gateway "$GATEWAY" ipv6.method disabled >/dev/null
  bond_settings
  # Without ports the bond would come up empty at once; it starts with its ports at the next boot.
  nmcli connection down bond0 >/dev/null 2>&1 || true
  nmcli connection add type ethernet port-type bond controller bond0 \
    con-name lan10g ifname lan10g ethernet.mac-address "$M10" >/dev/null
  nmcli connection add type ethernet port-type bond controller bond0 \
    con-name lan2g5 ifname lan2g5 ethernet.mac-address "$M25" >/dev/null
  # The active profiles stay as they are until the reboot (no dropped session). Saved
  # profiles of the installer are switched off for the next boot, so they cannot take a
  # port from the bond; the second run removes them.
  for u in $(other_ethernet_profiles); do nmcli connection modify "$u" connection.autoconnect no; done
  echo "=== profiles"
  nmcli -f NAME,TYPE,DEVICE,AUTOCONNECT connection show
  echo "=== PREPARED: bond0 $ADDRESS, gateway $GATEWAY, DNS ${DNS:-none}"
  echo "=== NEXT: reboot. The machine comes back on the new address only. Then run this step again (no variables) to finish and check."
  exit 0
fi

# ---- the ports are named: the bond exists or comes up now
has_profile bond0 || { echo "STOP: the ports are named lan10g and lan2g5 but there is no bond0 profile. Run run.sh bond-undo, reboot and start again."; exit 1; }
if [ -n "$ADDRESS" ]; then
  echo "=== setting bond0 to $ADDRESS, gateway $GATEWAY, DNS ${DNS:-none}"
  bond_settings
  nmcli connection up bond0 >/dev/null
  sleep 3
  # A running inference node keeps dialing the old address for its API gateway tunnel, so
  # its models answer 503 (platform issue 250); a restart makes it take the new one.
  if [ "$(systemctl is-active onprem-ai-inference-node 2>/dev/null)" = active ]; then
    systemctl restart onprem-ai-inference-node
    echo "inference node restarted, so its API gateway tunnel takes the new address"
  fi
fi
for u in $(other_ethernet_profiles); do
  echo "removing the installer's profile: $(nmcli -g connection.id connection show "$u")"
  nmcli connection delete "$u" >/dev/null
done

echo "=== check"
fail=0
ip -br addr show bond0
grep -E 'Currently Active Slave|Slave Interface|MII Status' /proc/net/bonding/bond0 || { echo "STOP: bond0 is not up"; exit 1; }
ACTIVE=$(awk -F': ' '/Currently Active Slave/{print $2}' /proc/net/bonding/bond0)
[ -n "$ACTIVE" ] && [ "$ACTIVE" != None ] || { echo "FAIL: bond0 has no active port (no cable on either port)"; fail=1; }
awk -F': ' '/Slave Interface/{i=$2} /MII Status/ && i{print i, $2; i=""}' /proc/net/bonding/bond0 | while read -r p s; do
  [ "$s" = up ] || echo "INFO: $p has no link (cable or switch port): no redundancy until it is cabled"
done
ROUTES=$(ip route show default)
echo "default route: ${ROUTES:-none}"
if [ "$(echo "$ROUTES" | grep -c .)" != 1 ] || [[ "$ROUTES" != *" dev bond0 "* ]]; then echo "FAIL: the default route is not on bond0 only"; fail=1; fi
GW=$(echo "$ROUTES" | awk '/ via /{print $3; exit}')
if [ -n "$GW" ] && ping -c 2 -W 2 "$GW" >/dev/null 2>&1; then echo "gateway $GW answers"; else echo "FAIL: the gateway ${GW:-(none)} does not answer"; fail=1; fi
echo "DNS servers: $(nmcli -g IP4.DNS device show bond0 | tr '\n' ' ')"
[ "$fail" = 0 ] || { echo "=== FAILED: see the FAIL lines above"; exit 1; }
echo "=== DONE"
