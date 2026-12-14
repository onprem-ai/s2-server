#!/bin/bash
# s2-server 04-provisioning.md Phase 7, "The IPMI card's USB link", Rocky Linux 10:
# the card's USB network link gets a fixed link-local address and no route, matched by
# its driver, so it never asks for DHCP at boot (a minute's delay) and never carries the
# default route. Matched by its driver (cdc_ether). Touches no other port. Safe to run again.
set -euo pipefail
command -v nmcli >/dev/null || { echo "STOP: nmcli not found (NetworkManager is not installed)"; exit 1; }
DEVS=()
for n in /sys/class/net/en*; do
  [ -e "$n/device/driver" ] || continue
  [ "$(basename "$(readlink "$n/device/driver")")" = cdc_ether ] && DEVS+=("$(basename "$n")")
done
[ "${#DEVS[@]}" = 1 ] || { echo "STOP: expected exactly one USB network link (driver cdc_ether), found ${#DEVS[@]}: ${DEVS[*]:-none}. No IPMI card, or another USB network adapter is plugged in."; exit 1; }
DEV=${DEVS[0]}; MAC=$(cat "/sys/class/net/$DEV/address")
echo "=== the card's USB link: $DEV"
# Remove every other profile of this link: the installer's, by device, by name or by MAC.
nmcli -t -f UUID,NAME connection show | while IFS=: read -r U N; do
  [ "$N" = bmc-usb ] && continue
  IF=$(nmcli -g connection.interface-name connection show "$U" 2>/dev/null || true)
  M=$(nmcli -g 802-3-ethernet.mac-address connection show "$U" 2>/dev/null | tr -d '\\' | tr 'A-F' 'a-f' || true)
  ACT=$(nmcli -g GENERAL.DEVICES connection show "$U" 2>/dev/null || true)
  if [ "$IF" = "$DEV" ] || [ "$M" = "$MAC" ] || [ "$ACT" = "$DEV" ] || [[ "$IF" =~ ^en.*u[0-9]+u[0-9]+c[0-9]+$ ]]; then
    echo "removing profile: $N"; nmcli connection delete "$U" >/dev/null
  fi
done
# Match by driver, not by MAC or name: the card gives this link a new random MAC every time
# the card itself restarts (after a power loss, a card reset or a firmware update), and the
# name follows the PCIe layout. It is the only cdc_ether device in the machine (checked above).
nmcli -t -f NAME connection show | grep -qx bmc-usb && nmcli connection delete bmc-usb >/dev/null
nmcli connection add type ethernet con-name bmc-usb match.driver cdc_ether \
  ipv4.method manual ipv4.addresses 169.254.0.18/16 ipv4.never-default yes \
  ipv6.method disabled connection.autoconnect yes >/dev/null
nmcli connection up bmc-usb ifname "$DEV" >/dev/null
echo "=== check"
ip -br addr show "$DEV"
if ip route show default | grep -q " dev $DEV"; then echo "STOP: a default route still points to $DEV"; exit 1; fi
echo "default route: $(ip route show default | head -1)"
if ping -c 2 -W 2 169.254.0.17 >/dev/null 2>&1; then echo "card answers on the USB link"
else echo "INFO: the card does not answer on the USB link (card starting, or its host interface is off)"; fi
echo "=== DONE"
