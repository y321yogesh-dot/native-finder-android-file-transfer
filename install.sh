#!/bin/zsh
# install.sh — build and install the Android MTP mount.
#
# Builds the (patched) go-mtpfs binary from src/go-mtpfs, installs the helper
# scripts into /opt/homebrew/bin, and (re)loads the launchd watcher.
set -eu
export PATH="/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"

REPO="$(cd "$(dirname "$0")" && pwd)"
BIN="/opt/homebrew/bin"
AGENT="com.pinchiyadav.android-automount"

echo "==> building go-mtpfs + mtptest"
( cd "${REPO}/src/go-mtpfs" \
    && go build -o "${BIN}/go-mtpfs" . \
    && go build -o "${BIN}/mtptest" ./mtptest )

echo "==> installing helper scripts"
install -m 755 "${REPO}/scripts/android-mount"    "${BIN}/android-mount"
install -m 755 "${REPO}/scripts/android-unmount"  "${BIN}/android-unmount"
install -m 755 "${REPO}/scripts/android-automount" "${BIN}/android-automount"

echo "==> installing LaunchAgent"
mkdir -p "${HOME}/Library/LaunchAgents"
install -m 644 "${REPO}/launchd/${AGENT}.plist" "${HOME}/Library/LaunchAgents/"

echo "==> (re)loading watcher"
launchctl bootout "gui/$(id -u)/${AGENT}" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "${HOME}/Library/LaunchAgents/${AGENT}.plist"

echo
echo "Done. Plug in the phone, unlock it, choose 'File transfer'."
echo "It will mount at /Volumes/Android and appear in Finder."
echo "Logs: /tmp/android-automount.log"
