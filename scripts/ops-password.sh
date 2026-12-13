#!/bin/bash
# credentials.md, "OS administrator": generate the password of the S2's administrator
# user `ops` (login at the console, `sudo`) before the operating system is installed, and
# store it in the password manager, without anybody, person or AI agent, ever seeing it.
# Runs on the operator's computer (macOS or Linux). It does not touch the S2: the
# installer gets it afterwards as a hash, from scripts/os-kickstart.sh (04 Provisioning,
# Phase 1).
#
#   bash ops-password.sh <host name> --op-vault <vault>   # 1Password CLI
#   bash ops-password.sh <host name>                      # any other manager: store the file by hand
#
# What it does:
#   1. Generates the password into a file only the current user can read
#      ($S2_SECRETS_DIR/<host name>/os-ops.pw).
#   2. With --op-vault: creates the entry "<host name> - ops sudo" through the 1Password
#      CLI and proves by checksum that the stored value equals the file. Without it:
#      tells you which file to store, and how to copy it without showing it.
#
# The password is never printed, never passed as a command argument and never put in the
# environment. Safe to run again: an existing file is kept, an existing entry is only
# checked. Delete the file when the machine is set up:
#   rm -r "$S2_SECRETS_DIR/<host name>"
set -euo pipefail
umask 077

usage() { sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
NAME=${1:-}; [ -n "$NAME" ] || usage; shift
VAULT=''
while [ $# -gt 0 ]; do
  case $1 in
    --op-vault) VAULT=${2:-}; [ -n "$VAULT" ] || usage; shift 2 ;;
    *) usage ;;
  esac
done

for tool in head tr cut; do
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
FILE=$DIR/os-ops.pw
ENTRY="$NAME - ops sudo"
LENGTH=24

# Letters and digits only, without y and z (they swap between keyboard layouts, and this
# password is typed at the console, and into the installer when installing by hand) and
# without look-alikes
# (l I O 0 o 1). 24 characters of this alphabet are about 136 bits.
ALPHABET='abcdefghijkmnpqrstuvwxABCDEFGHJKLMNPQRSTUVWX23456789'
if [ -s "$FILE" ]; then
  echo "kept the existing password file $FILE"
else
  while :; do
    p=$(head -c 4096 /dev/urandom | LC_ALL=C tr -dc "$ALPHABET" | cut -c1-$LENGTH)
    [ ${#p} -eq $LENGTH ] || continue
    case $p in *[a-x]*) ;; *) continue ;; esac
    case $p in *[A-X]*) ;; *) continue ;; esac
    case $p in *[2-9]*) ;; *) continue ;; esac
    printf %s "$p" > "$FILE"; p=''; break
  done
  echo "generated: $FILE (not shown)"
fi

if [ -n "$VAULT" ]; then
  if ! op item get "$ENTRY" --vault "$VAULT" >/dev/null 2>&1; then
    printf '{"title":"%s","category":"LOGIN","fields":[{"id":"username","type":"STRING","purpose":"USERNAME","label":"username","value":"ops"},{"id":"password","type":"CONCEALED","purpose":"PASSWORD","label":"password","value":"%s"},{"id":"notesPlain","type":"STRING","purpose":"NOTES","label":"notesPlain","value":"OS administrator (console login and sudo) of %s."}]}' \
      "$ENTRY" "$(cat "$FILE")" "$NAME" > "$WORK/item.json"
    op item create --vault "$VAULT" --template "$WORK/item.json" >/dev/null
    rm -f "$WORK/item.json"
    echo "1Password: created \"$ENTRY\" in vault \"$VAULT\""
  else
    echo "1Password: \"$ENTRY\" already exists in vault \"$VAULT\""
  fi
  [ "$(op read "op://$VAULT/$ENTRY/password" | tr -d '\n' | sha)" = "$(sha < "$FILE")" ] ||
    { echo "STOP: the password in 1Password entry \"$ENTRY\" differs from $FILE. Decide which one is right before the install: the installer must get the stored one."; exit 1; }
  echo "1Password: stored value equals the file (checksum)"
  echo
  echo "Done. Password manager entry: \"$ENTRY\". Write the entry name into the machine record."
else
  cat <<X

Store the password in your password manager now, before the install.
  entry name: $ENTRY   (it goes into the machine record; the password never does)
  user:       ops
  file:       $FILE
Copy it without showing it, for example:
  macOS:  pbcopy < "$FILE"
  Linux:  wl-copy < "$FILE"      (or: xclip -selection clipboard < "$FILE")
X
fi
echo "When the machine is set up, delete the file: rm -r \"$DIR\""
