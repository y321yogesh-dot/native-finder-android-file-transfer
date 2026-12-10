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
UID_NUM="$(id -u)"
DOMAIN="gui/${UID_NUM}/${AGENT}"
if launchctl print "${DOMAIN}" >/dev/null 2>&1; then
	launchctl bootout "${DOMAIN}" 2>/dev/null || true
	# Wait until launchd has actually dropped it, else bootstrap returns EIO.
	for _ in {1..20}; do
		launchctl print "${DOMAIN}" >/dev/null 2>&1 || break
		sleep 0.5
	done
fi
launchctl bootstrap "gui/${UID_NUM}" "${HOME}/Library/LaunchAgents/${AGENT}.plist" \
	|| launchctl kickstart -k "${DOMAIN}"

echo
echo "Done. Plug in the phone, unlock it, choose 'File transfer'."
echo "It will mount at /Volumes/Android and appear in Finder."
echo "Logs: /tmp/android-automount.log"
