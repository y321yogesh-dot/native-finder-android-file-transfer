#!/bin/zsh
# install.sh — install the Android MTP mount from this folder.
#
# Self-contained: builds go-mtpfs from src/go-mtpfs when a Go toolchain is
# available, and otherwise falls back to the prebuilt binaries in vendor/bin
# (after verifying them against vendor/SHA256SUMS). Installs the helper
# scripts and the launchd watcher. macFUSE is installed from the bundled
# package in vendor/macfuse/ if it is not already present.
#
# Requirements to *run* the mount: macOS, macFUSE 5.5.0 (bundled), and libusb
# (bundled). A Go toolchain is optional (only needed to rebuild from source).
#
#   ./install.sh                    build if possible, else use vendor binaries
#   ./install.sh --force-prebuilt   always install vendor/bin
#   ./install.sh --no-macfuse       do not touch macFUSE
#   ./install.sh --watcher=poll     use the polling watcher (default: event)
#   ./install.sh --no-watcher       install no watcher at all (mount on demand)
set -eu

REPO="$(cd "$(dirname "$0")" && pwd)"
# Shared config (BIN, LIB, LOG, MOUNTPOINT, ...) — one source of truth.
. "${REPO}/scripts/lib.sh"

AGENT="com.pinchiyadav.android-automount"
MACFUSE_FS="/Library/Filesystems/macfuse.fs"

FORCE_PREBUILT=0
INSTALL_MACFUSE=1
WATCHER="event"
for arg in "$@"; do
	case "${arg}" in
	--force-prebuilt) FORCE_PREBUILT=1 ;;
	--no-macfuse) INSTALL_MACFUSE=0 ;;
	--watcher=poll) WATCHER="poll" ;;
	--watcher=event) WATCHER="event" ;;
	--no-watcher) WATCHER="none" ;;
	*)
		echo "unknown option: ${arg}" >&2
		exit 2
		;;
	esac
done

# Version stamped into the binaries (-X main.version=...).
VERSION="$(git -C "${REPO}" describe --tags --always --dirty 2>/dev/null || true)"
[ -n "${VERSION}" ] || VERSION="$(date +%Y.%m.%d)"

preflight() {
	[ "$(uname -s)" = "Darwin" ] || {
		echo "error: this installer is for macOS." >&2
		exit 1
	}
	local arch="$(uname -m)"
	if [ "${arch}" != "arm64" ]; then
		if (( ! FORCE_PREBUILT )) && command -v go >/dev/null 2>&1 && [ -d "${REPO}/src/go-mtpfs" ]; then
			echo "note: ${arch} Mac — the bundled prebuilt binaries are arm64-only,"
			echo "      so go-mtpfs will be built from source."
		else
			echo "error: this is a ${arch} Mac and no Go toolchain is installed." >&2
			echo "       The bundled binaries are Apple-Silicon (arm64) only." >&2
			echo "       Install Go (https://go.dev/dl/) and re-run ./install.sh," >&2
			echo "       or build the binaries elsewhere." >&2
			exit 1
		fi
	fi
}

# Fail-closed check of the bundled artifacts against vendor/SHA256SUMS. Running
# a 22 MB installer and ad-hoc-signed binaries from a clone is only safe if we
# know they are the ones we shipped, so a missing or empty manifest is an error
# rather than a silent pass.
verify_vendor() {
	local sums="${REPO}/vendor/SHA256SUMS"
	local vend="${REPO}/vendor"
	local have=0 d
	for d in bin lib macfuse; do
		[ -n "$(ls -A "${vend}/${d}" 2>/dev/null)" ] && have=1
	done
	if [ ! -f "${sums}" ]; then
		if (( have )); then
			echo "ERROR: bundled artifacts are present but vendor/SHA256SUMS is missing." >&2
			return 1
		fi
		return 0 # a source-only checkout with no bundled artifacts
	fi

	local rc=0 checked=0 sum name f
	while read -r sum name; do
		[ -n "${sum}" ] && [ -n "${name}" ] || continue
		checked=$((checked + 1))
		f="${REPO}/vendor/${name}"
		# A file listed in the manifest but absent is only reported, not
		# fatal: deleting e.g. the DMG to shrink a clone is legitimate.
		if [ ! -e "${f}" ]; then
			echo "note: vendor/${name} is listed but not present; skipping"
			continue
		fi
		if ! printf '%s  %s\n' "${sum}" "${f}" | shasum -a 256 -c - >/dev/null 2>&1; then
			echo "ERROR: checksum mismatch for vendor/${name}" >&2
			rc=1
		fi
	done <"${sums}"

	if (( have )) && (( checked == 0 )); then
		echo "ERROR: vendor/SHA256SUMS lists no artifacts." >&2
		rc=1
	fi
	if (( rc )); then
		echo "       Refusing to install unverified bundled artifacts." >&2
	fi
	return ${rc}
}

