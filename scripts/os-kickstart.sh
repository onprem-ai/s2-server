#!/bin/bash
# 04 Provisioning, Phase 1: make the kickstart file that installs Rocky Linux 10 on one
# S2 without a person choosing anything in the installer, and serve it to the installer.
# Every machine gets the same install: the template scripts/kickstart/rocky10.ks.in
# decides it, this script only fills in the machine's name and credentials.
# Runs on the operator's computer (macOS or Linux), in the same network as the S2.
#
#   bash os-kickstart.sh <host name> --release <x.y> --serve <this computer's address>
#   bash os-kickstart.sh <host name> --release <x.y> --raid0 --ssh-key ~/.ssh/id_ed25519.pub --serve <address>
#   bash os-kickstart.sh <host name> --release <x.y> --serve <address> --serve-on <ssh host>
#
#   --release <x.y>    the Rocky Linux release of the install image, on a stick or attached
#                      through the IPMI card (its boot menu says "Install Rocky Linux x.y"):
#                      the packages must match the installer
#   --raid0            compute-only node: RAID 0 instead of the RAID 1 mirror
#                      (options/raid0-compute-only.md)
#   --ssh-key <file>   public key that may log in as ops (otherwise: ssh-copy-id later)
#   --timezone <zone>  default UTC
#   --serve <address>[:port]   serve the file over HTTP until Ctrl+C (default port 8017)
#   --serve-on <ssh host>      serve it from that machine instead of this computer, for an
#                      operator who is not in the S2's network: <address> is then that
#                      machine's address there. Needs SSH access and python3 on it; the
#                      copy on it is deleted when the serving ends.
#
# Needs the password file of scripts/ops-password.sh; the password goes into the
# kickstart only as a SHA-512 hash and is never shown. Needs the recovery passphrase of
# scripts/disk-password.sh to exist too: the disks are encrypted, and the passphrase that
# opens them without the TPM must be stored before they are. The kickstart itself carries
# only a throwaway install passphrase, made here (kickstart/disk-install.pw), which
# `run.sh disk-encryption` removes on the machine after the first boot. The kickstart
# file is written to $S2_SECRETS_DIR/<host name>/kickstart/ks.cfg. Safe to run again:
# the file is made anew, the install passphrase is kept.
set -euo pipefail
umask 077

usage() { sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
NAME=${1:-}; [ -n "$NAME" ] || usage; shift
RELEASE=''; LAYOUT=raid1; KEYFILE=''; ZONE=UTC; SERVE=''; SERVE_ON=''
while [ $# -gt 0 ]; do
  case $1 in
    --release)  RELEASE=${2:-}; [ -n "$RELEASE" ] || usage; shift 2 ;;
    --raid0)    LAYOUT=raid0; shift ;;
    --ssh-key)  KEYFILE=${2:-}; [ -n "$KEYFILE" ] || usage; shift 2 ;;
    --timezone) ZONE=${2:-}; [ -n "$ZONE" ] || usage; shift 2 ;;
    --serve)    SERVE=${2:-}; [ -n "$SERVE" ] || usage; shift 2 ;;
    --serve-on) SERVE_ON=${2:-}; [ -n "$SERVE_ON" ] || usage; shift 2 ;;
    *) usage ;;
  esac
done
[ -n "$RELEASE" ] || { echo "STOP: --release <x.y> is required: the release the install image shows in its boot menu."; exit 1; }
[ -z "$SERVE_ON" ] || [ -n "$SERVE" ] || { echo "STOP: --serve-on needs --serve <address>: the address of that machine in the S2's network."; exit 1; }
[[ -z $SERVE_ON || $SERVE_ON =~ ^[A-Za-z0-9._@-]+$ ]] || { echo "STOP: --serve-on '$SERVE_ON' does not look like an SSH host (name, or user@name)."; exit 1; }
[[ $RELEASE =~ ^10\.[0-9]+$ ]] || { echo "STOP: --release must look like 10.2 (Rocky Linux 10 only)."; exit 1; }
[[ $NAME =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?$ ]] || { echo "STOP: host name '$NAME': lower-case letters, digits and '-' only."; exit 1; }
[[ $ZONE =~ ^[A-Za-z0-9_+/-]+$ ]] || { echo "STOP: time zone '$ZONE' does not look like a zone name (for example UTC or Europe/Zurich)."; exit 1; }

for tool in curl python3 sed; do
  command -v "$tool" >/dev/null || { echo "STOP: '$tool' is not installed on this computer."; exit 1; }
done
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
TEMPLATE=$HERE/kickstart/rocky10.ks.in
STORAGE=$HERE/kickstart/storage-$LAYOUT.ks
for f in "$TEMPLATE" "$STORAGE"; do [ -r "$f" ] || { echo "STOP: $f is missing: run this script from the repository's scripts/ folder."; exit 1; }; done

