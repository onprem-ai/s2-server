#!/bin/bash
# 04 Provisioning, Phase 1, "Disk encryption": bring the encrypted disks to their final
# state. Run after the first boot, and again whenever the TPM stops unlocking them (after
# a BIOS update, a board or CPU change: 06 Operations):
#   scp ~/.local/state/s2-bringup/<host name>/os-disk.pw ops@<host address>:   # operator's computer
#   bash ~/s2-scripts/run.sh disk-encryption                                    # on the machine
# Final state: the encrypted device has exactly two ways in.
#   1. The recovery passphrase from the password manager (scripts/disk-password.sh).
#   2. The board's TPM 2.0, bound to PCR 7, which unlocks at every boot with nobody typing.
# Every other passphrase is removed: the install passphrase of the kickstart, or the one
# typed into an installer by hand.
# What it does, each step only when needed: adds the recovery passphrase (authorised by
# the TPM binding the kickstart made), binds the TPM anew when no binding unlocks, removes
# the other passphrases, rebuilds the initramfs, deletes the copied passphrase file.
# The passphrase is read from the file only: never printed, never a command argument.
# Safe to run again. Rocky Linux 10 only.
#   S2_DISK_KEY_FILE=<file>   the recovery passphrase file, default ~/os-disk.pw of the admin user
set -euo pipefail
umask 077
[ "$(id -u)" = 0 ] || { echo "Run through run.sh: bash ~/s2-scripts/run.sh disk-encryption"; exit 99; }
stop() { echo "STOP: $*"; exit 1; }
KEYSRC=${S2_DISK_KEY_FILE:-/home/${SUDO_USER:-ops}/os-disk.pw}
PIN='{"pcr_bank":"sha256","pcr_ids":"7"}'

. /etc/os-release
[ "$ID" = rocky ] || stop "Rocky Linux 10 only; on Ubuntu 24.04 follow the runbook's Ubuntu block (04 Phase 1, \"Disk encryption\")."
for tool in blkid cryptsetup python3 dracut lsinitrd; do
  command -v "$tool" >/dev/null || stop "'$tool' is not installed; this is not a Rocky Linux 10 minimal install."
done
[ "$(cat /sys/class/tpm/tpm0/tpm_version_major 2>/dev/null)" = 2 ] ||
  stop "no TPM 2.0 found. Switch the firmware TPM on in the BIOS (03 Bring-up, section 5)."

DEV=$(blkid -t TYPE=crypto_LUKS -o device || true)
N=$(printf '%s\n' "$DEV" | grep -c . || true)
[ "$N" != 0 ] || stop "no encrypted device on this machine. Encryption is chosen at the install (04 Phase 1): it cannot be added here."
[ "$N" = 1 ] || stop "expected one encrypted device, found $N: $(echo $DEV)"
cryptsetup isLuks --type luks2 "$DEV" || stop "$DEV is not LUKS2."
echo "encrypted device: $DEV"

# The kickstart installs Clevis; an install by hand does not.
if ! rpm -q clevis-luks clevis-dracut >/dev/null 2>&1; then
  echo "installing clevis-luks, clevis-dracut"
  dnf install -y clevis-luks clevis-dracut
fi

[ -s "$KEYSRC" ] || stop "$KEYSRC is missing. Copy the recovery passphrase file from the operator's computer first:
  scp ~/.local/state/s2-bringup/<host name>/os-disk.pw ops@<host address>:
