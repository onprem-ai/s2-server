#!/bin/bash
# 05 section 4, "First administrator": create the platform's first administrator, user
# `admin`, with a password nobody, person or AI agent, ever sees. Run it at once after the
# platform install: until an administrator exists, anybody who reaches port 3443 can
# create one. Runs on the operator's computer (macOS or Linux).
#
#   bash platform-admin.sh <host name> <ssh target> --op-vault <vault>   # 1Password CLI
#   bash platform-admin.sh <host name> <ssh target>                      # any other manager: generates and stops;
#   bash platform-admin.sh <host name> <ssh target> --stored             #   store by hand, then this
#
# What it does:
#   1. Asks the machine whether the first setup is still open. If not, it stops: an
#      administrator exists, and this script changes no existing account.
#   2. Generates the password into a file only the current user can read
#      ($S2_SECRETS_DIR/<host name>/platform-admin.pw) and stores it first.
#   3. Creates the administrator over SSH, on the machine's own loopback address: the
#      password never crosses a connection whose certificate nobody has checked yet.
#   4. Proves it: signs in with the stored password, and the setup is closed.
#
# The password is never printed and never passed as a command argument. Delete the file
# when the machine is set up: rm -r "$S2_SECRETS_DIR/<host name>"
set -euo pipefail
umask 077

usage() { sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
NAME=${1:-}; HOST=${2:-}; [ -n "$NAME" ] && [ -n "$HOST" ] || usage; shift 2
VAULT=''; STORED=0
while [ $# -gt 0 ]; do
  case $1 in
    --op-vault) VAULT=${2:-}; [ -n "$VAULT" ] || usage; shift 2 ;;
    --stored)   STORED=1; shift ;;
    *) usage ;;
  esac
done
PLATFORM_USER=admin
if command -v sha256sum >/dev/null; then sha() { sha256sum | cut -c1-64; }
elif command -v shasum >/dev/null; then sha() { shasum -a 256 | cut -c1-64; }
else echo "STOP: neither sha256sum nor shasum is installed on this computer."; exit 1; fi
if [ -n "$VAULT" ]; then
  op vault get "$VAULT" >/dev/null 2>&1 || { echo "STOP: 1Password vault '$VAULT' not found, or 'op' is not installed or not signed in."; exit 1; }
fi

API=https://127.0.0.1:3443/api/auth
setup_open() { # prints true or false
  ssh "$HOST" "curl -sk -m 20 $API/status" | grep -oE '"setup_required": ?(true|false)' | grep -oE 'true|false' ||
    { echo "STOP: the platform on '$HOST' did not answer (installed? SSH login ok?)" >&2; return 1; }
}
OPEN=$(setup_open)
[ "$OPEN" = true ] || { echo "STOP: an administrator exists already on this platform. Nothing was changed."; exit 1; }

DIR=${S2_SECRETS_DIR:-$HOME/.local/state/s2-bringup}/$NAME
mkdir -p "$DIR"; chmod 700 "$DIR"
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
FILE=$DIR/platform-admin.pw
ENTRY="$NAME - platform admin"
if [ -s "$FILE" ]; then echo "kept the existing password file $FILE"
else
  p=''
  while [ ${#p} -ne 28 ]; do p=$(head -c 4096 /dev/urandom | LC_ALL=C tr -dc 'abcdefghijkmnpqrstuvwxABCDEFGHJKLMNPQRSTUVWX23456789' | cut -c1-28); done
  printf %s "$p" > "$FILE"; p=''
  echo "generated: $FILE (not shown)"
fi

if [ -n "$VAULT" ]; then
  if ! op item get "$ENTRY" --vault "$VAULT" >/dev/null 2>&1; then
    printf '{"title":"%s","category":"LOGIN","fields":[{"id":"username","type":"STRING","purpose":"USERNAME","label":"username","value":"%s"},{"id":"password","type":"CONCEALED","purpose":"PASSWORD","label":"password","value":"%s"},{"id":"notesPlain","type":"STRING","purpose":"NOTES","label":"notesPlain","value":"First administrator of the onprem.ai platform on %s (control plane, port 3443)."}]}' \
      "$ENTRY" "$PLATFORM_USER" "$(cat "$FILE")" "$NAME" > "$WORK/item.json"
    op item create --vault "$VAULT" --template "$WORK/item.json" >/dev/null
    rm -f "$WORK/item.json"
    echo "1Password: created \"$ENTRY\" in vault \"$VAULT\""
  fi
  [ "$(op read "op://$VAULT/$ENTRY/password" | tr -d '\n' | sha)" = "$(sha < "$FILE")" ] ||
    { echo "STOP: the password in 1Password entry \"$ENTRY\" differs from $FILE. Nothing was changed on the machine."; exit 1; }
  echo "1Password: stored value equals the file (checksum)"
elif [ $STORED -eq 0 ]; then
  cat <<X
Store the password in your password manager now.
  entry name: $ENTRY      user: $PLATFORM_USER      file: $FILE
Then run this again with --stored. Nothing was changed on the machine.
The setup is still open until then: do not leave the machine like this.
X
  exit 0
fi

send() { # $1 = setup or login; prints the HTTP status
  printf '{"username":"%s","password":"%s"}' "$PLATFORM_USER" "$(cat "$FILE")" |
    ssh "$HOST" "curl -sk -m 30 -o /dev/null -w '%{http_code}' -H 'Content-Type: application/json' -d @- $API/$1"
}
code=$(send setup); [ "$code" = 201 ] || { echo "STOP: creating the administrator failed (HTTP $code)"; exit 1; }
code=$(send login); [ "$code" = 200 ] || { echo "STOP: the administrator was created, but signing in failed (HTTP $code)"; exit 1; }
[ "$(setup_open)" = false ] || { echo "STOP: the setup is still open"; exit 1; }
echo "Done. Administrator \"$PLATFORM_USER\" created, sign-in works, the setup is closed."
echo "Write the entry name \"$ENTRY\" into the machine record."