DIR=${S2_SECRETS_DIR:-$HOME/.local/state/s2-bringup}/$NAME
PWFILE=$DIR/os-ops.pw
[ -s "$PWFILE" ] || { echo "STOP: $PWFILE is missing: run ops-password.sh $NAME first."; exit 1; }
[ -s "$DIR/os-disk.pw" ] || { echo "STOP: $DIR/os-disk.pw is missing: run disk-password.sh $NAME first (the disks are encrypted; their recovery passphrase is stored before the install)."; exit 1; }
if [ -n "$KEYFILE" ]; then
  [ -r "$KEYFILE" ] || { echo "STOP: cannot read the public key file $KEYFILE."; exit 1; }
  grep -qE '^(ssh-(ed25519|rsa)|ecdsa-sha2-[a-z0-9-]+|sk-[a-z0-9@.-]+) [A-Za-z0-9+/=]+( .*)?$' "$KEYFILE" ||
    { echo "STOP: $KEYFILE does not hold one public key line (a private key must never go here)."; exit 1; }
  [ "$(grep -c . "$KEYFILE")" = 1 ] || { echo "STOP: $KEYFILE holds more than one line; give a file with exactly one public key."; exit 1; }
fi

# The packages come from the release's own tree: the current tree while the release is
# the newest, the vault once a newer one replaced it. The default mirror list only
# answers for the newest release, and an installer without a package source waits
# without saying why.
BASE=''
for root in "https://dl.rockylinux.org/pub/rocky/$RELEASE" "https://dl.rockylinux.org/vault/rocky/$RELEASE"; do
  if curl -fsIL -m 20 -o /dev/null "$root/BaseOS/x86_64/os/repodata/repomd.xml" &&
     curl -fsIL -m 20 -o /dev/null "$root/AppStream/x86_64/os/repodata/repomd.xml"; then BASE=$root; break; fi
done
[ -n "$BASE" ] || { echo "STOP: no package tree found for Rocky Linux $RELEASE under dl.rockylinux.org (pub or vault). Check the release and this computer's internet access."; exit 1; }

# SHA-512 crypt hash of the password, from the file, never shown. macOS ships LibreSSL,
# whose 'passwd' has no -6: an OpenSSL 1.1.1 or newer is looked for as well.
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
HASHED=0
for o in openssl /opt/homebrew/opt/openssl@3/bin/openssl /usr/local/opt/openssl@3/bin/openssl /opt/homebrew/bin/openssl /usr/local/bin/openssl; do
  command -v "$o" >/dev/null 2>&1 || continue
  if "$o" passwd -6 -stdin < "$PWFILE" > "$WORK/hash" 2>/dev/null && grep -q '^\$6\$' "$WORK/hash"; then HASHED=1; break; fi
done
if [ $HASHED = 0 ]; then
  python3 - "$PWFILE" > "$WORK/hash" 2>/dev/null <<'PY' && grep -q '^\$6\$' "$WORK/hash" && HASHED=1 || true
import sys
pw = open(sys.argv[1]).read()
try:
    from passlib.hash import sha512_crypt
    print(sha512_crypt.using(rounds=5000).hash(pw))
except ImportError:
    import crypt
    print(crypt.crypt(pw, crypt.mksalt(crypt.METHOD_SHA512)))
PY
fi
[ $HASHED = 1 ] || { echo "STOP: no tool here can make a SHA-512 password hash. Install OpenSSL 1.1.1 or newer (macOS: brew install openssl@3) or the Python package 'passlib'."; exit 1; }

VERSION=$(git -C "$HERE" describe --always --dirty 2>/dev/null || echo unknown)
OUT=$DIR/kickstart; mkdir -p "$OUT"; chmod 700 "$OUT"

