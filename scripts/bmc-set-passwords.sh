#!/bin/bash
# 02 Assembly, "IPMI and power test", steps 3 to 5: give both administrator accounts of
# the IPMI card (`admin` and `Administrator`) new random passwords, without anybody,
# person or AI agent, ever seeing them. Runs on the operator's computer (macOS or Linux),
# not on the S2: the card is reached over the management network.
#
#   bash bmc-set-passwords.sh <bmc address> <host name> --op-vault <vault>   # 1Password CLI
#   bash bmc-set-passwords.sh <bmc address> <host name>                      # any other manager:
#   bash bmc-set-passwords.sh <bmc address> <host name> --stored             #   store by hand, then this
#
# What it does, in this order:
#   1. Generates one password per account into files only the current user can read
#      ($S2_SECRETS_DIR/<host name>/bmc-admin.pw and bmc-Administrator.pw).
#   2. Stores them in the password manager BEFORE the card is touched: a lost card
#      password cannot be reset from the host (hardware/ipmi-card/README.md, "Lost
#      password"). With --op-vault it creates the entry "<host name> - IPMI" itself and
#      proves by checksum that the stored values equal the files. Without it, it stops
#      and asks you to store the two files, then to run it again with --stored.
#   3. Sets both passwords on the card over Redfish. A session opened with a factory
#      password is allowed exactly one thing: changing its own password.
#   4. Checks: both new passwords log in, both factory passwords are refused.
#
# The passwords are never printed, never passed as a command argument and never put in
# the environment. Safe to run again: an account that already has the password from the
# file is left alone. Delete the files when the machine is set up:
#   rm -r "$S2_SECRETS_DIR/<host name>"
set -euo pipefail
umask 077

usage() { sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
BMC=${1:-}; NAME=${2:-}; [ -n "$BMC" ] && [ -n "$NAME" ] || usage; shift 2
VAULT=''; STORED=0
while [ $# -gt 0 ]; do
  case $1 in
    --op-vault) VAULT=${2:-}; [ -n "$VAULT" ] || usage; shift 2 ;;
    --stored)   STORED=1; shift ;;
    *) usage ;;
  esac
done

for tool in curl grep sed tr cut head; do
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
BASE="https://$BMC"
ENTRY="$NAME - IPMI"

# user : factory password (public, from the card's manual) : file
ACCOUNTS="admin:admin:bmc-admin.pw Administrator:superuser:bmc-Administrator.pw"

# The card answers over https with a self-signed certificate, hence -k.
curl -sk -m 10 -o /dev/null "$BASE/redfish/v1" || { echo "STOP: no answer from $BASE/redfish/v1. Is the address right and the card started (about 70 s after power)?"; exit 1; }

# --- 1. Generate -------------------------------------------------------------------------
# 16 characters: the card stores at most 16 and cuts a longer one off without a message.
# Letters and digits only, without y and z (they swap between keyboard layouts when a
# password is ever typed through a remote console) and without look-alikes (l I O 0 o 1).
ALPHABET='abcdefghijkmnpqrstuvwxABCDEFGHJKLMNPQRSTUVWX23456789'
generate() {
  local p
  while :; do
    p=$(head -c 2048 /dev/urandom | LC_ALL=C tr -dc "$ALPHABET" | cut -c1-16)
    [ ${#p} -eq 16 ] || continue
    case $p in *[a-x]*) ;; *) continue ;; esac
    case $p in *[A-X]*) ;; *) continue ;; esac
    case $p in *[2-9]*) ;; *) continue ;; esac
    printf %s "$p" > "$1"; return
  done
}
NEW=0
for a in $ACCOUNTS; do
  f=$DIR/${a##*:}
  if [ -s "$f" ]; then
    [ "$(wc -c < "$f" | tr -d ' ')" -eq 16 ] || { echo "STOP: $f is not exactly 16 characters. Remove it to generate a new one."; exit 1; }
  else
    generate "$f"; NEW=1
  fi
done
[ $NEW -eq 1 ] && echo "generated: $DIR/bmc-admin.pw, bmc-Administrator.pw (not shown)" || echo "kept the existing password files in $DIR"

# --- 2. Store before the card is touched ------------------------------------------------------
if [ -n "$VAULT" ]; then
  if ! op item get "$ENTRY" --vault "$VAULT" >/dev/null 2>&1; then
    printf '{"title":"%s","category":"LOGIN","urls":[{"label":"website","primary":true,"href":"%s"}],"sections":[{"id":"second","label":"Second account"}],"fields":[{"id":"username","type":"STRING","purpose":"USERNAME","label":"username","value":"admin"},{"id":"password","type":"CONCEALED","purpose":"PASSWORD","label":"password","value":"%s"},{"id":"user2","section":{"id":"second"},"type":"STRING","label":"username","value":"Administrator"},{"id":"pass2","section":{"id":"second"},"type":"CONCEALED","label":"Administrator password","value":"%s"},{"id":"notesPlain","type":"STRING","purpose":"NOTES","label":"notesPlain","value":"IPMI card of %s. The card stores at most 16 characters."}]}' \
      "$ENTRY" "$BASE" "$(cat "$DIR/bmc-admin.pw")" "$(cat "$DIR/bmc-Administrator.pw")" "$NAME" > "$WORK/item.json"
    op item create --vault "$VAULT" --template "$WORK/item.json" >/dev/null
    rm -f "$WORK/item.json"
    echo "1Password: created \"$ENTRY\" in vault \"$VAULT\""
  else
    echo "1Password: \"$ENTRY\" already exists in vault \"$VAULT\""
  fi
  same() { [ "$(op read "$1" | tr -d '\n' | sha)" = "$(sha < "$2")" ]; }
  same "op://$VAULT/$ENTRY/password" "$DIR/bmc-admin.pw" &&
    same "op://$VAULT/$ENTRY/Second account/Administrator password" "$DIR/bmc-Administrator.pw" ||
    { echo "STOP: the passwords in 1Password entry \"$ENTRY\" differ from the files in $DIR. Nothing was changed on the card."; exit 1; }
  echo "1Password: stored values equal the files (checksum)"
elif [ $STORED -eq 0 ]; then
  cat <<X

STOP: store the two passwords in your password manager now, before the card gets them.
  entry name: $ENTRY   (it goes into the machine record; the passwords never do)
  files:      $DIR/bmc-admin.pw            (user admin)
              $DIR/bmc-Administrator.pw    (user Administrator)
Copy them without showing them, for example:
  macOS:  pbcopy < "$DIR/bmc-admin.pw"
  Linux:  wl-copy < "$DIR/bmc-admin.pw"      (or: xclip -selection clipboard < ...)
Then run this again with --stored. Nothing was changed on the card.
X
  exit 3
fi

# --- 3. Set, 4. check ------------------------------------------------------------------------
# login <user> <file with the password>: opens a Redfish session. The password travels in
# a request body read from a file, never on a command line. Sets TOKEN, SESSION, ACCOUNT;
# returns 1 when the card refuses the login.
login() {
  printf '{"UserName":"%s","Password":"%s"}' "$1" "$(cat "$2")" > "$WORK/login.json"
  local code
  code=$(curl -sk -m 20 -o "$WORK/body" -D "$WORK/head" -w '%{http_code}' -X POST \
    -H 'Content-Type: application/json' --data @"$WORK/login.json" "$BASE/redfish/v1/SessionService/Sessions") || code=000
  rm -f "$WORK/login.json"
  [ "$code" = 201 ] || return 1
  TOKEN=$(grep -i '^x-auth-token:' "$WORK/head" | sed 's/^[^:]*: *//' | tr -d '\r\n')
  SESSION=$(grep -i '^location:' "$WORK/head" | sed 's/^[^:]*: *//' | tr -d '\r\n')
  ACCOUNT=$(grep -o '/redfish/v1/AccountService/Accounts/[0-9]*' "$WORK/body" | head -1 || true)
  printf 'X-Auth-Token: %s\n' "$TOKEN" > "$WORK/auth"
  [ -n "$TOKEN" ]
}
logout() {
  case $SESSION in http*) ;; *) SESSION=$BASE$SESSION ;; esac
  curl -sk -m 20 -o /dev/null -X DELETE -H @"$WORK/auth" "$SESSION" || true
  rm -f "$WORK/auth"
}

