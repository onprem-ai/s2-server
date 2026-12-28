#!/bin/bash
# s2-server 04-provisioning.md Phase 5, "Docker's address pool": every Docker network, the
# default bridge included, from one fixed range that no network of the site uses.
# Without it Docker takes 172.17.0.0/16, 172.18.0.0/16, ... in turn, and a site network in
# 172.16.0.0/12 can lie inside a container network: containers then cannot answer clients there.
#   bash ~/s2-scripts/run.sh docker-pool                                  # pool 10.248.0.0/16
#   S2_DOCKER_POOL=<network>/<prefix> bash ~/s2-scripts/run.sh docker-pool  # another one
# Stops when the pool overlaps an address or route of the machine. Ends with every network
# still outside the pool and how to move it; exit 0 only when none is left.
set -euo pipefail
POOL=${S2_DOCKER_POOL:-10.248.0.0/16}; SIZE=24
command -v docker >/dev/null || { echo "STOP: Docker missing: run provision-phase-5.sh first"; exit 1; }
F=/etc/docker/daemon.json

echo "=== The pool $POOL against the machine's own addresses and routes"
ip -j addr > /tmp/s2-addr.json; ip -j route > /tmp/s2-route.json
python3 - "$POOL" <<'EOF'
import ipaddress, json, sys
pool = ipaddress.ip_network(sys.argv[1])
own = lambda dev: dev == "docker0" or dev.startswith(("br-", "veth"))
nets = []
for i in json.load(open("/tmp/s2-addr.json")):
    if own(i["ifname"]): continue
    for a in i.get("addr_info", []):
        if a["family"] == "inet": nets.append((i["ifname"], ipaddress.ip_network(f'{a["local"]}/{a["prefixlen"]}', strict=False)))
for r in json.load(open("/tmp/s2-route.json")):
    if r["dst"] != "default" and not own(r.get("dev", "")): nets.append((r.get("dev", "?"), ipaddress.ip_network(r["dst"], strict=False)))
bad = sorted({f"{d} {n}" for d, n in nets if n.overlaps(pool)})
if bad: print("STOP: the pool overlaps:", "; ".join(bad), "\nChoose another with S2_DOCKER_POOL=<network>/<prefix>."); sys.exit(1)
print("no overlap")
EOF

echo "=== $F"
[ -f "$F" ] || echo '{}' > "$F"
cp -n "$F" "$F.bak-before-address-pool" || true
python3 - "$F" "$POOL" "$SIZE" <<'EOF'
import ipaddress, json, sys
f, pool, size = sys.argv[1], ipaddress.ip_network(sys.argv[2]), int(sys.argv[3])
d = json.load(open(f)); before = json.dumps(d, sort_keys=True)
d["default-address-pools"] = [{"base": str(pool), "size": size}]
last = list(pool.subnets(new_prefix=size))[-1]                # the default bridge: the pool's last /24
d["bip"] = f"{last.network_address + 1}/{size}"
json.dump(d, open(f, "w"), indent=2); open(f, "a").write("\n")
print("changed" if json.dumps(d, sort_keys=True) != before else "unchanged", json.dumps({k: d[k] for k in ("default-address-pools", "bip")}))
EOF
systemctl restart docker
docker info >/dev/null

echo "=== Networks outside the pool"
LEFT=0
for n in $(docker network ls -q --filter driver=bridge); do
  read -r name sub < <(docker network inspect -f '{{.Name}} {{range .IPAM.Config}}{{.Subnet}} {{end}}' "$n")
  python3 -c "import ipaddress,sys; sys.exit(0 if ipaddress.ip_network('$sub').subnet_of(ipaddress.ip_network('$POOL')) else 1)" && { echo "in pool  $name $sub"; continue; }
  LEFT=$((LEFT+1)); echo "OUTSIDE  $name $sub"
done
if [ $LEFT != 0 ]; then
  cat <<'EOF'
A network keeps its subnet until it is made again:
  onprem-ai-control-plane_default   sudo onprem-ai-ctl uninstall && sudo onprem-ai-ctl install   (data stays)
  onprem-ai-replica-...             undeploy and deploy that model again in the control plane
Then run this step again: it ends with exit 0 when no network is left outside.
EOF
fi
exit $LEFT