(or from the password manager entry \"<host name> - disk recovery\", into a file, without showing it)."
WORK=$(mktemp -d /run/s2-disk-encryption.XXXXXX); trap 'rm -rf "$WORK"' EXIT
tr -d '\n' < "$KEYSRC" > "$WORK/recovery"
[ -s "$WORK/recovery" ] || stop "$KEYSRC is empty."

# Key slots and Clevis bindings, from the LUKS2 header.
meta() { cryptsetup luksDump --dump-json-metadata "$DEV" | python3 -c "$1"; }
slots() { meta 'import json,sys; print(" ".join(sorted(json.load(sys.stdin)["keyslots"], key=int)))'; }
clevis_slots() { meta 'import json,sys
t = json.load(sys.stdin).get("tokens", {})
print(" ".join(k for v in t.values() if v.get("type") == "clevis" for k in v.get("keyslots", [])))'; }
opens() { cryptsetup open --test-passphrase --key-file "$1" --key-slot "$2" "$DEV" >/dev/null 2>&1; }
recovery_slot() { local s; for s in $(slots); do if opens "$WORK/recovery" "$s"; then echo "$s"; return; fi; done; }
# A binding counts when it is the runbook's (TPM 2.0, PCR 7) and unlocks right now.
tpm_slot() {
  local s
  for s in $(clevis_slots); do
    clevis luks list -d "$DEV" -s "$s" 2>/dev/null | grep -q 'tpm2.*"pcr_ids":"7"' || continue
    if clevis luks pass -d "$DEV" -s "$s" 2>/dev/null | tr -d '\n' > "$WORK/tpm" && [ -s "$WORK/tpm" ] && opens "$WORK/tpm" "$s"; then
      echo "$s"; return
    fi
  done
}

REBUILD=0
TPM=$(tpm_slot)
REC=$(recovery_slot)

# 1. The recovery passphrase. The TPM binding authorises adding it, so the install
#    passphrase is not needed here.
if [ -n "$REC" ]; then
  echo "recovery passphrase: already opens key slot $REC"
else
  [ -n "$TPM" ] || stop "neither the recovery passphrase in $KEYSRC nor the TPM opens $DEV. Nothing was changed.
Is the file the one of this machine (password manager entry \"<host name> - disk recovery\")?"
  cryptsetup luksAddKey -q --key-file "$WORK/tpm" "$DEV" "$WORK/recovery"
  REC=$(recovery_slot)
  [ -n "$REC" ] || stop "the recovery passphrase was added but does not open $DEV. Nothing was removed."
  echo "recovery passphrase: added, opens key slot $REC"
fi

# 2. The TPM binding: bind anew when none unlocks (first setup after an install by hand,
#    or the PCR 7 value or the TPM itself changed).
if [ -n "$TPM" ]; then
  echo "TPM binding: key slot $TPM unlocks"
else
  for s in $(clevis_slots); do
    echo "TPM binding: removing the binding in key slot $s (it does not unlock, or is not TPM 2.0 with PCR 7)"
    clevis luks unbind -d "$DEV" -s "$s" -f
  done
  clevis luks bind -y -k "$WORK/recovery" -d "$DEV" tpm2 "$PIN"
  TPM=$(tpm_slot)
  [ -n "$TPM" ] || stop "bound $DEV to the TPM, but the binding does not unlock. The recovery passphrase still opens the disks; nothing else was removed."
  echo "TPM binding: made anew, key slot $TPM unlocks"
  REBUILD=1
fi

# 3. Nothing else may open the disks.
for s in $(slots); do
  [ "$s" = "$REC" ] && continue
  [ "$s" = "$TPM" ] && continue
  cryptsetup luksKillSlot -q --key-file "$WORK/recovery" "$DEV" "$s"
  echo "removed the passphrase in key slot $s (install passphrase or an older one)"
done
LEFT=$(slots)
[ "$(echo $LEFT | wc -w)" = 2 ] || stop "expected two key slots (recovery passphrase, TPM), found: $LEFT"

# 4. The initramfs must carry the unlocker, or the next boot waits at the console.
if [ $REBUILD = 1 ] || ! lsinitrd 2>/dev/null | grep -q '^clevis'; then
  echo "rebuilding the initramfs of every kernel (Clevis unlocker)"
  dracut -f --regenerate-all
fi
lsinitrd 2>/dev/null | grep -q '^clevis' || stop "the initramfs of the running kernel has no Clevis module after the rebuild: the next boot would wait for the passphrase at the console."

rm -f "$KEYSRC"
echo "deleted $KEYSRC (the password manager keeps the passphrase)"
echo
echo "Done. $DEV: key slot $REC recovery passphrase, key slot $TPM TPM 2.0 (PCR 7)."
echo "Restart once with the remote console open: the machine must reach the login prompt with nobody typing."
