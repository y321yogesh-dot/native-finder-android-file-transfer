#!/bin/zsh
# uninstall.sh — remove everything install.sh put on this machine.
#
# Stops and removes the launchd watcher, unmounts the phone, deletes the
# installed binaries and logs, reverts the two system tweaks this project
# made (the Image Capture hot-plug default and the com.apple.ptpcamerad
# disable), and uninstalls macFUSE.
#
#   ./uninstall.sh                 remove everything, macFUSE included
#   ./uninstall.sh --keep-macfuse  leave macFUSE installed
#
# macFUSE removal needs admin rights (a GUI authorization prompt appears) and
# normally a reboot to fully deactivate. Re-enabling ptpcamerad also only
# takes full effect after a log out / back in.
set -u
export PATH="/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"

BIN="/opt/homebrew/bin"
AGENT="com.pinchiyadav.android-automount"
MOUNTPOINT="/Volumes/Android"
UID_NUM="$(id -u)"
DOMAIN="gui/${UID_NUM}/${AGENT}"
MACFUSE_UNINSTALL="/Library/Filesystems/macfuse.fs/Contents/Resources/uninstall_macfuse.app/Contents/Resources/Scripts/uninstall_macfuse.sh"

UNINSTALL_MACFUSE=1
for arg in "$@"; do
	case "${arg}" in
		--keep-macfuse) UNINSTALL_MACFUSE=0 ;;
	esac
done

echo "==> stopping and removing the watcher"
launchctl bootout "${DOMAIN}" 2>/dev/null || true
rm -f "${HOME}/Library/LaunchAgents/${AGENT}.plist"

echo "==> stopping the mount daemon and unmounting"
pkill -f "^${BIN}/go-mtpfs " 2>/dev/null || true
pkill -f "${BIN}/android-automount" 2>/dev/null || true
pkill -f "${BIN}/android-mtp-watch" 2>/dev/null || true
sleep 1
if mount | grep -q " on ${MOUNTPOINT} "; then
	umount "${MOUNTPOINT}" 2>/dev/null \
		|| umount -f "${MOUNTPOINT}" 2>/dev/null \
		|| diskutil unmount force "${MOUNTPOINT}" >/dev/null 2>&1 || true
fi

echo "==> removing installed binaries"
rm -f "${BIN}/go-mtpfs" "${BIN}/mtptest" \
	"${BIN}/android-mount" "${BIN}/android-unmount" "${BIN}/android-automount" \
	"${BIN}/android-mtp-watch"
rm -f /tmp/android-automount.log /tmp/android-mount.log

echo "==> reverting the Image Capture hot-plug preference"
defaults delete com.apple.ImageCapture disableHotPlug 2>/dev/null || true

echo "==> re-enabling com.apple.ptpcamerad"
launchctl enable "gui/${UID_NUM}/com.apple.ptpcamerad" 2>/dev/null || true

if (( UNINSTALL_MACFUSE )); then
	echo "==> removing macFUSE user data and legacy files"
	rm -rf "${HOME}/Library/Application Scripts/io.macfuse.app.fsmodule.macfuse" \
		"${HOME}/Library/Application Scripts/io.macfuse.app.fsmodule.macfuse-local" \
		"${HOME}/Library/Application Scripts/3T5GSNBU6W.io.macfuse.app" \
		"${HOME}/Library/Containers/io.macfuse.app.fsmodule.macfuse" \
		"${HOME}/Library/Containers/io.macfuse.app.fsmodule.macfuse-local" \
		"${HOME}/Library/Group Containers/3T5GSNBU6W.io.macfuse.app" 2>/dev/null || true

	echo "==> uninstalling macFUSE (admin required)"
	if [ -x "${MACFUSE_UNINSTALL}" ]; then
		osascript -e "do shell script \"${MACFUSE_UNINSTALL} \" with administrator privileges" \
			|| echo "    macFUSE uninstaller reported an error or was cancelled" >&2
	fi
	# Legacy framework and the preference pane are not App-Management
	# protected, so they can be removed directly.
	osascript -e "do shell script \"/bin/rm -rf /Library/Frameworks/OSXFUSE.framework /Library/PreferencePanes/macFUSE.prefPane\" with administrator privileges" 2>/dev/null || true
	if command -v brew >/dev/null 2>&1; then
		brew uninstall --cask macfuse 2>/dev/null || true
	fi
	# macOS protects the *enabled* File System Extension bundle with App
	# Management: System Policy denies file-write-unlink even to root, and the
	# vendor's own uninstaller applet cannot get past it either. Finder can,
	# because the user authorises it -- so ask Finder to delete the bundle.
	if [ -e "/Library/Filesystems/macfuse.fs" ]; then
		echo "==> removing the protected extension via Finder"
		osascript -e 'tell application "Finder" to delete POSIX file "/Library/Filesystems/macfuse.fs"' 2>/dev/null || true
	fi
	if [ -e "/Library/Filesystems/macfuse.fs" ]; then
		echo
		echo "    macOS still holds the macFUSE extension bundle. Remove it in"
		echo "    Finder and approve the App Management prompt:"
		echo "      open /Library/Filesystems     # then drag macfuse.fs to the Trash"
		echo "    then reboot."
	fi
fi

echo
echo "==> verifying"
status() { if eval "$2" >/dev/null 2>&1; then echo "  LEFT:   $1"; else echo "  gone:   $1"; fi; }
status "launchd watcher"       "launchctl print ${DOMAIN}"
status "LaunchAgent plist"     "test -e ${HOME}/Library/LaunchAgents/${AGENT}.plist"
status "mount at ${MOUNTPOINT}" "mount | grep -q ' on ${MOUNTPOINT} '"
status "go-mtpfs daemon"       "pgrep -f '^${BIN}/go-mtpfs '"
status "installed binaries"    "test -e ${BIN}/go-mtpfs -o -e ${BIN}/android-automount -o -e ${BIN}/android-mtp-watch"
status "project log"           "test -e /tmp/android-automount.log"
status "ImageCapture tweak"    "defaults read com.apple.ImageCapture disableHotPlug"
if (( UNINSTALL_MACFUSE )); then
	status "macFUSE filesystem" "test -e /Library/Filesystems/macfuse.fs"
fi

echo
if (( UNINSTALL_MACFUSE )); then
	echo "Reboot to fully deactivate macFUSE, and log out / back in to"
	echo "re-enable ptpcamerad. Then run ./install.sh to set this up again."
else
	echo "macFUSE was kept. Log out / back in to re-enable ptpcamerad."
fi