# The install passphrase of the encrypted disks: random, used by the installer and by the
# TPM binding in the kickstart, removed from the disks after the first boot. Kept across
# runs, so the file always matches a machine installed from an earlier run. Same
# alphabet as the other passwords (credentials.md): it may have to be typed at the
# console once, if the first boot does not unlock by itself.
INSTALLPW=$OUT/disk-install.pw
if [ ! -s "$INSTALLPW" ]; then
  while :; do
    p=$(head -c 4096 /dev/urandom | LC_ALL=C tr -dc 'abcdefghijkmnpqrstuvwxABCDEFGHJKLMNPQRSTUVWX23456789' | cut -c1-24)
    [ ${#p} -eq 24 ] || continue
    printf %s "$p" > "$INSTALLPW"; p=''; break
  done
fi
chmod 600 "$INSTALLPW"
python3 - "$TEMPLATE" "$STORAGE" "$WORK/hash" "$OUT/ks.cfg" "$NAME" "$RELEASE" "$LAYOUT" "$ZONE" "$BASE" "$VERSION" "$KEYFILE" "$INSTALLPW" <<'PY'
import sys
template, storage, hashfile, out, name, release, layout, zone, base, version, keyfile, installpw = sys.argv[1:13]
key = ''
if keyfile:
    key = 'sshkey --username=ops "%s"' % open(keyfile).read().strip()
post = ''
if layout == 'raid0':
    # options/raid0-compute-only.md: the choice is marked on the machine, as
    # scripts/mark-raid0-compute-only.sh does, so the host checks expect RAID 0.
    post = 'echo "RAID 0 on purpose: compute-only node, no data that exists only here ($(date +%F))" > /etc/onprem-ai/raid0-compute-only'
fields = {
    '@HOSTNAME@': name, '@RELEASE@': release, '@LAYOUT@': layout, '@TIMEZONE@': zone,
    '@BASEOS_URL@': base + '/BaseOS/x86_64/os/', '@APPSTREAM_URL@': base + '/AppStream/x86_64/os/',
    '@REPO_VERSION@': version, '@OPS_HASH@': open(hashfile).read().strip(),
    '@SSHKEY_LINE@': key, '@STORAGE@': open(storage).read().rstrip('\n'), '@POST_EXTRA@': post,
    # after @STORAGE@: the storage layout carries this field too
    '@DISK_INSTALL_PASSPHRASE@': open(installpw).read().strip(),
}
text = open(template).read()
for k, v in fields.items():
    text = text.replace(k, v)
left = [w for w in text.split() if w.startswith('@') and w.endswith('@') and len(w) > 2 and w[1:-1].isupper()]
if left:
    sys.exit('STOP: unfilled fields in the template: %s' % ' '.join(sorted(set(left))))
open(out, 'w').write(text)
PY
chmod 600 "$OUT/ks.cfg"

echo "kickstart for $NAME: $OUT/ks.cfg"
echo "  layout:   $LAYOUT$([ $LAYOUT = raid0 ] && echo '  (compute-only: one failed disk loses the machine)')"
echo "  disks:    encrypted (LUKS2), unlocked by the TPM; install passphrase in $INSTALLPW (not shown)"
echo "  packages: $BASE"
echo "  ssh key:  $([ -n "$KEYFILE" ] && echo "$KEYFILE" || echo 'none (add one after the first boot)')"
echo "  made from s2-server $VERSION"
echo
PORT=8017; ADDR=${SERVE%%:*}
case $SERVE in *:*) PORT=${SERVE##*:} ;; esac
if [ -z "$SERVE" ]; then
  echo "Serve it to the installer: run again with --serve <this computer's address in the S2's network>."
  exit 0
fi
[[ $PORT =~ ^[0-9]+$ ]] || { echo "STOP: port '$PORT' is not a number."; exit 1; }
[[ $ADDR =~ ^[A-Za-z0-9.:-]+$ ]] || { echo "STOP: address '$ADDR' does not look like an address."; exit 1; }

RDIR=''
if [ -n "$SERVE_ON" ]; then
  # The file holds the password hash and the install passphrase: a directory only that
  # user can read, removed when the serving ends, however it ends.
  command -v ssh >/dev/null && command -v scp >/dev/null || { echo "STOP: --serve-on needs ssh and scp on this computer."; exit 1; }
  ssh -o BatchMode=yes "$SERVE_ON" 'command -v python3 >/dev/null' ||
    { echo "STOP: cannot log in to '$SERVE_ON' over SSH without a password prompt, or it has no python3."; exit 1; }
  RDIR=$(ssh -o BatchMode=yes "$SERVE_ON" 'umask 077; mktemp -d "${TMPDIR:-/tmp}/s2-kickstart.XXXXXXXX"')
  [[ $RDIR =~ ^/[A-Za-z0-9._/-]+$ ]] || { echo "STOP: '$SERVE_ON' did not give a temporary directory."; exit 1; }
  remote_cleanup() {
    ssh -o BatchMode=yes "$SERVE_ON" "rm -rf '$RDIR'" 2>/dev/null && echo "Copy on $SERVE_ON deleted." ||
      echo "The copy on $SERVE_ON could NOT be deleted (it holds the password hash and the disks' install passphrase). Delete it by hand: ssh $SERVE_ON rm -rf '$RDIR'"
  }
  trap 'rm -rf "$WORK"; remote_cleanup' EXIT
  scp -q -o BatchMode=yes "$OUT/ks.cfg" "$SERVE_ON:$RDIR/ks.cfg" || { echo "STOP: could not copy the kickstart to '$SERVE_ON'."; exit 1; }
fi

cat <<X
In the installer's boot menu: select "Install Rocky Linux $RELEASE", press e, go to the
end of the line that starts with "linuxefi" (Down, Down, End) and add, after a space:

  inst.ks=http://$ADDR:$PORT/ks.cfg ip=dhcp

Then Ctrl+X. The install runs by itself and the machine restarts into Rocky Linux.
THE TWO NVMe DISKS OF THAT MACHINE ARE ERASED. Boot only the machine you mean.
Serving now$([ -n "$SERVE_ON" ] && echo " from $SERVE_ON"); a line appears below when the installer fetches the file. Stop with Ctrl+C
when the machine has restarted. Keep the folder until "run.sh disk-encryption" has run on
the machine (04 Provisioning, Phase 1, step 6), then delete it: rm -r "$OUT"

X
if [ -n "$SERVE_ON" ]; then
  # -tt: the server on the other machine ends when this window or the connection does.
  ssh -tt -o BatchMode=yes "$SERVE_ON" "exec python3 -m http.server '$PORT' --bind '$ADDR' --directory '$RDIR'" || true
  exit 0
fi
exec python3 -m http.server "$PORT" --bind "$ADDR" --directory "$OUT"
