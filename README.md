# Android phone as a Finder volume (macFUSE FSKit, no kernel extension)

Mounts an Android phone over USB‑MTP as a normal browsable volume in Finder,
using **macFUSE's FSKit backend** — no kernel extension, no Recovery Mode,
no third‑party GUI app.

- **Volume:** `/Volumes/Android` (a neutral name — not tied to any one phone)
  The Finder name is set explicitly via the tool's `-volname` flag; without it
  macFUSE labels the volume "macFUSE Volume".
- **Read & write:** both work
- **Visible in Finder:** yes

## Quick start

```sh
./install.sh            # build + install; approve macFUSE's FSKit extension, then reboot
# plug in the phone, unlock it once since it last booted, choose "File transfer"
android-mtp status      # mounted?
android-mtp doctor      # if not, what is wrong
```

Undo with `android-mtp unmount` and `./uninstall.sh`.

## Screenshots

The phone shows up as an ordinary Finder volume, next to the Mac's own disks:

![The phone mounted as an "Android" volume in the Finder sidebar](docs/screenshots/finder-android-volume.png)

Photo thumbnails render like any local folder:

![Photo thumbnails in the phone's Camera folder](docs/screenshots/camera-photos.png)

Real MTP content with real metadata — Finder's *Get Info* reports true folder
sizes and item counts:

![Browsing the phone's internal shared storage; Get Info shows the DCIM folder as 5.33 GB / 396 items](docs/screenshots/internal-storage.png)

## Why this exists

macOS has **no native MTP support** at all. A phone plugged in via "File
transfer" is not a disk; nothing mounts it, and Finder ignores it. The only
way to get a real Finder volume is to add a FUSE filesystem that speaks MTP.
This repo is that stack, made to work on Apple Silicon + macOS 27.

## How it works

```
 phone (MTP over USB)
        │  libusb
        ▼
 go-mtpfs  ──────────►  macFUSE  ──────────►  /Volumes/Android
 (patched fork)          FSKit backend         (Finder volume)
```

- **`go-mtpfs`** implements the MTP protocol and exposes it as a FUSE
  filesystem. It is vendored here (`src/go-mtpfs`) with local fixes.
- **macFUSE** (5.5.0, bundled in `vendor/macfuse/`) provides the FUSE layer. Its
  **FSKit** backend runs entirely in user space as a File System Extension,
  so no kernel extension or security downgrade is required.
- **`go-fuse/v3`** (vendored in `third_party/go-fuse`) is patched so macFUSE
  shows its extension‑approval dialog.

## Install

This folder is a complete, offline setup — nothing needs downloading or
building first:

```sh
./install.sh
```

What it does, and what it needs:

- **Preflight.** Derives the Homebrew prefix (`brew --prefix` → `/opt/homebrew`
  → `/usr/local`) and checks the architecture. The bundled binaries are
  Apple‑Silicon (arm64) only: on an Intel Mac the build runs from source, and
  with no Go toolchain the install stops with a clear error rather than failing
  cryptically later.
- **Checksums.** Every bundled artifact that is present (binaries, libusb, the
  macFUSE DMG) is verified against `vendor/SHA256SUMS` before use; a mismatch
  aborts the install.
- **Binaries.** Builds `go-mtpfs` from `src/go-mtpfs` when a Go toolchain is
  present — the dependencies are vendored (`src/go-mtpfs/vendor`), so the build
  needs **no network** — otherwise it installs the prebuilt binaries from
  `vendor/bin`. Either way they land in the Homebrew `bin`, are built
  `-trimpath`, stamped with a version (`go-mtpfs -version`) and ad‑hoc signed so
  a rebuild does not re‑trigger TCC prompts.
- **libusb.** Uses the system copy if present, else installs the bundled
  `vendor/lib/libusb-1.0.0.dylib` into the Homebrew `lib`.
- **macFUSE 5.5.0.** Installs it from the bundled `vendor/macfuse/*.dmg` if it
  is not already present. Its FSKit extension must then be approved in
  **System Settings → General → Login Items & Extensions → File System
  Extensions** and the Mac rebooted. See `notes/macfuse-fskit.md` if the toggles
  are greyed out.

  **macOS 26/27 install gate.** Writing to `/Library/Filesystems` now requires
  the *System Files* permission (`kTCCServiceSystemPolicySysAdminFiles`), which
  a headless install cannot be shown: `sudo installer` fails with *Operation
  not permitted* and leaves `macfuse.fs` absent. macFUSE must therefore be
  installed from the **GUI Installer**, which can present the prompt — so
  `install.sh` opens the package in `Installer.app` (or run it from
  Terminal.app). Approve any *Installer wants to modify files managed by macOS*
  dialog. `install.sh` then **waits for `macfuse.fs` to appear and exits
  non‑zero if it does not** — it never reports success without it. See
  `notes/macfuse-fskit.md`.
- **Watcher.** Installs the auto‑mount watcher. By default it is the
  **event‑driven** watcher: launchd starts `android-mtp-watch` only when the
  phone's MTP interface appears, so **nothing of ours runs while the phone is
  away**. `--watcher=poll` installs the older polling watcher instead (always
  resident, checks the bus every 5 s); `--no-watcher` installs no watcher at
  all, leaving `android-mtp mount`/`android-mtp unmount` for on‑demand use. See
  **Watchers** below.

The only real prerequisites are macOS and, on a first‑time setup, an admin
password for macFUSE. `./install.sh --force-prebuilt` skips the build;
`--no-macfuse` leaves macFUSE alone.

### Configuration

Paths and tunables live in one place, `scripts/lib.sh`, and can be overridden
by an environment variable or by a site config file. To mount two phones side
by side, give each its own mount point and volume name:

```sh
# ${ANDROID_BREW_PREFIX}/etc/android-mtp.conf
ANDROID_MOUNTPOINT=/Volumes/Pixel
ANDROID_VOLNAME=Pixel
```

Other overridable values: `ANDROID_USB_TIMEOUT`, `ANDROID_POLL`,
`ANDROID_MOUNT_WAIT`, `ANDROID_LOG_DIR`. `install.sh` generates the launchd
plists from `launchd/*.plist.in` with these paths substituted, so nothing
hard‑codes `/opt/homebrew`.

### Tested against

Everything below was built and measured on this exact combination. Treat it
as the known-good baseline: a newer version is not necessarily broken, but
it is untested, and macFUSE/macOS updates are what reset the FSKit
extension approval.

| Component | Version |
|---|---|
| macOS | 27.2.1 (build 26B131), arm64 |
| macFUSE | 5.5.0 (FSKit backend, no kernel extension) |
| Go | 1.27.4 darwin/arm64 |
| libusb (Homebrew) | 1.0.30 |
| go-fuse | v3.0.0-rc1 source, vendored + patched (no VCS metadata kept) |
| go-mtpfs | upstream `90e1693` + the fixes below |
| Phone | POCO M5 (`Internal shared storage`); writes also verified on a CPH2793 |

## Use

Just plug in the phone, unlock it, and choose **File transfer**. The watcher
mounts it automatically and it appears in Finder.

Manual control, if ever needed:

```sh
android-mtp mount -b      # mount and open in Finder
android-mtp unmount       # unmount cleanly
android-mtp status        # watcher / daemon / mount state
android-mtp logs -f       # follow the log
android-mtp doctor        # diagnose a phone that will not mount
```

`android-mount`, `android-unmount` and `android-automount` are kept as
symlinks to `android-mtp`, so scripts that use the old names keep working.

Diagnostic (talks MTP directly, bypassing Finder):

```sh
mtptest -debug              # create / write / read-back test over MTP
mtptest -proplist           # compare GetObjectPropList against per-file info
```

## Watchers (idle footprint)

Two auto‑mount strategies ship here; both mount at `/Volumes/Android` and behave
identically once mounted. They differ only in what runs while the phone is away.

| Mode | Install with | No phone attached | Phone mounted |
|---|---|---|---|
| **event** (default) | `./install.sh` | **nothing** — launchd waits in the kernel | `android-mtp-watch` + one `android-automount` + `go-mtpfs` |
| **poll** | `./install.sh --watcher=poll` | one `zsh` loop, an `ioreg` check every 5 s (~20 ms) | that loop + `go-mtpfs` |
| **none** | `./install.sh --no-watcher` | nothing | mount by hand: `android-mtp mount -b` |

The event watcher registers an IOKit launch event (`com.apple.iokit.matching`,
class 6 / subclass 1 / protocol 1 = the MTP interface) and consumes it with
`xpc_set_event_stream_handler(3)`, so launchd spawns it exactly when the
interface appears. It deliberately **stays alive while the phone is attached** —
exiting then would make launchd relaunch it in a loop (`xpc_events(3)`). It
returns only once the phone is gone, leaving launchd idle. Implementation:
`src/android-mtp-watch.c`; it delegates mounting to `android-automount
--supervise`.

That launch event fires on *appearance* only — launchd does **not** deliver a
removal event — and `go-mtpfs` does not itself notice an unplug while the volume
sits idle (it only errors on the next access). So the `--supervise` supervisor
checks for the device disappearing while it is mounted, and takes the stale
mount down. That check runs only while a phone is mounted; with none attached
the job is not running at all, so the idle footprint is still zero.

## Layout

| Path | What |
|---|---|
| `src/go-mtpfs/` | patched go-mtpfs fork + `mtptest/` diagnostic |
| `src/android-mtp-watch.c` | the event watcher (compiled shim; default) |
| `third_party/go-fuse/` | patched go-fuse v3 (vendored for the FSKit fix) |
| `scripts/` | `android-mtp` (one CLI), `lib.sh` (shared config), `ci.sh`, `check-go-fuse-drift.sh` |
| `launchd/` | LaunchAgent templates (`*.plist.in`); `install.sh` fills in the paths |
| `patches/` | the forks as reviewable patches, plus the drift check |
| `notes/` | background: the macFUSE FSKit workaround |
| `vendor/` | prebuilt binaries, libusb, and the macFUSE package (offline setup) |
| `install.sh` | set the mount up from this folder |
| `uninstall.sh` | remove everything it installed |
| `CHANGELOG.md` | pinned versions and what changed |

## Local fixes carried in the fork

The first two are upstream bugs in `hanwen/go-mtpfs` (base commit `90e1693`);
the third is an optimisation.

1. **`mtp/mtp.go` — write fix (the important one).** `bulkWrite` ended every
   data send with a zero‑length USB transfer whenever the payload fit in the
   first packet. On macOS's libusb that transfer *blocks until the USB
   timeout*, so every file creation stalled 20–30 s, macOS gave up with
   `EIO`, and writes appeared to fail. Now the terminating packet is only
   sent when the streaming loop actually wrote data ending on a packet
   boundary.
2. **`mtp/select.go` — crash guard.** `FindDevices` indexed an empty device
   list (`DeviceList.Done`), panicking when no phone was attached.
3. **`fs/fs.go` — batched directory listings.** Upstream read a directory by
   calling `GetObjectInfo` once per file (~2.5–4 ms each over USB). It now
   issues one `GetObjectPropList` (0x9805) per property for the whole
   directory — 4 USB round trips instead of one per file — in
   `mtp/proplist.go`. Devices without the operation (most cameras) fall back
   to the old per-file path automatically.

   Measured on a POCO M5 (1627‑file folder / 2805‑file tree):

   | | before | after |
   |---|---|---|
   | open a 1627-file folder | 19.7 s | 1.3 s |
   | recursive walk of 2805 files | 15.1 s | 2.1 s |

   Directory listings are byte‑identical to the per-file path (same names,
   sizes, modes and mtimes).

   *Caveat: storage roots are excluded.* A storage root has no MTP handle —
   it is represented by `0xFFFFFFFF` — and `GetObjectPropList` reads that
   value as "every object in the storage", not "this folder". Batching them
   therefore asks for the whole phone in one response, which on some devices
   blows the USB timeout and kills the session. Storage roots (a dozen
   entries) use the per-file path.
4. **`mtp/mtp.go` + `main.go` — exit when the connection is lost.** A
   transport failure (`usb.Error`) or a protocol desync (`SyncError`) used
   to close the USB connection but leave the daemon running, still serving
   the mount. The result was a volume in Finder where every operation failed
   and nothing — not Finder, not the watcher — could tell it apart from a
   healthy mount. `go-mtpfs` now calls an `OnFatalError` callback, which the
   mount daemon uses to exit, so the watcher notices and remounts. Device
   errors (`RCError`, e.g. "no such object") are *not* fatal and behave as
   before. The callback runs *before* the connection is closed, because
   closing a device that has already gone away blocks for the full USB
   timeout — waiting for it delayed remounting by 21 s in practice.

## Gotchas

- **"No storage areas" is transient on plug‑in, not a lock setting.** The
  first mount attempt after the phone appears can fail with *the phone reports
  no storage areas*, and the following attempt ~15 s later succeeds with
  nothing done in between — both occurrences in this repo's log behaved that
  way. Android brings MTP storage up asynchronously while the USB mode
  settles, so the watcher's retry is the fix, and it is not worth touching
  the phone.

  The one genuine rule about unlocking: shared storage lives in
  credential‑encrypted storage, so a phone that has **not been unlocked once
  since it last booted** reports nothing at all. After that first unlock the
  screen may be locked — reads and writes keep working.
  *Verified*: with the phone locked, the mounted volume lists, `stat`s and
  writes normally. So a reboot costs one unlock; everyday screen locking
  costs nothing, and **Developer options → Stay awake** is not needed for
  MTP.
- **One phone at a time.** The mount point is fixed at `/Volumes/Android`.
- **`ptpcamerad` steals the device.** macOS's Image Capture daemon
  (`com.apple.ptpcamerad`) claims PTP/MTP devices as soon as they appear.
  While it holds the interface, libusb bulk transfers fail with
  `LIBUSB_ERROR_NOT_FOUND`: `go-mtpfs` mounts successfully, but **every read
  and write on the volume errors** — the mount looks alive and is dead. The
  mount scripts evict it for a few seconds while the session opens. Under SIP
  the agent cannot be booted out, so the durable fix is
  `launchctl disable gui/$(id -u)/com.apple.ptpcamerad` followed by a log out
  and back in. Symptom to recognise: `mtptest` fails at
  `Configure (open session)` with `LIBUSB_ERROR_NOT_FOUND` even though
  `ioreg` shows the phone and its MTP interface.
- **Mount attempts take as long as they take.** If the phone was left
  mid‑transaction by an earlier attempt, `go-mtpfs` spends 20–30 s in its USB
  reset (`Configure` closes the old handle, which blocks for the full USB
  timeout). The watcher therefore waits for the daemon to *exit* rather than
  giving up on a 10 s clock — killing it part‑way through a reset wedges the
  device and turns one slow mount into a permanent retry loop.
- **Sleep/wake self‑heals.** While the machine sleeps the USB bus is reset
  and the phone re‑enumerates, which invalidates the daemon's libusb handle.
  The first I/O afterwards fails as a transport error, the daemon exits, and
  the watcher unmounts the stale volume and mounts again — normally within
  ~15 s of waking. (Before fix 4 above this left a dead volume that looked
  mounted and failed every read.)
- **macFUSE upgrades.** A macFUSE upgrade (or a major macOS update) can reset
  the FSKit extension approval — re-approve it, see `notes/macfuse-fskit.md`.
- **Eject before unplugging.** MTP has no journaling; yanking mid‑write can
  truncate a file.
- **Finder's "folder size" is still a full walk.** Batch listing cut the MTP
  cost by an order of magnitude, but Finder's *Get Info → Size* still has to
  `stat` every file, and macOS revalidates through FSKit each time (raising
  the attribute TTL from 1 s had no measurable effect, so it is left at 1 s).
  Huge trees are therefore still linear — just ~7× faster than before.

## Uninstall

```sh
./uninstall.sh                # remove everything, macFUSE included
./uninstall.sh --keep-macfuse # remove this project but leave macFUSE
```

It stops the watcher and daemon, unmounts the phone, deletes the installed
binaries and logs, removes the bundled libusb **only if it is byte‑for‑byte the
copy this project installed** (Homebrew's is left alone), reverts the Image
Capture hot‑plug default, re‑enables `com.apple.ptpcamerad`, and (unless
`--keep-macfuse`) uninstalls macFUSE with its official uninstaller (admin
prompt). An unknown option is rejected with exit 2 rather than silently doing a
full uninstall. **A reboot** is needed to fully deactivate macFUSE, and a **log
out / back in** to re‑enable `ptpcamerad`.

> **macFUSE and App Management.** macOS protects the enabled File System
> Extension bundle, so `rm` of `/Library/Filesystems/macfuse.fs` is denied even
> to root — and to macFUSE's own uninstaller applet. The one thing that works is
> asking **Finder** to delete it, since the user authorises Finder:
> ```sh
> osascript -e 'tell application "Finder" to delete POSIX file "/Library/Filesystems/macfuse.fs"'
> ```
> The script does this for you (Finder shows an App Management prompt to
> approve). A reboot completes the removal.

Re‑run `./install.sh` afterwards to set everything up again.

## Managing the watcher

```sh
# stop
launchctl bootout gui/$(id -u)/com.pinchiyadav.android-automount

# start
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.pinchiyadav.android-automount.plist

# logs
android-mtp logs -f          # or: tail -f ~/Library/Logs/android/android-automount.log
```

With the default **event** watcher, `launchctl list` and `pgrep` show **nothing**
of ours while the phone is absent — that is expected, not a failure. The job
only exists between the phone appearing and disappearing. Re‑installing with a
different mode is just `./install.sh --watcher=poll` (or `--no-watcher`).

## Licence

The project's own code (scripts, `install.sh`/`uninstall.sh`,
`src/android-mtp-watch.c`, the launchd plists, docs) is under the **BSD
3‑Clause** license in `LICENSE`. Bundled third‑party components and their
licenses are listed in `THIRD_PARTY.md`.
