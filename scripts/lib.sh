# lib.sh — shared configuration and helpers for the android-mtp scripts.
#
# Sourced, never executed. Every value below can be overridden by an
# environment variable or by a site config file, so the mount point, volume
# name, timeouts and log location live in exactly one place:
#
#   # ${ANDROID_BREW_PREFIX}/etc/android-mtp.conf
#   ANDROID_MOUNTPOINT=/Volumes/Pixel
#   ANDROID_VOLNAME=Pixel
#
# Overriding the mount point is what lets two phones be mounted side by side;
# the default fixed mount point only allows one at a time.

# --- Homebrew prefix, derived once (Apple Silicon vs Intel vs bundled) ------
if [ -z "${ANDROID_BREW_PREFIX:-}" ]; then
	if command -v brew >/dev/null 2>&1; then
		ANDROID_BREW_PREFIX="$(brew --prefix)"
	elif [ -d /opt/homebrew ]; then
		ANDROID_BREW_PREFIX="/opt/homebrew"
	elif [ -d /usr/local/Homebrew ]; then
		ANDROID_BREW_PREFIX="/usr/local"
	else
		ANDROID_BREW_PREFIX="/opt/homebrew"
	fi
fi

# --- Optional site config file ---------------------------------------------
: "${ANDROID_CONF:=${ANDROID_BREW_PREFIX}/etc/android-mtp.conf}"
if [ -r "${ANDROID_CONF}" ]; then
	. "${ANDROID_CONF}"
fi

# --- Paths ------------------------------------------------------------------
BIN="${ANDROID_BREW_PREFIX}/bin"
LIB="${ANDROID_BREW_PREFIX}/lib"
GO_MTPFS="${BIN}/go-mtpfs"
MTPTEST="${BIN}/mtptest"
AUTOMOUNT="${BIN}/android-automount"
CLI="${BIN}/android-mtp"

# --- Tunables (all overridable) --------------------------------------------
: "${ANDROID_MOUNTPOINT:=/Volumes/Android}"
: "${ANDROID_VOLNAME:=$(basename "${ANDROID_MOUNTPOINT}")}"
: "${ANDROID_USB_TIMEOUT:=20000}"
: "${ANDROID_POLL:=5}"
: "${ANDROID_FAIL_BACKOFF:=10}"
: "${ANDROID_MOUNT_WAIT:=45}"

MOUNTPOINT="${ANDROID_MOUNTPOINT}"
VOLNAME="${ANDROID_VOLNAME}"
USB_TIMEOUT="${ANDROID_USB_TIMEOUT}"
POLL="${ANDROID_POLL}"
FAIL_BACKOFF="${ANDROID_FAIL_BACKOFF}"
MOUNT_WAIT="${ANDROID_MOUNT_WAIT}"

# --- Logging ----------------------------------------------------------------
# Under ~/Library/Logs (cleared only by the user, and preserved across
# reboots), not /tmp. Sized-based rotation keeps the newest LOG_KEEP.
: "${ANDROID_LOG_DIR:=${HOME}/Library/Logs/android}"
: "${ANDROID_LOG:=${ANDROID_LOG_DIR}/android-automount.log}"
: "${ANDROID_LOG_MAX_BYTES:=1048576}" # rotate at 1 MiB
: "${ANDROID_LOG_KEEP:=3}"            # keep .1 .. .3

LOG="${ANDROID_LOG}"

android_log_init() { mkdir -p "${ANDROID_LOG_DIR}" 2>/dev/null || true; }

_android_log_rotate() {
	[ -f "${LOG}" ] || return 0
	local sz
	sz=$(stat -f%z "${LOG}" 2>/dev/null || echo 0)
	[ "${sz:-0}" -lt "${ANDROID_LOG_MAX_BYTES}" ] && return 0
	local i="${ANDROID_LOG_KEEP}"
	while [ "${i}" -gt 1 ]; do
		[ -f "${LOG}.$((i - 1))" ] && mv -f "${LOG}.$((i - 1))" "${LOG}.${i}"
		i=$((i - 1))
	done
	mv -f "${LOG}" "${LOG}.1"
}

