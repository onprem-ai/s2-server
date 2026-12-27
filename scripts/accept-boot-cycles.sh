#!/bin/bash
# 05 Acceptance, "Boot cycles": warm reboots and cold power cycles through the IPMI card,
# with the host checks after every boot. Finds GPUs that fall off the bus or keep a slow
# PCIe link after a power-on, faults that load tests never show. Runs on the operator's
# computer (macOS or Linux): it must outlive the machine's power-offs.
#
#   bash accept-boot-cycles.sh <host name> <ssh target> <bmc address> --op-vault <vault> [--warm N] [--cold N]
#   bash accept-boot-cycles.sh <host name> <ssh target> <bmc address> [--warm N] [--cold N]   # password files
#
# Needs: the scripts in ~/s2-scripts on the machine, the gpu-burn image (run.sh gpu-thermal),
# the IPMI card on the network, and an SSH key that works unattended for the whole run (an
# agent that locks itself, as a password manager's may, fails the run halfway).
# Passwords: with --op-vault from the entries "<host name> - ops sudo" and "<host name> - IPMI";
# without it from $S2_SECRETS_DIR/<host name>/os-ops.pw and bmc-admin.pw. Never printed,
# never passed as a command argument; copies live in a temporary folder deleted at exit.
#
# What it does:
#   1. Runs the host checks once: the baseline. A FAIL about GPUs there stops it: fix that first.
#   2. N warm reboots (default 3), then N cold cycles (default 3): the OS powers off, the card
#      reports Off for at least 60 s, the card powers on.
#   3. After every boot: the same GPU count as the baseline, and the host checks with no FAIL
#      the baseline did not have (Xid, AER, link under load and the rest).
#   4. Stops at the first fault and leaves the machine as it is, for a look at it.
# Log: ~/s2-logs/<host name>-boot-cycles-<time>.log on this computer. About 4 minutes a cycle.
set -euo pipefail
umask 077

usage() { sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
NAME=${1:-}; HOST=${2:-}; BMC=${3:-}; [ -n "$NAME" ] && [ -n "$HOST" ] && [ -n "$BMC" ] || usage; shift 3
VAULT=''; WARM=3; COLD=3
while [ $# -gt 0 ]; do
  case $1 in
    --op-vault) VAULT=${2:-}; [ -n "$VAULT" ] || usage; shift 2 ;;
    --warm) WARM=${2:-}; shift 2 ;;
    --cold) COLD=${2:-}; shift 2 ;;
    *) usage ;;
  esac
done
case "$WARM$COLD" in *[!0-9]*|'') usage ;; esac

for tool in ssh curl grep sed awk sort comm; do
  command -v "$tool" >/dev/null || { echo "STOP: '$tool' is not installed on this computer."; exit 1; }
done
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
if [ -n "$VAULT" ]; then
  command -v op >/dev/null || { echo "STOP: --op-vault needs the 1Password CLI ('op')."; exit 1; }
  op read "op://$VAULT/$NAME - ops sudo/password" > "$WORK/sudo.pw" 2>/dev/null &&
    op read "op://$VAULT/$NAME - IPMI/password" > "$WORK/bmc.pw" 2>/dev/null ||
    { echo "STOP: could not read '$NAME - ops sudo' and '$NAME - IPMI' from vault '$VAULT' (signed in?)."; exit 1; }
else
  DIR=${S2_SECRETS_DIR:-$HOME/.local/state/s2-bringup}/$NAME
  cp "$DIR/os-ops.pw" "$WORK/sudo.pw" 2>/dev/null && cp "$DIR/bmc-admin.pw" "$WORK/bmc.pw" 2>/dev/null ||
    { echo "STOP: no $DIR/os-ops.pw and bmc-admin.pw; use --op-vault."; exit 1; }
fi
# curl reads the card login from a config file, never from the command line.
printf 'user = "admin:%s"\n' "$(tr -d '\n' < "$WORK/bmc.pw")" > "$WORK/curl.cfg"