# Abort unless a specific bundled file exists (used when a code path needs it,
# e.g. the prebuilt binaries or the fallback libusb).
need_vendor() { # <relative path under vendor/>
	if [ ! -e "${REPO}/vendor/$1" ]; then
		echo "ERROR: needed bundled file vendor/$1 is missing." >&2
		exit 1
	fi
}

install_macfuse() {
	if [ -d "${MACFUSE_FS}" ]; then
		echo "==> macFUSE already installed"
		return 0
	fi
	local dmg
	dmg="$(ls "${REPO}"/vendor/macfuse/*.dmg(N) 2>/dev/null | head -1 || true)"
	if [ -z "${dmg}" ]; then
		echo "ERROR: macFUSE is not installed and no package is bundled in" >&2
		echo "       vendor/macfuse/." >&2
		return 1
	fi

	echo "==> installing macFUSE from ${dmg}"
	local mnt pkg
	mnt="$(hdiutil attach -nobrowse -readonly -noverify "${dmg}" \
		| grep -o '/Volumes/.*' | tail -1 || true)"
	pkg="$(find "${mnt:-/nonexistent}" -maxdepth 3 -name '*.pkg' 2>/dev/null | head -1)"
	if [ -z "${pkg}" ]; then
		echo "ERROR: could not find a .pkg inside ${dmg}" >&2
		[ -n "${mnt}" ] && hdiutil detach "${mnt}" >/dev/null 2>&1 || true
		return 1
	fi

	# On macOS 26/27 the package must be installed from a GUI context: a
	# headless `sudo installer` (or an AppleScript `do shell script`) has
	# nowhere to show the System Files prompt and dies with "Operation not
	# permitted". Installer.app can show it, so open the package there.
	echo "    Opening the package in Installer.app."
	echo "    Click Continue -> Agree -> Install and approve any"
	echo "    App Management / System Files dialog."
	open "${pkg}"

	# Wait for the installer to place the filesystem, then check the real
	# result rather than assuming success. Break early if Installer is closed
	# without installing (the user cancelled), instead of polling for 10 min.
	local _
	for _ in {1..5}; do
		pgrep -qx Installer && break
		sleep 1
	done
	for _ in {1..300}; do
		[ -d "${MACFUSE_FS}" ] && break
		pgrep -qx Installer || break
		sleep 2
	done
	[ -n "${mnt}" ] && hdiutil detach "${mnt}" >/dev/null 2>&1 || true

	if [ ! -d "${MACFUSE_FS}" ]; then
		echo "ERROR: macFUSE is still not installed (${MACFUSE_FS} is missing)." >&2
		echo "       Install it from the disk image, then re-run ./install.sh:" >&2
		echo "         open '${dmg}'    # then open the .pkg inside" >&2
		echo "       See notes/macfuse-fskit.md." >&2
		return 1
	fi
	echo "==> macFUSE installed (approve the extension and reboot if prompted)"
	return 0
}

install_binaries() {
	local ldflags="-s -w -X main.version=${VERSION}"
	if (( ! FORCE_PREBUILT )) && command -v go >/dev/null 2>&1 && [ -d "${REPO}/src/go-mtpfs" ]; then
		echo "==> building go-mtpfs + mtptest from source (${VERSION})"
		# -mod=vendor: deps are vendored under src/go-mtpfs/vendor, so the
		# build needs no network and no module cache. The unit tests are
		# hardware-free (the ones that need a phone are behind the mtpdevice
		# tag), so run them here too -- a broken build must not be installed.
		( cd "${REPO}/src/go-mtpfs" \
			&& go vet -mod=vendor ./... \
			&& go test -mod=vendor ./... )
		( cd "${REPO}/src/go-mtpfs" \
			&& go build -mod=vendor -trimpath -ldflags "${ldflags}" -o "${BIN}/go-mtpfs" . \
			&& go build -mod=vendor -trimpath -ldflags "${ldflags}" -o "${BIN}/mtptest" ./mtptest )
		# Ad-hoc sign so a rebuild does not churn the signature and re-trigger
		# TCC prompts for the USB device.
		codesign -s - --force "${BIN}/go-mtpfs" "${BIN}/mtptest" >/dev/null 2>&1 || true
	else
		echo "==> installing prebuilt binaries from vendor/bin"
		need_vendor bin/go-mtpfs
		need_vendor bin/mtptest
		install -m 755 "${REPO}/vendor/bin/go-mtpfs" "${BIN}/go-mtpfs"
		install -m 755 "${REPO}/vendor/bin/mtptest" "${BIN}/mtptest"
	fi
}

