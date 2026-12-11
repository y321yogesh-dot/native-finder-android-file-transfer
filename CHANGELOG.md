# Changelog

Versions here are the ones this project pins, because a macFUSE or macOS
update is exactly what breaks the mount (and resets the FSKit extension
approval). Pin bumps belong in this file together with their re-approval
steps.

## Unreleased

### Fixed
- **macFUSE install no longer fails silently.** `install.sh` opens the bundled
  `.pkg` in Installer.app (the only context that can be shown the macOS 26/27
  *System Files* prompt) and aborts with a non-zero exit if
  `/Library/Filesystems/macfuse.fs` is still absent afterwards, instead of
  printing success regardless. Matches `README`/`notes/macfuse-fskit.md`.
- **Bundled artifacts are verified.** `install.sh` checks `vendor/bin`,
  `vendor/lib` and `vendor/macfuse` against `vendor/SHA256SUMS` (fail-closed)
  before installing anything.
- **`mtp_present` no longer false-positives across USB interfaces.** The three
  MTP interface attributes must now come from the *same* interface. The C
  watcher reads IOKit directly (no `system()`/shell) and the shell helper
  resets its match at every interface record.
- **C watcher log lines are timestamped** and written to the same file as the
  shell scripts.
- **`uninstall.sh` rejects unknown options** (`exit 2`, matching `install.sh`)
  and removes the bundled `libusb-1.0.0.dylib` only when it is byte-for-byte
  the copy we ship.

### Changed
- **One CLI.** `android-mtp mount|unmount|status|logs|doctor`, with
  `android-mount`, `android-unmount` and `android-automount` kept as symlinks.
- **Shared config** in `scripts/lib.sh` (single source of truth for paths,
  timeouts and the mount point) with `ANDROID_MOUNTPOINT` / `ANDROID_VOLNAME`
  overrides and an optional `${ANDROID_BREW_PREFIX}/etc/android-mtp.conf`.
- **Homebrew prefix is derived**, not hard-coded; launchd plists are generated
  from templates at install time. `install.sh` warns/fails clearly on Intel
  Macs without a Go toolchain (the bundled binaries are arm64-only).
- **Logs move to `~/Library/Logs/android/`** with size-based rotation, instead
  of a world-readable file in `/tmp` that is wiped on reboot.
- Binaries are built `-trimpath -ldflags "-s -w -X main.version=…"`, ad-hoc
  signed at install time, and `go-mtpfs -version` / `mtptest -version` now
  work.
- `go-mtpfs` fatal-error handling runs `root.OnUnmount()` (once) before exit.

### Added
- `scripts/ci.sh` — pre-commit gate: `go vet`, unit tests, `clang -Wall`,
  `zsh -n`, `plutil -lint`, `shasum -c`, go-fuse drift check.
- `android-mtp doctor` — one-command diagnosis (watcher, FSKit enablement,
  `ptpcamerad`, device visibility, `mtptest -proplist`).
- `patches/` — the go-fuse quiet patch plus a drift check between the two
  copies of go-fuse.
- Unit tests for the `GetObjectPropList` decoder (`mtp/proplist_test.go`);
  hardware-dependent tests are now behind the `mtpdevice` build tag so
  `go test ./...` passes without a phone.

## Baseline

| Component | Version |
|---|---|
| macOS | 27.2.1 (build 26B131), arm64 |
| macFUSE | 5.5.0 (FSKit backend) |
| Go | 1.27.4 darwin/arm64 |
| libusb (Homebrew) | 1.0.30 |
| go-fuse | v3.0.0-rc1 (vendored + patched) |
| go-mtpfs | upstream `90e1693` + the fixes in `patches/README.md` |
