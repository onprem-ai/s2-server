#!/bin/bash
# s2-server 04 Phase 6: fan2go config and service. Check the platform names against
# `fan2go detect` first (S2 defaults below); fan channels 4 and 6 per the unplug test.
# One sensor and one curve per NVIDIA GPU found, so the same step serves a two-GPU S2
# and the one-GPU option (options/one-gpu.md); run it again after a GPU is added or removed.
set -euo pipefail
[ -x /usr/local/bin/fan2go ] || { echo "STOP: fan2go not installed: run provision-phase-6-fan2go-build.sh first"; exit 1; }
mkdir -p /etc/fan2go /var/lib/fan2go
NCT=${NCT:-nct6799-isa-0290}; CPU=${CPU:-k10temp-pci-00c3}
# fan2go's NVIDIA device name: nvidia-<vendor><device>-<bus><slot>, e.g. nvidia-10DE2BB5-0100 for 01:00.0.
mapfile -t GPUS < <(lspci -Dn -d 10de: | awk '$2 ~ /^030[02]:$/ {split($1,a,":"); split(a[3],b,"."); split($3,id,":");
  printf "nvidia-%s%s-%s%s\n", toupper(id[1]), toupper(id[2]), a[2], b[1]}')
[ "${#GPUS[@]}" -ge 1 ] || { echo "STOP: no NVIDIA GPU on the PCI bus"; exit 1; }
NS=$(nvidia-smi -L | grep -c '^GPU' || true)
[ "$NS" = "${#GPUS[@]}" ] || { echo "STOP: ${#GPUS[@]} GPUs on the PCI bus, $NS seen by the driver: fix that first (05 section 2)"; exit 1; }
echo "GPUs for fan2go: ${GPUS[*]}"
SENSORS=""; CURVES=""; NAMES=""
for i in "${!GPUS[@]}"; do
  SENSORS+="  - id: gpu${i}_temp
    nvidia:
      device: ${GPUS[$i]}
      index: 1
"
  CURVES+="  - id: gpu${i}_curve
    linear:
      sensor: gpu${i}_temp
      steps:
        - 40: 30%
        - 55: 60%
        - 65: 85%
        - 72: 100%
"
  NAMES+="gpu${i}_curve, "
done
cat > /etc/fan2go/fan2go.yaml <<X
# GPU airflow fans for passive GPUs. Fans are PSU-powered; headers carry only PWM and tach.
dbPath: "/var/lib/fan2go/fan2go.db"
fanController:
  adjustmentTickRate: 1000ms
fans:
  - id: gpu_fan_a
    hwmon:
      platform: ${NCT}
      rpmChannel: 4
      pwmChannel: 4
    neverStop: true
    curve: gpu_airflow_curve
    controlMode:
      onExit:
        mode: pwm
        speed: 255
  - id: gpu_fan_b
    hwmon:
      platform: ${NCT}
      rpmChannel: 6
      pwmChannel: 6
    neverStop: true
    curve: gpu_airflow_curve
    controlMode:
      onExit:
        mode: pwm
        speed: 255
sensors:
${SENSORS}  - id: cpu_temp
    hwmon:
      platform: ${CPU}
      index: 1
curves:
  - id: gpu_airflow_curve
    function:
      type: maximum
      curves: [${NAMES}cpu_assist_curve]
${CURVES}  - id: cpu_assist_curve
    linear:
      sensor: cpu_temp
      steps:
        - 60: 20%
        - 75: 40%
logging:
  level: info
X
cat > /etc/systemd/system/fan2go.service <<'X'
[Unit]
Description=fan2go: GPU-temperature-driven fan control
Documentation=https://github.com/markusressel/fan2go
After=nvidia-persistenced.service systemd-modules-load.service
Wants=nvidia-persistenced.service

[Service]
Type=simple
ExecStart=/usr/local/bin/fan2go --no-color --no-style
Restart=always
RestartSec=5s

[Install]
WantedBy=multi-user.target
X
systemctl daemon-reload
systemctl enable fan2go
systemctl restart fan2go   # fan2go reads its configuration only at start
echo "=== fan2go started; first start measures each fan (about a minute)"
sleep 90
systemctl is-active fan2go
journalctl -u fan2go --no-pager -n 15
H=$(grep -l '^nct67' /sys/class/hwmon/hwmon*/name | xargs dirname)
nvidia-smi --query-gpu=index,temperature.gpu --format=csv,noheader
for c in 4 6; do echo "fan$c $(cat $H/fan${c}_input) rpm pwm $(cat $H/pwm$c)"; done
echo "=== DONE"