install_watch_binary() {
	# The event watcher needs this compiled shim (it calls the XPC event API,
	# which a shell script cannot). Only installed for --watcher=event.
	if (( ! FORCE_PREBUILT )) && command -v clang >/dev/null 2>&1 \
		&& [ -f "${REPO}/src/android-mtp-watch.c" ]; then
		echo "==> building android-mtp-watch from source"
		clang -fblocks -Wall -O2 \
			-framework IOKit -framework CoreFoundation \
			-DAUTOMOUNT="\"${BIN}/android-automount\"" \
			-DLOGFILE="\"${LOG}\"" \
			-o "${BIN}/android-mtp-watch" "${REPO}/src/android-mtp-watch.c"
		codesign -s - --force "${BIN}/android-mtp-watch" >/dev/null 2>&1 || true
	else
		echo "==> installing prebuilt android-mtp-watch from vendor/bin"
		need_vendor bin/android-mtp-watch
		install -m 755 "${REPO}/vendor/bin/android-mtp-watch" "${BIN}/android-mtp-watch"
	fi
}

ensure_libusb() {
	# The binaries link @loader_path/../lib/libusb-1.0.0.dylib, which resolves
	# to ${LIB}/libusb-1.0.0.dylib for the installed location.
	if [ -e "${LIB}/libusb-1.0.0.dylib" ]; then
		return 0
	fi
	if [ -f "${REPO}/vendor/lib/libusb-1.0.0.dylib" ]; then
		echo "==> installing bundled libusb into ${LIB}"
		install -m 755 "${REPO}/vendor/lib/libusb-1.0.0.dylib" \
			"${LIB}/libusb-1.0.0.dylib"
	else
		echo "ERROR: no system libusb in ${LIB} and no bundled copy in vendor/lib." >&2
		echo "       go-mtpfs cannot load its USB library." >&2
		exit 1
	fi
}

gen_plist() { # <template> <destination>
	sed -e "s|@BIN@|${BIN}|g" -e "s|@LOG@|${LOG}|g" "$1" >"$2"
}

# --- run --------------------------------------------------------------------

preflight
verify_vendor || exit 1

if (( INSTALL_MACFUSE )); then
	install_macfuse || exit 1
fi
install_binaries
ensure_libusb
if [ "${WATCHER}" = "event" ]; then
	install_watch_binary
fi

echo "==> installing helper scripts"
install -m 755 "${REPO}/scripts/android-mtp" "${BIN}/android-mtp"
install -m 644 "${REPO}/scripts/lib.sh" "${BIN}/android-mtp-lib.sh"
# The old names keep working, as symlinks to the one CLI.
ln -sf android-mtp "${BIN}/android-mount"
ln -sf android-mtp "${BIN}/android-unmount"
ln -sf android-mtp "${BIN}/android-automount"

UID_NUM="$(id -u)"
DOMAIN="gui/${UID_NUM}/${AGENT}"

if [ "${WATCHER}" = "none" ]; then
	echo "==> no watcher requested; removing any existing one"
	launchctl bootout "${DOMAIN}" 2>/dev/null || true
	rm -f "${HOME}/Library/LaunchAgents/${AGENT}.plist"
	echo
	echo "Done (no watcher). Mount on demand with:  android-mtp mount -b"
	echo "Unmount with:                            android-mtp unmount"
	echo "Logs:                                    ${LOG}"
	exit 0
fi

echo "==> installing LaunchAgent (${WATCHER} watcher)"
mkdir -p "${HOME}/Library/LaunchAgents" "${ANDROID_LOG_DIR}"
PLIST_TMPL="${REPO}/launchd/${AGENT}.plist.in"
[ "${WATCHER}" = "poll" ] && PLIST_TMPL="${REPO}/launchd/${AGENT}-poll.plist.in"
gen_plist "${PLIST_TMPL}" "${HOME}/Library/LaunchAgents/${AGENT}.plist"
chmod 644 "${HOME}/Library/LaunchAgents/${AGENT}.plist"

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

echo
if fskit_enabled; then
	cat <<EOF
Done. Plug in the phone, unlock it once since it last booted, and choose
"File transfer" in the USB notification. It mounts at ${MOUNTPOINT} and
appears in Finder.

Logs:      ${LOG}
Status:    android-mtp status      (diagnose: android-mtp doctor)
Uninstall: ./uninstall.sh
EOF
else
	cat <<EOF
Almost done: the macFUSE FSKit extension is not enabled yet, so a mount will
fail with "not approved" until it is.

  Open System Settings -> General -> Login Items & Extensions ->
  File System Extensions, enable macFUSE and macFUSE (local), then reboot.
  If the toggles are greyed out, see notes/macfuse-fskit.md.

Then plug in the phone and choose "File transfer". It mounts at ${MOUNTPOINT}.

Logs:      ${LOG}
Check:     android-mtp doctor
Uninstall: ./uninstall.sh
EOF
fi
