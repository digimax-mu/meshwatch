#!/bin/bash
# Puts the public half of the release key, as update-keygen printed it, into the app.
# Run it and paste the key when asked, or pipe update-keygen's output in.
set -euo pipefail
cd "$(dirname "$0")/.."
FILE=Sources/MeshWatch/Updates.swift
if [ -t 0 ]; then
    printf 'Paste the public key (44 characters, ending in =) and press Return: '
    IFS= read -r TEXT
else
    TEXT="$(cat)"
fi
case "$TEXT" in *•*) echo "set-release-key: that is the hidden copy, with dots; copy the key from the Terminal itself" >&2; exit 1 ;; esac
# A double-click in Terminal leaves the final = behind, so it is put back. Spaces around the key do no harm; anything but exactly one key does.
KEY="$(printf '%s\n' "$TEXT" | tr -s '[:space:]' '\n' | grep -Ex '[A-Za-z0-9+/]{43}=?' | sed 's/=*$/=/' | sort -u || true)"
[ "$(printf '%s\n' "$KEY" | grep -c .)" = 1 ] || { echo "set-release-key: no public key in that; nothing was changed" >&2; exit 1; }
sed -i '' "s|static let releaseKey = \".*\"|static let releaseKey = \"$KEY\"|" "$FILE"
grep -qF "releaseKey = \"$KEY\"" "$FILE" || { echo "set-release-key: $FILE was not changed" >&2; exit 1; }
echo "The public key is in $FILE"
