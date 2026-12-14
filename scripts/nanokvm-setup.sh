#!/bin/bash
# 02 Assembly, "Remote access with the NanoKVM": give the NanoKVM's `admin` account a new
# random password and switch on its agent interface (MCP), without anybody, person or AI
# agent, ever seeing the password or the key. Runs on the operator's computer (macOS or
# Linux), not on the S2: the NanoKVM is reached over the management network.
#
#   bash nanokvm-setup.sh <nanokvm address> <host name> --op-vault <vault>   # 1Password CLI
#   bash nanokvm-setup.sh <nanokvm address> <host name>                      # any other manager:
#   bash nanokvm-setup.sh <nanokvm address> <host name> --stored             #   store by hand, then this
#
# Needs NanoKVM application 2.5.0 or newer (the first with MCP): it stops and says so on an
# older one. Update it first in the NanoKVM's web page (Settings, Check for updates).
#
# What it does, in this order:
#   1. Generates the password into a file only the current user can read
#      ($S2_SECRETS_DIR/<host name>/nanokvm-admin.pw).
#   2. Logs in (with that password, or with the factory one), switches MCP on and saves
#      the device's API key to $S2_SECRETS_DIR/<host name>/nanokvm-mcp.key.
#   3. Stores both in the password manager BEFORE the password is changed. With
#      --op-vault it creates the entry "<host name> - NanoKVM" itself and proves by
#      checksum that the stored values equal the files. Without it, it stops and asks
#      you to store the two files, then to run it again with --stored.
#   4. Sets the password. The NanoKVM gives the same password to its own root account.
#   5. Checks: the new password logs in, the factory password is refused, the MCP
#      interface answers with the key, SSH on the NanoKVM is off.
#
# Nothing secret is printed, passed as a command argument or put in the environment.
# Safe to run again. Delete the files when the machine is set up:
#   rm -r "$S2_SECRETS_DIR/<host name>"
set -euo pipefail
umask 077

usage() { sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
KVM=${1:-}; NAME=${2:-}; [ -n "$KVM" ] && [ -n "$NAME" ] || usage; shift 2
VAULT=''; STORED=0
while [ $# -gt 0 ]; do
  case $1 in
    --op-vault) VAULT=${2:-}; [ -n "$VAULT" ] || usage; shift 2 ;;
    --stored)   STORED=1; shift ;;
    *) usage ;;
  esac
done

for tool in curl grep sed tr cut head openssl; do
  command -v "$tool" >/dev/null || { echo "STOP: '$tool' is not installed on this computer."; exit 1; }
done
if command -v sha256sum >/dev/null; then sha() { sha256sum | cut -c1-64; }
elif command -v shasum >/dev/null; then sha() { shasum -a 256 | cut -c1-64; }
else echo "STOP: neither sha256sum nor shasum is installed on this computer."; exit 1; fi
if [ -n "$VAULT" ]; then
  command -v op >/dev/null || { echo "STOP: --op-vault needs the 1Password CLI ('op'): https://developer.1password.com/docs/cli/get-started/"; exit 1; }
  op vault get "$VAULT" >/dev/null 2>&1 || { echo "STOP: 1Password vault '$VAULT' not found, or 'op' is not signed in."; exit 1; }
fi

DIR=${S2_SECRETS_DIR:-$HOME/.local/state/s2-bringup}/$NAME
mkdir -p "$DIR"; chmod 700 "$DIR"
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
BASE="http://$KVM"
ENTRY="$NAME - NanoKVM"
PW=$DIR/nanokvm-admin.pw; KEY=$DIR/nanokvm-mcp.key
printf %s admin > "$WORK/factory"          # factory login admin / admin (public, from the manual)

curl -s -m 10 -o /dev/null "$BASE/" || { echo "STOP: no answer from $BASE/. Is the address right and the NanoKVM started (about 30 s after power)?"; exit 1; }
code=$(curl -s -m 10 -o /dev/null -w '%{http_code}' "$BASE/api/mcp") || code=000
[ "$code" != 404 ] || { echo "STOP: this NanoKVM has no MCP interface (application older than 2.5.0). Update it in its web page first: Settings, Check for updates."; exit 1; }

# --- 1. Generate -------------------------------------------------------------------------
# Letters and digits only, without y and z (they swap between keyboard layouts) and
# without look-alikes (l I O 0 o 1).
ALPHABET='abcdefghijkmnpqrstuvwxABCDEFGHJKLMNPQRSTUVWX23456789'
if [ -s "$PW" ]; then
  echo "kept the existing password file $PW"
