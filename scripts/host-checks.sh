#!/bin/bash
# S2 host checks (05-acceptance.md, section 2). Run as root: sudo bash host-checks.sh
# Every line prints PASS, FAIL or INFO with the value it saw. Exit code = number of FAILs.
# Never interactive: package manager calls use -q and --assumeno / -C (cache only).
[ "$(id -u)" = 0 ] || { echo "Run as root (sudo): several checks read root-only state; as another user they give false results."; exit 99; }
fail=0
FAILS=/tmp/host-checks-fails.$$; : > "$FAILS"; trap 'rm -f "$FAILS"' EXIT
pass() { printf 'PASS  %-34s %s\n' "$1" "$2"; }
bad()  { printf 'FAIL  %-34s %s\n' "$1" "$2" | tee -a "$FAILS"; fail=$((fail+1)); }
info() { printf 'INFO  %-34s %s\n' "$1" "$2"; }
chk()  { if eval "$2"; then pass "$1" "$3"; else bad "$1" "$3"; fi; }
. /etc/os-release
ROCKY=0; [ "$ID" = rocky ] && ROCKY=1

C=$(cat /proc/cmdline)
for a in pcie_aspm=off pcie_port_pm=off iommu=pt; do chk "kernel parameter $a" '[[ " $C " == *" $a "* ]]' ""; done
chk "nouveau not loaded" '! lsmod | grep -q "^nouveau"' ""

if [ -r /proc/net/bonding/bond0 ]; then
  ACT=$(awk -F': ' '/Currently Active Slave/{print $2}' /proc/net/bonding/bond0)
  chk "bond0 active port" '[ -n "$ACT" ] && [ "$ACT" != None ]' "$ACT"
  awk -F': ' '/Slave Interface/{i=$2} /MII Status/ && i{print i, $2; i=""}' /proc/net/bonding/bond0 | while read -r p s; do
    if [ "$s" = up ]; then pass "bond member $p" "up"; else printf 'FAIL  %-34s %s\n' "bond member $p" "$s (no link: cable or switch port; no redundancy)" | tee -a "$FAILS"; fi
  done
  fail=$((fail + $(awk -F': ' '/Slave Interface/{i=1} /MII Status/ && i{if($2!="up")n++; i=0} END{print n+0}' /proc/net/bonding/bond0)))
else info "bond0" "none (one-port machine)"; fi
DR=$(ip route show default)
chk "default route only on bond0" '[ "$(echo "$DR" | wc -l)" = 1 ] && [[ "$DR" == *" dev bond0 "* ]]' "$DR"

if [ $ROCKY = 1 ]; then
  L=$(dnf -q -C versionlock list 2>/dev/null)
  for p in kernel-core nvidia-driver-cuda kmod-nvidia-open-dkms docker-ce nvidia-container-toolkit; do chk "version lock $p" 'echo "$L" | grep -q "^$p-"' ""; done
  chk "dnf-automatic timer enabled" '[ "$(systemctl is-enabled dnf-automatic.timer 2>/dev/null)" = enabled ]' ""
  A=$(grep -E '^(upgrade_type|apply_updates|reboot) *=' /etc/dnf/automatic.conf | tr -d ' ' | sort | tr '\n' ' ')
  chk "dnf-automatic security only" '[ "$A" = "apply_updates=yes reboot=never upgrade_type=security " ]' "$A"
  chk "SELinux enforcing" '[ "$(getenforce)" = Enforcing ]' "$(getenforce)"
  # Every enabled repository must answer without a prompt (keys imported): what dnf-automatic needs.
  R=$(dnf -q makecache --assumeno 2>&1 | grep -iE 'error|is this ok|signing key' | head -2)
  chk "all repositories readable, keys in" '[ -z "$R" ]' "$R"
