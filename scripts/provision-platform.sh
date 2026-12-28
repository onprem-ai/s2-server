#!/bin/bash
# 05 section 4, "Hand off: install the platform", for a machine that is control plane and
# inference node at once: the two ports in the firewall, the installer, models in
# containers (EXECUTION_CLASS=container), then `doctor --verify-containers`.
#   bash ~/s2-scripts/run.sh platform
# Installs the newest release the release server names; an installed platform is updated to
# it, one step at a time (`onprem-ai-ctl update`, which goes back by itself when a step does
# not become healthy). The inference node is updated only on request (Updates page); the
# step fails until it runs the control plane's release.
#   S2_PLATFORM_RELEASE=<X.Y.Z> bash ~/s2-scripts/run.sh platform          # a new install of this release instead
# Needs internet (installer, release, images). Safe to run again: the setting is written
# once, an up-to-date platform is left as it is, the checks run every time.
set -euo pipefail
export PATH="$PATH:/usr/local/bin"   # sudo's secure_path leaves it out on Rocky Linux
. /etc/os-release
FAIL=0
RELEASE=${S2_PLATFORM_RELEASE:-}
INSTALLED=0
if command -v onprem-ai-ctl >/dev/null && command -v onprem-ai-node >/dev/null; then INSTALLED=1; fi

if [ $INSTALLED = 0 ]; then
  T=$(mktemp); trap 'rm -f "$T"' EXIT
  curl -fsSL -m 60 https://get.onprem.ai/platform -o "$T" || { echo "STOP: get.onprem.ai not reachable (the install needs internet)"; exit 1; }
  if [ -z "$RELEASE" ]; then
    case "$(uname -m)" in x86_64) A=amd64;; *) A=arm64;; esac
    RELEASE=$(curl -fsS -m 30 -H 'Content-Type: application/json' \
      -d "{\"channel\": \"stable\", \"control_planes\": [{\"operating_system\": \"linux\", \"architecture\": \"$A\"}]}" \
      https://get.onprem.ai/v1/updates/get-next-update | python3 -c 'import json,sys; print(json.load(sys.stdin)["control_planes"][0]["next_release"] or "")') || RELEASE=
    [[ "$RELEASE" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "STOP: the release server did not name the current release"; exit 1; }
  fi
fi

echo "=== firewall: 443/tcp (inference API) and 3443/tcp (control plane)"
if [ "$ID" = rocky ]; then
  firewall-cmd -q --permanent --add-port=443/tcp --add-port=3443/tcp
  firewall-cmd -q --reload
  echo "open ports: $(firewall-cmd --list-ports)"
else
  ufw allow 443/tcp >/dev/null; ufw allow 3443/tcp >/dev/null
  ufw status | grep -E '^(443|3443)/tcp' || true
fi

if [ $INSTALLED = 0 ]; then
  echo "=== installer, release $RELEASE"
  sh "$T" --release "$RELEASE"
else
  echo "=== update to the newest release (installed: $(onprem-ai-ctl version))"
  for step in 1 2 3 4 5; do
    J=$(onprem-ai-ctl update --dry-run --json) || { echo "FAIL  the release server could not be asked (onprem-ai-ctl update --dry-run)"; FAIL=1; break; }
    NEXT=$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["next_release"] or "")' "$J")
    [ -n "$NEXT" ] || { echo "up to date: $(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); print(d["installed_release"], d["reason"] or "")' "$J")"; break; }
    echo "--- step $step: to $NEXT"
    onprem-ai-ctl update || { echo "FAIL  onprem-ai-ctl update to $NEXT (it went back to the release before)"; FAIL=1; break; }
  done
  CP=$(onprem-ai-ctl version | awk '{print $NF}'); NODE=$(onprem-ai-node version 2>/dev/null | awk '{print $NF}')
  if [ "$NODE" = "$CP" ]; then echo "inference node: $NODE, same as the control plane"
  else
    echo "FAIL  inference node $NODE, control plane $CP: an inference node is updated only on request. Request it on the"
    echo "      control plane's Updates page (or POST /api/v1/inference-nodes/request-software-update), then run this step again."
    FAIL=1
  fi
fi

echo "=== models run in containers"
CONF=$(ls /etc/onprem-ai/inference-node/config.env /etc/onprem-ai/inference-node.env 2>/dev/null | head -1 || true)
[ -n "$CONF" ] || { echo "STOP: the inference node's configuration file is missing (/etc/onprem-ai/inference-node/config.env)"; exit 1; }
if grep -q '^EXECUTION_CLASS=container$' "$CONF"; then
  echo "$CONF: EXECUTION_CLASS=container already set"
elif grep -q '^EXECUTION_CLASS=' "$CONF"; then
  echo "STOP: $CONF sets $(grep '^EXECUTION_CLASS=' "$CONF"); change it by hand if that is not intended"; exit 1
else
  echo 'EXECUTION_CLASS=container' >> "$CONF"
  systemctl restart onprem-ai-inference-node
  echo "$CONF: EXECUTION_CLASS=container written, inference node restarted"
  sleep 20
fi

echo "=== check"
echo "control plane: $(onprem-ai-ctl version 2>/dev/null || echo '?')   inference node: $(onprem-ai-node version 2>/dev/null || echo '?')"
[ "$(systemctl is-active onprem-ai-inference-node)" = active ] || { echo "FAIL  service onprem-ai-inference-node is $(systemctl is-active onprem-ai-inference-node)"; FAIL=1; }
onprem-ai-node doctor --verify-containers || { echo "FAIL  onprem-ai-node doctor --verify-containers"; FAIL=1; }
for p in 443 3443; do
  ss -Hltn "sport = :$p" | grep -q . || { echo "FAIL  nothing listens on port $p"; FAIL=1; }
done
[ $FAIL = 0 ] || { echo "=== FAILED"; exit 1; }
[ $INSTALLED = 1 ] && { echo "=== DONE"; exit 0; }
echo "=== DONE. NEXT, at once: create the first administrator (on the operator's computer: platform-admin.sh, 05 section 4). Until one exists, anybody who reaches port 3443 can create it."