LOGS="$HOME/s2-logs"; mkdir -p "$LOGS"; LOG="$LOGS/$NAME-boot-cycles-$(date +%Y%m%d-%H%M).log"
say() { echo "$(date '+%F %T') $*" | tee -a "$LOG"; }
on()  { ssh -o BatchMode=yes -o ConnectTimeout=10 "$HOST" "$@"; }
power() { curl -sk -m 15 -K "$WORK/curl.cfg" "https://$BMC/redfish/v1/Systems/Self" | grep -oE '"PowerState" *: *"[A-Za-z]+"' | grep -oE '(On|Off)"$' | tr -d '"'; }
bootid() { on cat /proc/sys/kernel/random/boot_id 2>/dev/null; }
gpus() { on nvidia-smi -L 2>/dev/null | grep -c '^GPU' || true; }
checks() { on 'sudo -S -p "" bash ~/s2-scripts/host-checks.sh' < "$WORK/sudo.pw" > "$WORK/hc.out" 2>&1 || true
           grep '^FAIL' "$WORK/hc.out" | cut -c7-40 | sed 's/ *$//' | sort -u; }
wait_up() {   # $1: boot id before; returns when a new boot answers SSH, plus a minute to settle
  for _ in $(seq 1 60); do id=$(bootid || true); [ -n "$id" ] && [ "$id" != "$1" ] && { sleep 60; return 0; }; sleep 10; done
  return 1; }

[ "$(power)" = On ] || { echo "STOP: the IPMI card at $BMC does not answer, refuses the login, or the machine is off."; exit 1; }
on 'test -f ~/s2-scripts/host-checks.sh' || { echo "STOP: no ~/s2-scripts/host-checks.sh on $HOST (copy the scripts folder)."; exit 1; }
on 'sudo -S -p "" docker image inspect gpu-burn:local' < "$WORK/sudo.pw" >/dev/null 2>&1 ||
  { echo "STOP: no gpu-burn:local image on $HOST: run.sh gpu-thermal builds it."; exit 1; }

say "boot cycles on $NAME: $WARM warm, $COLD cold; log $LOG"
NG=$(gpus); checks > "$WORK/base"; cp "$WORK/hc.out" "$LOGS/$NAME-boot-cycles-baseline.out"
say "baseline: $NG GPUs; host-check FAILs: $(tr '\n' ';' < "$WORK/base")"
grep -qiE 'GPU|Xid|AER' "$WORK/base" && { say "STOP: the baseline already fails a GPU check: fix that first."; exit 1; }

round=0
cycle() {   # $1: warm or cold
  round=$((round + 1)); local before off=0
  before=$(bootid || true)
  if [ "$1" = warm ]; then
    on 'sudo -S -p "" systemctl reboot' < "$WORK/sudo.pw" >/dev/null 2>&1 || true
  else
    on 'sudo -S -p "" systemctl poweroff' < "$WORK/sudo.pw" >/dev/null 2>&1 || true
    for _ in $(seq 1 60); do [ "$(power)" = Off ] && break; sleep 5; done
    [ "$(power)" = Off ] || { say "round $round cold: FAULT: still on 5 minutes after the OS powered off"; exit 1; }
    while [ $off -lt 60 ]; do sleep 10; off=$((off + 10))
      [ "$(power)" = Off ] || { say "round $round cold: FAULT: powered on by itself after $off s (BIOS or card setting?)"; exit 1; }; done
    curl -sk -m 15 -K "$WORK/curl.cfg" -o /dev/null -X POST -H 'Content-Type: application/json' \
      -d '{"ResetType":"On"}' "https://$BMC/redfish/v1/Systems/Self/Actions/ComputerSystem.Reset"
  fi
  wait_up "$before" || { say "round $round $1: FAULT: no new boot answers SSH within 10 minutes (card: $(power))"; exit 1; }
  local n; n=$(gpus); checks > "$WORK/now"
  local new; new=$(comm -13 "$WORK/base" "$WORK/now" | tr '\n' ';')
  if [ "$n" != "$NG" ] || [ -n "$new" ]; then
    cp "$WORK/hc.out" "$LOGS/$NAME-boot-cycles-round$round.out"
    say "round $round $1: FAULT: $n of $NG GPUs; new FAILs: ${new:-none}; host checks in $NAME-boot-cycles-round$round.out"; exit 1
  fi
  say "round $round $1$([ "$1" = cold ] && echo " (off $off s)"): PASS, $n GPUs, links under load: $(grep -E '^(PASS|FAIL) .*link under load' "$WORK/hc.out" | awk '{print $(NF-2)}' | tr '\n' ' ')"
}
i=0; while [ $i -lt "$WARM" ]; do i=$((i + 1)); cycle warm; done
i=0; while [ $i -lt "$COLD" ]; do i=$((i + 1)); cycle cold; done
say "ALL PASSED: $WARM warm, $COLD cold"