else
  chk "kernel held" '[ -n "$(apt-mark showhold | grep linux-image)" ]' ""
  chk "unattended-upgrades on" '[[ "$(apt-config dump APT::Periodic::Unattended-Upgrade)" == *\"1\"* ]]' ""
  chk "GPU stack excluded from unattended" '[ "$(apt-config dump Unattended-Upgrade::Package-Blacklist | grep -c nvidia)" -ge 1 ]' ""
fi

chk "NVIDIA runtime D3 off" 'grep -q "DynamicPowerManagement: 0" /proc/driver/nvidia/params' ""
KV=$(awk '/NVRM version/{for(i=1;i<=NF;i++) if($i ~ /^[0-9]+\.[0-9]+\.[0-9]+$/){print $i; exit}}' /proc/driver/nvidia/version)
UV=$(nvidia-smi --query-gpu=driver_version --format=csv,noheader | head -1)
chk "driver module = userspace" '[ -n "$KV" ] && [ "$KV" = "$UV" ]' "module $KV, userspace $UV"
NG=$(lspci -d 10de: | grep -cE '3D|VGA'); NS=$(nvidia-smi -L | grep -c '^GPU')
chk "every GPU seen by the driver" '[ "$NG" -ge 1 ] && [ "$NG" = "$NS" ]' "PCI $NG, driver $NS"
nvidia-smi --query-gpu=index,persistence_mode,power.limit,pcie.link.gen.max,pcie.link.width.current --format=csv,noheader,nounits |
while IFS=', ' read -r i pm pl gen w; do
  printf '%s  %-34s %s\n' "$([ "$pm" = Enabled ] && [ "${pl%.*}" = 500 ] && echo PASS || echo FAIL)" "GPU $i persistence, 500 W" "$pm, $pl W" | tee >(grep '^FAIL' >> "$FAILS")
  info "GPU $i PCIe" "Gen$gen x$w"
done
fail=$((fail + $(nvidia-smi --query-gpu=persistence_mode,power.limit --format=csv,noheader,nounits | awk -F', ' '$1!="Enabled"||int($2)!=500{n++} END{print n+0}')))
# PCIe link under load (05 section 2, "Does every GPU get its full PCIe bandwidth?"): an idle
# link drops to Gen1 and comes back under load; one that stays below its maximum under load
# is a fault. Only idle GPUs: the load would disturb a model that is serving.
BUSY=$(nvidia-smi --query-compute-apps=gpu_uuid --format=csv,noheader | sort -u)
IDLE=$(nvidia-smi --query-gpu=index,uuid --format=csv,noheader | while IFS=', ' read -r i u; do
  if echo "$BUSY" | grep -qx "$u"; then info "GPU $i link under load" "not checked: in use" >&2; else printf '%s,' "$i"; fi; done)
IDLE=${IDLE%,}
if [ -z "$IDLE" ]; then :
elif ! docker image inspect gpu-burn:local >/dev/null 2>&1; then
  info "GPU link under load" "not checked: no gpu-burn:local image (run.sh gpu-thermal builds it)"
else
  docker run -d --rm --name host-checks-link --gpus "\"device=$IDLE\"" --entrypoint /app/gpu_burn gpu-burn:local -tc 20 >/dev/null 2>&1
  sleep 12
  LINK=$(nvidia-smi -i "$IDLE" --query-gpu=index,pcie.link.gen.current,pcie.link.gen.max --format=csv,noheader,nounits)
  docker wait host-checks-link >/dev/null 2>&1
  while IFS=', ' read -r i cur max; do
    chk "GPU $i link under load" '[ "$cur" = "$max" ]' "Gen$cur of Gen$max"
  done <<< "$LINK"
fi
for d in $(lspci -D -d 10de: | awk '/3D|VGA/{print $1}'); do
  A=/sys/bus/pci/devices/$d
  if [ -f $A/aer_dev_correctable ]; then
    N=$(awk '/^TOTAL_ERR_(COR|FATAL|NONFATAL)/{n+=$2} END{print n+0}' $A/aer_dev_correctable $A/aer_dev_nonfatal $A/aer_dev_fatal)
    chk "GPU $d AER error counters" '[ "$N" = 0 ]' "$N since boot"
  else info "GPU $d AER error counters" "not available (AER off)"; fi
