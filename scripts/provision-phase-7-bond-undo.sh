#!/bin/bash
# s2-server 04-provisioning.md Phase 7, "Two ports, one address", Rocky Linux 10: the way
# back from run.sh bond. Removes the bond's profiles and the ports' names, puts back the
# saved profiles as they were before the first bond run, and gives both ports a DHCP
# profile matched by MAC, so the machine is reachable again whatever the installer left.
# Meant for the BMC's remote console, when the machine does not answer on its new address:
#   bash ~/s2-scripts/run.sh bond-undo        # then reboot
# The ports get their installer names back at the reboot and ask for an address by DHCP.
set -euo pipefail
BACKUP=/root/nm-connections-before-bond
command -v nmcli >/dev/null || { echo "STOP: nmcli not found (NetworkManager is not installed)"; exit 1; }
command -v ethtool >/dev/null || { echo "STOP: ethtool not found"; exit 1; }
[ -d "$BACKUP" ] || { echo "STOP: $BACKUP not found: this machine has not run the bond step, nothing to undo"; exit 1; }
for p in lan10g lan2g5 bond0; do
  if nmcli -t -f NAME connection show | grep -qx "$p"; then echo "removing profile: $p"; nmcli connection delete "$p" >/dev/null; fi
done
rm -f /etc/systemd/network/10-lan10g.link /etc/systemd/network/10-lan2g5.link
cp -a "$BACKUP"/. /etc/NetworkManager/system-connections/
nmcli connection reload
for d in atlantic igc; do
  for n in /sys/class/net/*; do
    [ -e "$n/device/driver" ] && [ "$(basename "$(readlink "$n/device/driver")")" = "$d" ] || continue
    MAC=$(ethtool -P "$(basename "$n")" | awk '{print tolower($3)}')
    if nmcli -t -f NAME connection show | grep -qx "undo-dhcp-$d"; then nmcli connection delete "undo-dhcp-$d" >/dev/null; fi
    nmcli connection add type ethernet con-name "undo-dhcp-$d" ethernet.mac-address "$MAC" \
      ipv4.method auto ipv6.method disabled connection.autoconnect yes >/dev/null
    echo "DHCP profile undo-dhcp-$d for $MAC"
  done
done
echo "=== port names removed; rebuilding the initramfs of every kernel (about a minute)"
dracut -f --regenerate-all
echo "=== profiles"
nmcli -f NAME,TYPE,DEVICE,AUTOCONNECT connection show
echo "=== UNDONE. NEXT: reboot. The ports come back with the installer's names and ask for an address by DHCP."