# log: timestamped line to the log file.
log() {
	android_log_init
	_android_log_rotate
	printf '%s  %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >>"${LOG}"
}

# --- Detection --------------------------------------------------------------
# True when a USB interface with class 6 (still image), subclass 1, protocol 1
# (MTP) is attached. The three attributes must belong to the *same* interface,
# so the flags are reset at every interface record boundary -- three unrelated
# interfaces each carrying one attribute must not add up to a match.
mtp_present() {
	if command -v ioreg >/dev/null 2>&1; then
		ioreg -r -c IOUSBHostInterface -l 2>/dev/null | awk '
			/\+-o/                      { c = s = p = 0 }
			/"bInterfaceClass" = 6/     { c = 1 }
			/"bInterfaceSubClass" = 1/  { s = 1 }
			/"bInterfaceProtocol" = 1/  { p = 1 }
			c && s && p                 { found = 1; exit }
			END                         { exit !found }'
	else
		return 1
	fi
}

is_mounted() { mount | grep -q " on ${MOUNTPOINT} "; }

# True when both macFUSE FSKit modules are enabled. The settings file is an
# array of module identifiers, so read it with plutil (defaults read cannot
# handle a non-dictionary root).
fskit_enabled() {
	local p="${HOME}/Library/Group Containers/group.com.apple.fskit.settings/enabledModules.plist"
	local out
	out="$(plutil -p "${p}" 2>/dev/null)" || return 1
	print -r -- "${out}" | grep -q '"io.macfuse.app.fsmodule.macfuse"' || return 1
	print -r -- "${out}" | grep -q '"io.macfuse.app.fsmodule.macfuse-local"' || return 1
	return 0
}

# Anchor the pattern so it matches only the go-mtpfs daemon itself, never a
# shell whose command line merely contains the path.
daemon_running() { pgrep -f "^${GO_MTPFS} " >/dev/null 2>&1; }
kill_daemon() { pkill -f "^${GO_MTPFS} " 2>/dev/null || true; }

# macOS's Image Capture PTP daemon claims PTP/MTP devices as soon as they
# appear. While it holds the interface, libusb bulk transfers fail with
# LIBUSB_ERROR_NOT_FOUND: the mount comes up but every access errors. It is a
# launchd agent that cannot be booted out under SIP, so evict it for a few
# seconds while go-mtpfs opens the session.
evict_ptpcamerad() {
	local _
	for _ in 1 2 3 4 5 6 7 8 9 10; do
		killall -9 ptpcamerad >/dev/null 2>&1 || true
		sleep 0.3
	done
}

# Take down the daemon and the mount, and remove the empty mount point macFUSE
# leaves behind.
force_unmount() {
	kill_daemon
	sleep 1
	umount "${MOUNTPOINT}" 2>/dev/null \
		|| umount -f "${MOUNTPOINT}" 2>/dev/null \
		|| diskutil unmount force "${MOUNTPOINT}" >/dev/null 2>&1 || true
	[ -d "${MOUNTPOINT}" ] && rmdir "${MOUNTPOINT}" 2>/dev/null || true
}

# Start go-mtpfs in the background and wait up to MOUNT_WAIT seconds for the
# mount to come up. Returns 0 once mounted, 1 if the daemon exited on its own
# or the wait elapsed. The daemon is left running either way -- the caller
# decides whether to kill it, so a slow USB reset is never cut short (killing
# it part-way through wedges the phone and turns one slow mount into a
# permanent retry loop).
start_and_wait() {
	local pid
	evict_ptpcamerad
	nohup "${GO_MTPFS}" -backend fskit -usb-timeout "${USB_TIMEOUT}" \
		-volname "${VOLNAME}" "${MOUNTPOINT}" >>"${LOG}" 2>&1 &
	pid=$!
	local _
	for _ in {1..${MOUNT_WAIT}}; do
		sleep 1
		if is_mounted && daemon_running; then
			return 0
		fi
		kill -0 "${pid}" 2>/dev/null || return 1
	done
	return 1
}
