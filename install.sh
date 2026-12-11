#!/bin/zsh
# install.sh — install the Android MTP mount from this folder.
#
# Self-contained: builds go-mtpfs from src/go-mtpfs when a Go toolchain is
# available, and otherwise falls back to the prebuilt binaries in vendor/bin.
# Installs the helper scripts and the launchd watcher. macFUSE is installed
# from the bundled package in vendor/macfuse/ if it is not already present.
#
# Requirements to *run* the mount: macOS, macFUSE 5.5.0 (bundled), and libusb
# (bundled). A Go toolchain is optional (only needed to rebuild from source).
#
#   ./install.sh                 build if possible, else use vendor binaries
#   ./install.sh --force-prebuilt   always install vendor/bin
#   ./install.sh --no-macfuse       do not touch macFUSE
#   ./install.sh --watcher=poll     use the polling watcher (default: event)
#   ./install.sh --no-watcher       install no watcher at all (mount on demand)
set -eu
export PATH="/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"

REPO="$(cd "$(dirname "$0")" && pwd)"
BIN="/opt/homebrew/bin"
LIB="/opt/homebrew/lib"
AGENT="com.pinchiyadav.android-automount"
MACFUSE_FS="/Library/Filesystems/macfuse.fs"

FORCE_PREBUILT=0
INSTALL_MACFUSE=1
WATCHER="event"
for arg in "$@"; do
	case "${arg}" in
		--force-prebuilt)  FORCE_PREBUILT=1 ;;
		--no-macfuse)      INSTALL_MACFUSE=0 ;;
		--watcher=poll)    WATCHER="poll" ;;
		--watcher=event)   WATCHER="event" ;;
		--no-watcher)      WATCHER="none" ;;
		*) echo "unknown option: ${arg}" >&2; exit 2 ;;
	esac
done

# Run one command as root. Uses a GUI authorization prompt so it also works
# when this script is not attached to a terminal.
admin() {
	osascript -e "do shell script \"$1\" with administrator privileges"
}

install_macfuse() {
	if [ -d "${MACFUSE_FS}" ]; then
		echo "==> macFUSE already installed"
		return 0
	fi
	local dmg
	dmg="$(ls "${REPO}"/vendor/macfuse/*.dmg(N) 2>/dev/null | head -1 || true)"
	if [ -z "${dmg}" ]; then
		echo "WARNING: macFUSE is missing and no package is bundled in"
		echo "         vendor/macfuse/. Install macFUSE 5.5.0 from"
		echo "         https://macfuse.github.io/ before mounting." >&2
		return 0
	fi
	echo "==> installing macFUSE from ${dmg}"
	echo "    (admin required; afterwards approve the system extension in"
	echo "     System Settings -> Privacy & Security and reboot)"
	local mnt pkg
	mnt="$(hdiutil attach -nobrowse -readonly -noverify "${dmg}" \
		| grep -o '/Volumes/.*' | tail -1)"
	pkg="$(find "${mnt}" -maxdepth 3 -name '*.pkg' 2>/dev/null | head -1)"
	if [ -z "${pkg}" ]; then
		echo "    could not find a .pkg inside ${dmg}" >&2
		hdiutil detach "${mnt}" >/dev/null 2>&1 || true
		return 0
	fi
	admin "/usr/sbin/installer -pkg '${pkg}' -target /" \
		|| echo "    macFUSE install failed or was cancelled" >&2
	hdiutil detach "${mnt}" >/dev/null 2>&1 || true
	echo "    macFUSE package installed; approve + reboot if prompted."
}

install_binaries() {
	if (( ! FORCE_PREBUILT )) && command -v go >/dev/null 2>&1 && [ -d "${REPO}/src/go-mtpfs" ]; then
		echo "==> building go-mtpfs + mtptest from source"
		# -mod=vendor: deps are vendored under src/go-mtpfs/vendor, so the
		# build needs no network and no module cache.
		( cd "${REPO}/src/go-mtpfs" \
			&& go build -mod=vendor -o "${BIN}/go-mtpfs" . \
			&& go build -mod=vendor -o "${BIN}/mtptest" ./mtptest )
	else
		echo "==> installing prebuilt binaries from vendor/bin"
		install -m 755 "${REPO}/vendor/bin/go-mtpfs" "${BIN}/go-mtpfs"
		install -m 755 "${REPO}/vendor/bin/mtptest"  "${BIN}/mtptest"
	fi
}

install_watch_binary() {
	# The event watcher needs this compiled shim (it calls the XPC event API,
	# which a shell script cannot). Only installed for --watcher=event.
	if (( ! FORCE_PREBUILT )) && command -v clang >/dev/null 2>&1 \
		&& [ -f "${REPO}/src/android-mtp-watch.c" ]; then
		echo "==> building android-mtp-watch from source"
		clang -fblocks -O2 -o "${BIN}/android-mtp-watch" \
			"${REPO}/src/android-mtp-watch.c"
	else
		echo "==> installing prebuilt android-mtp-watch from vendor/bin"
		install -m 755 "${REPO}/vendor/bin/android-mtp-watch" \
			"${BIN}/android-mtp-watch"
	fi
}

ensure_libusb() {
	# The binaries link @loader_path/../lib/libusb-1.0.0.dylib, which resolves
	# to /opt/homebrew/lib/libusb-1.0.0.dylib for the installed location.
	if [ -e "${LIB}/libusb-1.0.0.dylib" ]; then
		return 0
	fi
	if [ -f "${REPO}/vendor/lib/libusb-1.0.0.dylib" ]; then
		echo "==> installing bundled libusb into ${LIB}"
		install -m 755 "${REPO}/vendor/lib/libusb-1.0.0.dylib" \
			"${LIB}/libusb-1.0.0.dylib"
	fi
}

if (( INSTALL_MACFUSE )); then
	install_macfuse
fi
install_binaries
ensure_libusb
if [ "${WATCHER}" = "event" ]; then
	install_watch_binary
fi

echo "==> installing helper scripts"
install -m 755 "${REPO}/scripts/android-mount"    "${BIN}/android-mount"
install -m 755 "${REPO}/scripts/android-unmount"  "${BIN}/android-unmount"
install -m 755 "${REPO}/scripts/android-automount" "${BIN}/android-automount"

UID_NUM="$(id -u)"
DOMAIN="gui/${UID_NUM}/${AGENT}"

if [ "${WATCHER}" = "none" ]; then
	echo "==> no watcher requested; removing any existing one"
	launchctl bootout "${DOMAIN}" 2>/dev/null || true
	rm -f "${HOME}/Library/LaunchAgents/${AGENT}.plist"
	echo
	echo "Done (no watcher). Mount on demand with:  android-mount -b"
	echo "Unmount with:                            android-unmount"
	exit 0
fi

echo "==> installing LaunchAgent (${WATCHER} watcher)"
mkdir -p "${HOME}/Library/LaunchAgents"
PLIST_SRC="${REPO}/launchd/${AGENT}.plist"
[ "${WATCHER}" = "poll" ] && PLIST_SRC="${REPO}/launchd/${AGENT}-poll.plist"
install -m 644 "${PLIST_SRC}" "${HOME}/Library/LaunchAgents/${AGENT}.plist"

echo "==> (re)loading watcher"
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

cat <<'EOF'

Done. Plug in the phone, unlock it once since it last booted, and choose
"File transfer" in the USB notification. It mounts at /Volumes/Android and
appears in Finder.

Logs:      /tmp/android-automount.log
Uninstall: ./uninstall.sh
EOF