else
  while :; do
    p=$(head -c 2048 /dev/urandom | LC_ALL=C tr -dc "$ALPHABET" | cut -c1-20)
    [ ${#p} -eq 20 ] || continue
    case $p in *[a-x]*) ;; *) continue ;; esac
    case $p in *[A-X]*) ;; *) continue ;; esac
    case $p in *[2-9]*) ;; *) continue ;; esac
    printf %s "$p" > "$PW"; break
  done
  unset p; echo "generated: $PW (not shown)"
fi

# --- helpers -----------------------------------------------------------------------------
# The web page does not send a password as it is: it wraps it with a fixed, public key
# (the same for every NanoKVM, so it hides nothing on the network) and URL-encodes it.
# wrapped <file>: prints that form of the password in <file>.
wrapped() {
  openssl enc -aes-256-cbc -md md5 -salt -pass pass:nanokvm-sipeed-2024 -base64 -A < "$1" 2>/dev/null |
    sed -e 's/+/%2B/g' -e 's|/|%2F|g' -e 's/=/%3D/g'
}
# login <file with the password>: opens a session (cookie file). Returns 1 when refused.
login() {
  rm -f "$WORK/jar"
  printf '{"username":"admin","password":"%s"}' "$(wrapped "$1")" > "$WORK/login.json"
  curl -s -m 20 -c "$WORK/jar" -o "$WORK/body" -X POST -H 'Content-Type: application/json' \
    --data @"$WORK/login.json" "$BASE/api/auth/login" || true
  rm -f "$WORK/login.json"
  grep -q '"code":0' "$WORK/body" 2>/dev/null
}
api() { curl -s -m 30 -b "$WORK/jar" "$@"; }       # api [curl options] <url>
logout() { api -o /dev/null -X POST "$BASE/api/auth/logout" || true; rm -f "$WORK/jar"; }

# --- 2. MCP on, key to a file ------------------------------------------------------------
if login "$PW"; then HAVE=new
elif login "$WORK/factory"; then HAVE=factory
else
  echo "STOP: neither the password from $PW nor the factory password is accepted. Somebody set another one: find it in the password manager, or reset it with the NanoKVM's BOOT button (hold 10 s)."
  exit 1
fi
api -o "$WORK/mcp" "$BASE/api/mcp/config"
if ! grep -q '"enabled":true' "$WORK/mcp"; then
  api -o /dev/null -X POST -H 'Content-Type: application/json' --data '{"enabled":true}' "$BASE/api/mcp/config"
  api -o "$WORK/mcp" "$BASE/api/mcp/config"
  grep -q '"enabled":true' "$WORK/mcp" || { logout; echo "STOP: the NanoKVM did not switch MCP on."; exit 1; }
  echo "MCP: switched on"
else
  echo "MCP: already on"
fi
grep -o '"apiKey":"[^"]*"' "$WORK/mcp" | cut -d'"' -f4 | tr -d '\n' > "$WORK/key"; rm -f "$WORK/mcp"
[ -s "$WORK/key" ] || { logout; echo "STOP: the NanoKVM gave no MCP API key."; exit 1; }
if [ -s "$KEY" ] && [ "$(sha < "$KEY")" != "$(sha < "$WORK/key")" ]; then
  echo "note: the NanoKVM's MCP key differs from $KEY (it was regenerated); the file now holds the current one"
fi
mv "$WORK/key" "$KEY"; echo "MCP key: $KEY (not shown)"
logout

