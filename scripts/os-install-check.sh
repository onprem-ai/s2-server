#!/bin/bash
# 04 Provisioning, Phase 1: check that the operating system was installed the way the
# kickstart (scripts/kickstart/) installs it. Run right after the first boot, before
# Phase 2:  bash ~/s2-scripts/run.sh os-install-check
# Every line prints PASS, FAIL or INFO with the value it saw. Exit code = number of FAILs.
# Reads only; changes nothing. Rocky Linux 10 only.
[ "$(id -u)" = 0 ] || { echo "Run as root (through run.sh): several checks read root-only state."; exit 99; }
fail=0
pass() { printf 'PASS  %-38s %s\n' "$1" "$2"; }
bad()  { printf 'FAIL  %-38s %s\n' "$1" "$2"; fail=$((fail+1)); }
info() { printf 'INFO  %-38s %s\n' "$1" "$2"; }
chk()  { if eval "$2"; then pass "$1" "$3"; else bad "$1" "$3"; fi; }
for tool in lsblk findmnt awk grep rpm systemctl getenforce firewall-cmd blkid cryptsetup; do
  command -v "$tool" >/dev/null || { echo "STOP: '$tool' is not installed; this is not a Rocky Linux 10 minimal install."; exit 98; }
done
. /etc/os-release

# How it was installed: the kickstart's %post writes this file.
M=/etc/onprem-ai/os-install
if [ -r "$M" ]; then
  info "install record" "$(tr '\n' ' ' < "$M")"
  chk "installed by the kickstart" 'grep -qx "method=kickstart" "$M"' ""
  LAYOUT=$(sed -n 's/^layout=//p' "$M")
else
  bad "install record $M" "missing: not installed by scripts/os-kickstart.sh; the checks below still run"
  if grep -E '^md' /proc/mdstat | grep -q raid0; then LAYOUT=raid0; else LAYOUT=raid1; fi
fi

chk "Rocky Linux 10" '[ "$ID" = rocky ] && [ "${VERSION_ID%%.*}" = 10 ]' "$PRETTY_NAME"
chk "booted in UEFI mode" '[ -d /sys/firmware/efi ]' ""
H=$(hostnamectl --static 2>/dev/null)
chk "host name set" '[ -n "$H" ] && [[ "$H" != localhost* ]]' "$H"

# Accounts
R=$(passwd -S root 2>/dev/null | awk '{print $2}')
chk "root has no password (locked)" '[ "$R" = L ] || [ "$R" = LK ]' "passwd -S root: $R"
chk "user ops in group wheel" 'id -nG ops 2>/dev/null | tr " " "\n" | grep -qx wheel' "$(id -nG ops 2>&1)"
O=$(passwd -S ops 2>/dev/null | awk '{print $2}')
chk "user ops has a password" '[ "$O" = P ] || [ "$O" = PS ]' "passwd -S ops: $O"
P=$(grep -rhiE '^\s*PermitRootLogin\s+yes' /etc/ssh/sshd_config /etc/ssh/sshd_config.d/ 2>/dev/null | head -1)
chk "no installer file allows root over SSH" '[ -z "$P" ]' "$P"
S=$(sshd -T 2>/dev/null | awk '/^permitrootlogin /{print $2}')
chk "sshd: no root login" '[ "$S" = no ]' "permitrootlogin $S"
if [ -s /home/ops/.ssh/authorized_keys ]; then info "ops SSH keys" "$(grep -c . /home/ops/.ssh/authorized_keys) in authorized_keys"
else info "ops SSH keys" "none yet: add one with ssh-copy-id"; fi

# System
chk "SELinux enforcing" '[ "$(getenforce)" = Enforcing ]' "$(getenforce)"
chk "firewalld running" '[ "$(systemctl is-active firewalld)" = active ]' "$(systemctl is-active firewalld)"
S=$(firewall-cmd --list-services 2>/dev/null)
chk "firewall allows ssh" '[[ " $S " == *" ssh "* ]]' "services: $S"
chk "firewall: Cockpit port not open" '[[ " $S " != *" cockpit "* ]]' "services: $S"
chk "sshd running" '[ "$(systemctl is-active sshd)" = active ]' "$(systemctl is-active sshd)"
chk "no desktop (text login)" '[ "$(systemctl get-default)" = multi-user.target ]' "$(systemctl get-default)"
X=$(rpm -q gdm gnome-shell cockpit podman 2>/dev/null | grep -v 'not installed' | tr '\n' ' ')
chk "no desktop, Cockpit or Podman packages" '[ -z "$X" ]' "$X"
chk "hardware clock kept in UTC" '[ "$(timedatectl show -p LocalRTC --value)" = no ]' "LocalRTC=$(timedatectl show -p LocalRTC --value)"
info "time zone" "$(timedatectl show -p Timezone --value)"

