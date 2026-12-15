#!/bin/bash
# 05 section 4, "Hand off: install the platform", for a machine that is control plane and
# inference node at once: the two ports in the firewall, the installer, models in
# containers (EXECUTION_CLASS=container), then `doctor --verify-containers`.
#   bash ~/s2-scripts/run.sh platform
# Before a new install it compares what the release server offers now with what this step
# was last checked against (the two CHECKED_ values). Anything new: it stops and changes
# nothing. Then follow 05 section 4, "Check for changes first": read what changed, tell
# the operator, propose the update of this repository. After the operator's decision:
#   S2_PLATFORM_CHANGES_ACCEPTED=yes bash ~/s2-scripts/run.sh platform     # install the current release anyway
#   S2_PLATFORM_RELEASE=<X.Y.Z> bash ~/s2-scripts/run.sh platform          # install this release
# Needs internet (installer, release, images). Safe to run again: an installed platform is
# not installed again, the setting is written once, the checks run every time.
set -euo pipefail
export PATH="$PATH:/usr/local/bin"   # sudo's secure_path leaves it out on Rocky Linux
. /etc/os-release
FAIL=0
# What this step was last checked against. The installer is one file for every release and
# changes on its own, so both count. Update them only together with the review in 05.
CHECKED_RELEASE=5.10.5
CHECKED_INSTALLER_SHA256=ab45adec1d068b147563bddedbbe82ff4b24640e8728605904dde1843935f5c7
RELEASE=${S2_PLATFORM_RELEASE:-}
INSTALLED=0
if command -v onprem-ai-ctl >/dev/null && command -v onprem-ai-node >/dev/null; then INSTALLED=1; fi

if [ $INSTALLED = 0 ]; then
  echo "=== changes since this step was last checked (release $CHECKED_RELEASE)"
  T=$(mktemp); trap 'rm -f "$T"' EXIT
  curl -fsSL -m 60 https://get.onprem.ai/platform -o "$T" || { echo "STOP: get.onprem.ai not reachable (the install needs internet)"; exit 1; }
  case "$(uname -m)" in x86_64) A=amd64;; *) A=arm64;; esac
  NOW=$(curl -fsS -m 30 -H 'Content-Type: application/json' \
    -d "{\"channel\": \"stable\", \"control_planes\": [{\"operating_system\": \"linux\", \"architecture\": \"$A\"}]}" \
    https://get.onprem.ai/v1/updates/get-next-update | python3 -c 'import json,sys; print(json.load(sys.stdin)["control_planes"][0]["next_release"] or "")') || NOW=
  [[ "$NOW" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "STOP: the release server did not name the current release"; exit 1; }
  SHA=$(sha256sum "$T" | cut -c1-64)
  NEW=0
  if [ "$NOW" = "$CHECKED_RELEASE" ]; then echo "release:   $NOW, checked"; else echo "release:   CHANGED, $CHECKED_RELEASE -> $NOW"; NEW=1; fi
  if [ "$SHA" = "$CHECKED_INSTALLER_SHA256" ]; then echo "installer: checked"; else echo "installer: CHANGED, sha256 now $SHA"; NEW=1; fi
  if [ $NEW = 1 ] && [ -z "$RELEASE" ] && [ "${S2_PLATFORM_CHANGES_ACCEPTED:-}" != yes ]; then
    echo "STOP: nothing was changed on this machine. Review the changes and ask the operator: 05 section 4, \"Check for changes first\"."
    exit 1
  fi
  RELEASE=${RELEASE:-$NOW}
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

if [ $INSTALLED = 1 ]; then
  echo "=== platform already installed: installer skipped"
else
  echo "=== installer, release $RELEASE"
  sh "$T" --release "$RELEASE"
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
echo "control plane: $(onprem-ai-ctl --version 2>/dev/null || echo '?')   inference node: $(onprem-ai-node --version 2>/dev/null || echo '?')"
[ "$(systemctl is-active onprem-ai-inference-node)" = active ] || { echo "FAIL  service onprem-ai-inference-node is $(systemctl is-active onprem-ai-inference-node)"; FAIL=1; }
onprem-ai-node doctor --verify-containers || { echo "FAIL  onprem-ai-node doctor --verify-containers"; FAIL=1; }
for p in 443 3443; do
  ss -Hltn "sport = :$p" | grep -q . || { echo "FAIL  nothing listens on port $p"; FAIL=1; }
done
[ $FAIL = 0 ] || { echo "=== FAILED"; exit 1; }
echo "=== DONE. NEXT, at once: create the first administrator (on the operator's computer: platform-admin.sh, 05 section 4). Until one exists, anybody who reaches port 3443 can create it."