done

for s in nvidia-persistenced nvidia-power-limit docker; do chk "service $s" '[ "$(systemctl is-active $s)" = active ]' "$(systemctl is-active $s)"; done
if [ -f /etc/fan2go/fan2go.yaml ]; then
  Y=/etc/fan2go/fan2go.yaml
  chk "service fan2go" '[ "$(systemctl is-active fan2go)" = active ]' "$(systemctl is-active fan2go)"
  chk "fan2go starts at boot" '[ "$(systemctl is-enabled fan2go)" = enabled ]' "$(systemctl is-enabled fan2go)"
  # The configuration must be the runbook's current one (04 Phase 6), not an older curve.
  # Every GPU's curve (one per GPU: two on the standard S2, one with options/one-gpu.md);
  # sort -u leaves one line only when all are the same.
  CURVE=$(awk '/^  - id: /{f=($3 ~ /^gpu[0-9]+_curve$/); if(f){n++; c[n]=""}} f&&/^        - [0-9]+: [0-9]+%/{gsub(/ /,""); c[n]=c[n] substr($0,2) " "} END{for(i=1;i<=n;i++) print c[i]}' "$Y" | sort -u)
  chk "fan2go GPU curve is the runbook's" '[ "$CURVE" = "40:30% 55:60% 65:85% 72:100% " ]' "$CURVE"
  chk "fan2go GPU fans on channels 4, 6" '[ "$(grep -oP "rpmChannel: \K[0-9]+" "$Y" | tr "\n" " ")" = "4 6 " ]' "$(grep -oP 'rpmChannel: \K[0-9]+' "$Y" | tr '\n' ' ')"
  chk "fan2go on stop: full speed" '[ "$(grep -c "speed: 255" "$Y")" -ge 2 ]' ""
  chk "fan2go reads every GPU" '[ "$(grep -c "device: nvidia-" "$Y")" = "$NS" ]' "$(grep -c 'device: nvidia-' "$Y") of $NS"
  H=$(grep -l '^nct67' /sys/class/hwmon/hwmon*/name 2>/dev/null | xargs -r dirname)
  for c in 4 6; do
    chk "GPU fan $c spinning, under fan2go" '[ -n "$H" ] && [ "$(cat $H/fan${c}_input)" -gt 0 ] && [ "$(cat $H/pwm${c}_enable)" = 1 ]' "$( [ -n "$H" ] && echo "$(cat $H/fan${c}_input) rpm, pwm $(cat $H/pwm$c), mode $(cat $H/pwm${c}_enable)")"
  done
else
  info "fan2go" "not configured (only machines with OS-controlled GPU fans, 04 Phase 6)"
fi

E=$(journalctl -k -b --no-pager 2>/dev/null | grep -ciE 'NVRM: Xid|IO_PAGE_FAULT|AER:')
chk "no Xid / IO_PAGE_FAULT / AER this boot" '[ "$E" = 0 ]' "$E lines"

if grep -q '^md' /proc/mdstat; then
  LV=$(awk '/^md/{print $1": "$4}' /proc/mdstat | tr '\n' ' ')
  if [ -f /etc/onprem-ai/raid0-compute-only ]; then
    # options/raid0-compute-only.md: chosen on purpose, marked on the machine.
    chk "RAID level 0 (compute-only, marked)" '! grep -E "^md" /proc/mdstat | grep -vq raid0' "$LV"
  else
    chk "RAID level 1" '! grep -E "^md" /proc/mdstat | grep -vq raid1' "$LV  (RAID 0 on purpose: options/raid0-compute-only.md)"
  fi
  chk "RAID members all up" '! grep -q "_" <(grep -oE "\[[U_]+\]" /proc/mdstat)' "$(grep -oE '\[[U_]+\]' /proc/mdstat | tr '\n' ' ')"
  chk "no RAID resync running" '! grep -qE "resync|recovery" /proc/mdstat' ""
  # mdadm --monitor exits at once when no array is redundant (RAID 0 only): mdmonitor then
  # "fails" with "Can't open PID file". That is a consequence of RAID 0, not a separate fault.
  if grep -E "^md" /proc/mdstat | grep -qE "raid(1|4|5|6|10)"; then
    chk "mdmonitor running" '[ "$(systemctl is-active mdmonitor)" = active ]' "$(systemctl is-active mdmonitor)"
  else
    info "mdmonitor" "nothing to monitor: no redundant array (see RAID level)"
  fi
  chk "mdadm reports somewhere" 'grep -qE "^(MAILADDR|PROGRAM)" /etc/mdadm.conf /etc/mdadm/mdadm.conf 2>/dev/null' ""
