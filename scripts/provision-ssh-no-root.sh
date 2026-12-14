#!/bin/bash
# s2-server 04-provisioning.md Phase 1, "SSH access": root never logs in over SSH.
# For a machine installed before the kickstart set this, or installed by hand. Safe to run again.
set -euo pipefail
rm -f /etc/ssh/sshd_config.d/01-permitrootlogin.conf
echo 'PermitRootLogin no' > /etc/ssh/sshd_config.d/10-no-root.conf
chmod 600 /etc/ssh/sshd_config.d/10-no-root.conf
sshd -t
systemctl reload sshd
S=$(sshd -T | awk '/^permitrootlogin /{print $2}')
echo "permitrootlogin $S"
[ "$S" = no ] || { echo "STOP: sshd still reports permitrootlogin $S; another file in /etc/ssh/sshd_config.d/ sets it first"; exit 1; }
echo "=== DONE"