# Disks
N=$(lsblk -dno NAME,TYPE | awk '$2 == "disk" && $1 ~ /^nvme/' | wc -l)
chk "two NVMe disks" '[ "$N" = 2 ]' "$N"
src() { findmnt -no SOURCE "$1" 2>/dev/null; }
md() { # the md array under a mount point's device, or nothing
  lsblk -sno KNAME,TYPE "$(src "$1")" 2>/dev/null | awk '$2 ~ /^raid/ {print $1; exit}'; }
level() { # RAID level under a mount point, or "none"
  local d; d=$(src "$1"); [ -n "$d" ] || { echo "not mounted"; return; }
  local a; a=$(md "$1"); if [ -n "$a" ]; then cat "/sys/block/$a/md/level"; else echo none; fi; }
gib() { lsblk -bdno SIZE "$(src "$1")" 2>/dev/null | awk '{printf "%.1f", $1/1073741824}'; }
members() { # the disks under a mount point: the array's members, or the partition's disk
  local a p; a=$(md "$1")
  if [ -n "$a" ]; then for p in /sys/block/"$a"/slaves/*; do lsblk -dno PKNAME "/dev/${p##*/}"; done
  else lsblk -sno KNAME,TYPE "$(src "$1")" 2>/dev/null | awk '$2 == "disk" {print $1}'; fi | sort -u | tr '\n' ' '; }
info "layout expected" "$LAYOUT"
if [ "$LAYOUT" = raid0 ]; then
  chk "/ on RAID 0" '[ "$(level /)" = raid0 ]' "$(level /)"
  chk "/ uses both NVMe disks" '[ "$(members /)" = "nvme0n1 nvme1n1 " ]' "$(members /)"
  chk "/boot on the first disk, no RAID" '[ "$(level /boot)" = none ] && [ "$(members /boot)" = "nvme0n1 " ]' "$(level /boot), $(members /boot)"
  chk "/boot/efi on the first disk, no RAID" '[ "$(level /boot/efi)" = none ] && [ "$(members /boot/efi)" = "nvme0n1 " ]' "$(level /boot/efi), $(members /boot/efi)"
  chk "RAID 0 marked as on purpose" '[ -f /etc/onprem-ai/raid0-compute-only ]' "/etc/onprem-ai/raid0-compute-only"
else
  for m in / /boot /boot/efi; do
    chk "$m on RAID 1" '[ "$(level $m)" = raid1 ]' "$(level $m)"
    chk "$m uses both NVMe disks" '[ "$(members $m)" = "nvme0n1 nvme1n1 " ]' "$(members $m)"
  done
  U=$(grep -oE '\[[U_]+\]' /proc/mdstat | tr '\n' ' ')
  chk "RAID members all up" '! grep -q _ <<<"$U"' "$U"
  if grep -qE 'resync|recovery' /proc/mdstat; then info "RAID sync" "still running: $(grep -oE '(resync|recovery) *= *[0-9.]+%' /proc/mdstat | head -1); normal after an install"; fi