fi

# Disk encryption (04 Phase 1): one LUKS2 device under /, opened by the TPM at boot and by
# the recovery passphrase, and by nothing else.
LUKS=$(lsblk -sno KNAME,FSTYPE "$(findmnt -no SOURCE /)" 2>/dev/null | awk '$2 == "crypto_LUKS" {print "/dev/"$1; exit}')
if [ -n "$LUKS" ]; then
  chk "disks encrypted (LUKS2)" 'cryptsetup isLuks --type luks2 "$LUKS"' "$LUKS"
  TS=$(command -v clevis >/dev/null && clevis luks list -d "$LUKS" 2>/dev/null | awk -F: '/tpm2.*"pcr_ids":"7"/{print $1; exit}')
  chk "disks bound to the TPM (PCR 7)" '[ -n "$TS" ]' "key slot ${TS:-none}"
  chk "the TPM unlocks the disks now" '[ -n "$TS" ] && clevis luks pass -d "$LUKS" -s "$TS" >/dev/null 2>&1' "else the next boot waits for the passphrase at the console: run.sh disk-encryption"
  K=$(cryptsetup luksDump "$LUKS" 2>/dev/null | awk '/^Keyslots:/{f=1; next} /^[A-Z]/{f=0} f && /^  [0-9]+: /{n++} END{print n+0}')
  chk "two key slots: recovery passphrase, TPM" '[ "$K" = 2 ]' "$K  (more: the install passphrase is still there, run.sh disk-encryption)"
  chk "initramfs carries the Clevis unlocker" 'lsinitrd 2>/dev/null | grep -q "^clevis"' ""
else
  bad "disks encrypted (LUKS2)" "no: / is not on an encrypted device. Encryption is chosen at the install (04 Phase 1)"
fi

chk "sshd: no root login" '[ "$(sshd -T | awk "/^permitrootlogin /{print \$2}")" = no ]' "$(sshd -T | awk '/^permitrootlogin /{print $2}')"
info "sshd: password login" "$(sshd -T | awk '/^passwordauthentication /{print $2}')"
chk "root has no password" '[[ "$(getent shadow root | cut -d: -f2)" == "!"* || "$(getent shadow root | cut -d: -f2)" == "*"* ]]' ""
if command -v aide >/dev/null; then
  chk "AIDE baseline present" '[ -f /var/lib/aide/aide.db.gz ]' ""
  chk "AIDE nightly check enabled" '[ "$(systemctl is-enabled aide-check.timer 2>/dev/null)" = enabled ]' ""
else
  bad "AIDE installed" "no (run.sh aide, 04 Phase 7)"