FAILED=0
for a in $ACCOUNTS; do
  user=${a%%:*}; f=$DIR/${a##*:}; factory=${a#*:}; factory=${factory%%:*}
  printf %s "$factory" > "$WORK/factory"

  if login "$user" "$f"; then
    logout; echo "$user: already has the password from the file"
  elif login "$user" "$WORK/factory"; then
    [ -n "$ACCOUNT" ] || { logout; echo "FAIL $user: the card did not name the account to change"; FAILED=1; continue; }
    etag=$(curl -sk -m 20 -o /dev/null -D - -H @"$WORK/auth" "$BASE$ACCOUNT" | grep -i '^etag:' | sed 's/^[^:]*: *//' | tr -d '\r\n')
    printf 'X-Auth-Token: %s\nIf-Match: %s\n' "$TOKEN" "$etag" > "$WORK/patch-head"
    printf '{"Password":"%s"}' "$(cat "$f")" > "$WORK/patch.json"
    code=$(curl -sk -m 30 -o /dev/null -w '%{http_code}' -X PATCH -H 'Content-Type: application/json' \
      -H @"$WORK/patch-head" --data @"$WORK/patch.json" "$BASE$ACCOUNT") || code=000
    rm -f "$WORK/patch.json" "$WORK/patch-head"
    logout
    case $code in 2??) echo "$user: new password set" ;; *) echo "FAIL $user: the card answered $code to the password change"; FAILED=1; continue ;; esac
  else
    echo "FAIL $user: neither the password from the file nor the factory password is accepted. Somebody set another one: find it in the password manager, or see hardware/ipmi-card/README.md, \"Lost password\"."
    FAILED=1; continue
  fi

  # Check: the new one works for a real request, the factory one is refused.
  if login "$user" "$f"; then
    code=$(curl -sk -m 20 -o /dev/null -w '%{http_code}' -H @"$WORK/auth" "$BASE/redfish/v1/Systems") || code=000
    logout
    [ "$code" = 200 ] && echo "PASS $user: new password logs in" || { echo "FAIL $user: logged in, but the card answered $code to a request"; FAILED=1; }
  else
    echo "FAIL $user: the new password is refused"; FAILED=1
  fi
  if login "$user" "$WORK/factory"; then
    logout; echo "FAIL $user: the factory password is still accepted"; FAILED=1
  else
    echo "PASS $user: factory password refused"
  fi
done

[ $FAILED -eq 0 ] || { echo; echo "NOT DONE: see FAIL above. The password files stay in $DIR."; exit 1; }
echo
echo "Done. Password manager entry: \"$ENTRY\". Write the entry name into the machine record."
echo "When the machine is set up, delete the files: rm -r \"$DIR\""
