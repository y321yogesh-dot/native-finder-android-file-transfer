#!/bin/zsh
# uninstall.sh — remove everything install.sh put on this machine.
#
# Stops the launchd watcher, unmounts the phone, deletes the installed
# binaries and logs, reverts the two system tweaks this project made (the
# Image Capture hot-plug default and the com.apple.ptpcamerad disable), and
# uninstalls macFUSE.
#
#   ./uninstall.sh                 remove everything, macFUSE included
#   ./uninstall.sh --keep-macfuse  leave macFUSE installed
#
# macFUSE removal needs admin rights (a GUI authorization prompt appears) and
# normally a reboot to fully deactivate. Re-enabling ptpcamerad also only
# takes full effect after a log out / back in.
set -u

REPO="$(cd "$(dirname "$0")" && pwd)"
. "${REPO}/scripts/lib.sh"

AGENT="com.pinchiyadav.android-automount"
UID_NUM="$(id -u)"
DOMAIN="gui/${UID_NUM}/${AGENT}"
MACFUSE_UNINSTALL="/Library/Filesystems/macfuse.fs/Contents/Resources/uninstall_macfuse.app/Contents/Resources/Scripts/uninstall_macfuse.sh"

UNINSTALL_MACFUSE=1
for arg in "$@"; do
	case "${arg}" in
	--keep-macfuse) UNINSTALL_MACFUSE=0 ;;
	*)
		echo "unknown option: ${arg}" >&2
		echo "usage: ./uninstall.sh [--keep-macfuse]" >&2
		exit 2
		;;
	esac
done

echo "==> stopping and removing the watcher"
launchctl bootout "${DOMAIN}" 2>/dev/null || true
rm -f "${HOME}/Library/LaunchAgents/${AGENT}.plist"

echo "==> stopping the mount daemon and unmounting"
pkill -f "^${GO_MTPFS} " 2>/dev/null || true
pkill -f "${BIN}/android-mtp" 2>/dev/null || true
pkill -f "${BIN}/android-mtp-watch" 2>/dev/null || true
sleep 1
if is_mounted; then
	umount "${MOUNTPOINT}" 2>/dev/null \
		|| umount -f "${MOUNTPOINT}" 2>/dev/null \
		|| diskutil unmount force "${MOUNTPOINT}" >/dev/null 2>&1 || true
fi

echo "==> removing installed binaries"
rm -f "${BIN}/go-mtpfs" "${BIN}/mtptest" \
	"${BIN}/android-mtp" "${BIN}/android-mtp-lib.sh" \
	"${BIN}/android-mount" "${BIN}/android-unmount" "${BIN}/android-automount" \
	"${BIN}/android-mtp-watch"

# The bundled libusb is only removed if it is byte-for-byte the one we ship;
# if Homebrew (or anything else) owns that path, leave it alone.
remove_bundled_libusb() {
	local target="${LIB}/libusb-1.0.0.dylib"
	[ -e "${target}" ] || return 0
	local want
	want="$(awk '$2 == "lib/libusb-1.0.0.dylib" { print $1 }' \
		"${REPO}/vendor/SHA256SUMS" 2>/dev/null)"
	if [ -n "${want}" ] && [ "$(shasum -a 256 "${target}" 2>/dev/null | awk '{print $1}')" = "${want}" ]; then
		echo "==> removing the bundled libusb from ${LIB}"
		rm -f "${target}"
	else
		echo "    leaving ${target} in place (not the bundled copy — likely Homebrew's)"
	fi
}
remove_bundled_libusb

echo "==> removing logs"
rm -rf "${ANDROID_LOG_DIR}"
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
status "launchd watcher" "launchctl print ${DOMAIN}"
status "LaunchAgent plist" "test -e ${HOME}/Library/LaunchAgents/${AGENT}.plist"
status "mount at ${MOUNTPOINT}" "is_mounted"
status "go-mtpfs daemon" "pgrep -f '^${GO_MTPFS} '"
status "installed binaries" "test -e ${BIN}/go-mtpfs -o -e ${BIN}/android-mtp -o -e ${BIN}/android-mtp-watch"
status "bundled libusb" "test -e ${LIB}/libusb-1.0.0.dylib"
status "log directory" "test -e ${ANDROID_LOG_DIR}"
status "ImageCapture tweak" "defaults read com.apple.ImageCapture disableHotPlug"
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