fi
NB=$(journalctl --list-boots --no-pager 2>/dev/null | grep -c '^ *-\?[0-9]')
chk "journal on disk (survives reboot)" '[ -d /var/log/journal ] && journalctl --header 2>/dev/null | grep -q "File path: /var/log/journal/"' "$(journalctl --header 2>/dev/null | awk '/File path:/{print $3; exit}')"
chk "journal holds the previous boot" '[ "$NB" -ge 2 ]' "$NB boots recorded (run after the reboot of section 2)"
chk "atop recording (30 s, after a crash)" '[ "$(systemctl is-active atop)" = active ] && ls /var/log/atop/atop_* >/dev/null 2>&1' "$(systemctl is-active atop 2>/dev/null)"
for t in htop nvtop iotop sar tmux; do chk "tool $t" 'command -v $t >/dev/null' ""; done
chk "clock synchronized" '[ "$(timedatectl show -p NTPSynchronized --value)" = yes ]' ""
if [ $ROCKY = 1 ]; then info "firewall services" "$(firewall-cmd --list-services)"; else info "firewall" "$(ufw status | head -1)"; fi
info "Cockpit" "$(systemctl is-active cockpit.socket 2>/dev/null)"
chk "boots without desktop" '[ "$(systemctl get-default)" = multi-user.target ]' "$(systemctl get-default)"
chk "sysctl panic_on_oom 0, panic 10" '[ "$(sysctl -n vm.panic_on_oom)" = 0 ] && [ "$(sysctl -n kernel.panic)" = 10 ]' "panic_on_oom $(sysctl -n vm.panic_on_oom), panic $(sysctl -n kernel.panic)"
chk "tuned throughput-performance" 'tuned-adm active | grep -q throughput-performance' ""

DA=$(docker version --format '{{.Server.APIVersion}}' 2>/dev/null)
chk "Docker API 1.44 or later" '[ -n "$DA" ] && [ "$(printf "%s\n1.44\n" "$DA" | sort -V | head -1)" = 1.44 ]' "$DA"
chk "Docker nvidia runtime" 'docker info --format "{{json .Runtimes}}" | grep -q nvidia' ""
DP=$(python3 -c 'import json; print(json.load(open("/etc/docker/daemon.json")).get("default-address-pools",[{}])[0].get("base",""))' 2>/dev/null)
chk "Docker address pool set (04 Phase 5)" '[ -n "$DP" ]' "${DP:-none: run.sh docker-pool}"
cat > /tmp/s2-docker-overlap.py <<'EOF'
import ipaddress, json, subprocess, sys
own = lambda d: d == "docker0" or d.startswith(("br-", "veth"))
host = []
for i in json.loads(subprocess.check_output(["ip", "-j", "addr"])):
    if own(i["ifname"]): continue
    for a in i.get("addr_info", []):
        if a["family"] == "inet": host.append(ipaddress.ip_network(a["local"] + "/" + str(a["prefixlen"]), strict=False))
for r in json.loads(subprocess.check_output(["ip", "-j", "route"])):
    if r["dst"] != "default" and not own(r.get("dev", "")): host.append(ipaddress.ip_network(r["dst"], strict=False))
for line in sys.stdin:
    name, *subs = line.split()
    for s in subs:
        n = ipaddress.ip_network(s)
        hit = [str(h) for h in host if h.version == n.version and h.overlaps(n)]
        if hit: print(name, s, "overlaps", hit[0])
EOF
OV=$(for n in $(docker network ls -q --filter driver=bridge); do docker network inspect -f '{{.Name}} {{range .IPAM.Config}}{{.Subnet}} {{end}}' "$n"; done | python3 /tmp/s2-docker-overlap.py 2>&1); rm -f /tmp/s2-docker-overlap.py
chk "no Docker network overlaps the machine's networks" '[ -z "$OV" ]' "${OV:-none}"
chk "GPUs in a container (runtime)" '[ "$(docker run --rm --gpus all ubuntu:24.04 nvidia-smi -L 2>/dev/null | grep -c ^GPU)" = "$NS" ]' ""
chk "GPUs in a container (CDI)" '[ "$(docker run --rm --device nvidia.com/gpu=all ubuntu:24.04 nvidia-smi -L 2>/dev/null | grep -c ^GPU)" = "$NS" ]' ""

echo
if [ $fail = 0 ]; then echo "ALL PASSED"; else echo "$fail FAILED:"; sort -u "$FAILS"; fi
exit $fail