# --- 3. Store before the password is changed ---------------------------------------------
if [ -n "$VAULT" ]; then
  if ! op item get "$ENTRY" --vault "$VAULT" >/dev/null 2>&1; then
    printf '{"title":"%s","category":"LOGIN","urls":[{"label":"website","primary":true,"href":"%s"}],"sections":[{"id":"agent","label":"Agent interface"}],"fields":[{"id":"username","type":"STRING","purpose":"USERNAME","label":"username","value":"admin"},{"id":"password","type":"CONCEALED","purpose":"PASSWORD","label":"password","value":"%s"},{"id":"mcpkey","section":{"id":"agent"},"type":"CONCEALED","label":"MCP API key","value":"%s"},{"id":"notesPlain","type":"STRING","purpose":"NOTES","label":"notesPlain","value":"NanoKVM of %s. The admin password is also the root password of the NanoKVM itself. MCP endpoint: /api/mcp, header Authorization: Bearer <MCP API key>."}]}' \
      "$ENTRY" "$BASE" "$(cat "$PW")" "$(cat "$KEY")" "$NAME" > "$WORK/item.json"
    op item create --vault "$VAULT" --template "$WORK/item.json" >/dev/null
    rm -f "$WORK/item.json"
    echo "1Password: created \"$ENTRY\" in vault \"$VAULT\""
  else
    echo "1Password: \"$ENTRY\" already exists in vault \"$VAULT\""
  fi
  same() { [ "$(op read "$1" | tr -d '\n' | sha)" = "$(sha < "$2")" ]; }
  same "op://$VAULT/$ENTRY/password" "$PW" ||
    { echo "STOP: the password in 1Password entry \"$ENTRY\" differs from $PW. The NanoKVM's password was not changed."; exit 1; }
  same "op://$VAULT/$ENTRY/Agent interface/MCP API key" "$KEY" ||
    { echo "STOP: the MCP key in 1Password entry \"$ENTRY\" differs from $KEY (regenerated on the device?). Correct the entry, then run this again. The NanoKVM's password was not changed."; exit 1; }
  echo "1Password: stored values equal the files (checksum)"
elif [ $STORED -eq 0 ]; then
  cat <<X

STOP: store the password and the key in your password manager now, before the NanoKVM
gets the password.
  entry name: $ENTRY   (it goes into the machine record; the secrets never do)
  files:      $PW      (user admin)
              $KEY     (MCP API key)
Copy them without showing them, for example:
  macOS:  pbcopy < "$PW"
  Linux:  wl-copy < "$PW"      (or: xclip -selection clipboard < ...)
Then run this again with --stored. The NanoKVM's password was not changed.
X
  exit 3
fi

# --- 4. Set, 5. check --------------------------------------------------------------------
FAILED=0
if [ "$HAVE" = new ]; then
  echo "admin: already has the password from the file"
else
  login "$WORK/factory" || { echo "STOP: the factory login stopped working in the meantime."; exit 1; }
  printf '{"currentPassword":"%s","password":"%s"}' "$(wrapped "$WORK/factory")" "$(wrapped "$PW")" > "$WORK/change.json"
  api -o "$WORK/body" -X POST -H 'Content-Type: application/json' --data @"$WORK/change.json" "$BASE/api/auth/password" || true
  rm -f "$WORK/change.json"
  if grep -q '"code":0' "$WORK/body"; then echo "admin: new password set"
  else echo "FAIL admin: the NanoKVM refused the password change: $(cut -c1-120 "$WORK/body")"; FAILED=1; fi
  rm -f "$WORK/jar"
fi

if login "$PW"; then
  api -o "$WORK/body" "$BASE/api/auth/account"
  grep -q '"username":"admin"' "$WORK/body" && echo "PASS admin: new password logs in" || { echo "FAIL admin: logged in, but the account request failed"; FAILED=1; }
  api -o "$WORK/body" "$BASE/api/vm/ssh"
  grep -q '"enabled":false' "$WORK/body" && echo "PASS SSH on the NanoKVM is off" || { echo "FAIL SSH on the NanoKVM is on: switch it off in Settings, Device (it is a root shell with the same password)"; FAILED=1; }
  logout
else
  echo "FAIL admin: the new password is refused"; FAILED=1
fi
if login "$WORK/factory"; then logout; echo "FAIL admin: the factory password is still accepted"; FAILED=1
else echo "PASS admin: factory password refused"; fi

printf 'Authorization: Bearer %s\n' "$(cat "$KEY")" > "$WORK/auth"
code=$(curl -s -m 20 -o "$WORK/body" -w '%{http_code}' -X POST -H @"$WORK/auth" -H 'Content-Type: application/json' \
  -H 'Accept: application/json, text/event-stream' \
  --data '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"nanokvm-setup","version":"1"}}}' \
  "$BASE/api/mcp") || code=000
rm -f "$WORK/auth"
[ "$code" = 200 ] && grep -q '"serverInfo"' "$WORK/body" && echo "PASS MCP answers with the key ($BASE/api/mcp)" || { echo "FAIL MCP answered $code with the key"; FAILED=1; }

[ $FAILED -eq 0 ] || { echo; echo "NOT DONE: see FAIL above. The files stay in $DIR."; exit 1; }
echo
echo "Done. Password manager entry: \"$ENTRY\". Write the entry name into the machine record."
echo "When the machine is set up, delete the files: rm -r \"$DIR\""