fi
chk "/boot/efi about 1 GB" 'awk -v g="$(gib /boot/efi)" "BEGIN{exit !(g>=0.9 && g<=1.1)}"' "$(gib /boot/efi) GiB"
chk "/boot about 2 GB" 'awk -v g="$(gib /boot)" "BEGIN{exit !(g>=1.9 && g<=2.1)}"' "$(gib /boot) GiB"
chk "/boot/efi is FAT" '[ "$(findmnt -no FSTYPE /boot/efi)" = vfat ]' "$(findmnt -no FSTYPE /boot/efi)"
# Encryption: LVM sits on one LUKS2 device on the large array, and the TPM unlocks it.
LUKS=$(lsblk -sno KNAME,FSTYPE "$(src /)" 2>/dev/null | awk '$2 == "crypto_LUKS" {print "/dev/"$1; exit}')
chk "/ on an encrypted device (LUKS2)" '[ -n "$LUKS" ] && cryptsetup isLuks --type luks2 "$LUKS"' "${LUKS:-none}"
chk "one encrypted device" '[ "$(blkid -t TYPE=crypto_LUKS -o device | grep -c .)" = 1 ]' "$(blkid -t TYPE=crypto_LUKS -o device | tr '\n' ' ')"
chk "/boot and /boot/efi not encrypted" '! lsblk -sno FSTYPE "$(src /boot)" "$(src /boot/efi)" | grep -qx crypto_LUKS' ""
SWD=$(swapon --show=NAME --noheadings 2>/dev/null | head -1)
chk "swap on the encrypted device" '[ -n "$SWD" ] && lsblk -sno FSTYPE "$SWD" | grep -qx crypto_LUKS' "$SWD"
chk "TPM 2.0 present" '[ "$(cat /sys/class/tpm/tpm0/tpm_version_major 2>/dev/null)" = 2 ]' "tpm_version_major: $(cat /sys/class/tpm/tpm0/tpm_version_major 2>/dev/null)"
B=''; [ -n "$LUKS" ] && command -v clevis >/dev/null && B=$(clevis luks list -d "$LUKS" 2>/dev/null | tr '\n' ' ')
chk "disks bound to the TPM (PCR 7)" 'grep -q "tpm2.*\"pcr_ids\":\"7\"" <<<"$B"' "$B"
K=''; [ -n "$LUKS" ] && K=$(cryptsetup luksDump "$LUKS" 2>/dev/null | awk '/^Keyslots:/{f=1; next} /^[A-Z]/{f=0} f && /^  [0-9]+: /{n++} END{print n+0}')
if [ "$K" = 2 ]; then info "key slots" "2: after run.sh disk-encryption these are the recovery passphrase and the TPM"
else info "key slots" "$K: run.sh disk-encryption sets the recovery passphrase and removes the install passphrase (04 Phase 1)"; fi
chk "/ is XFS on LVM" '[ "$(findmnt -no FSTYPE /)" = xfs ] && lsblk -sno TYPE "$(src /)" | grep -qx lvm' "$(findmnt -no FSTYPE /) on $(src /)"
info "/ size" "$(gib /) GiB"
SW=$(swapon --show=NAME,SIZE --noheadings 2>/dev/null | tr -s ' ' | tr '\n' ' ')
chk "swap active" '[ -n "$SW" ]' "$SW"
info "array list" "$(awk '/^md/{print $1": "$4}' /proc/mdstat | tr '\n' ' ')"

# Secure Boot on stops the NVIDIA module of Phase 3 from loading (03 Bring-up, section 5).
SB=$(mokutil --sb-state 2>/dev/null | head -1)
case "$SB" in
  *enabled*) info "Secure Boot" "enabled: before Phase 3 set Boot, Secure Boot, OS Type to 'Other OS' (03 section 5), or take the MOK route (03)";;
  *) info "Secure Boot" "${SB:-state not readable (mokutil missing)}";;
esac

# Units that failed at start. Until Phase 7 ("The IPMI card's USB link") gives the card's
# USB network link a fixed address, the installer's profile tries DHCP on it at every
# boot and NetworkManager-wait-online gives up after a minute: expected at this point.
F=$(systemctl --failed --no-legend --plain 2>/dev/null | awk '{print $1}' | tr '\n' ' ')
# With RAID 0 only, mdadm's monitor has no redundant array to watch and exits at once, so
# mdmonitor counts as failed: a consequence of RAID 0, as in host-checks.sh.
SKIP='^NetworkManager-wait-online.service$'; [ "$LAYOUT" = raid0 ] && SKIP="$SKIP|^mdmonitor.service$"
OTHER=$(tr ' ' '\n' <<<"$F" | grep -v -e '^$' | grep -vE "$SKIP" | tr '\n' ' ')
chk "no failed units" '[ -z "$OTHER" ]' "$OTHER"
[ "$LAYOUT" = raid0 ] && [[ " $F " == *" mdmonitor.service "* ]] && info "mdmonitor" "failed: nothing to monitor, no redundant array (RAID 0)"
[[ " $F " == *" NetworkManager-wait-online.service "* ]] && info "NetworkManager-wait-online" "failed: expected before Phase 7 (the IPMI card's USB link waits for DHCP)"

echo; echo "os-install-check: $fail FAIL"
exit $fail
