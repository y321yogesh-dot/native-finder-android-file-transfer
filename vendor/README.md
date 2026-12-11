# vendor/ — offline bundle

Everything here exists so `../install.sh` can set the mount up on a machine
with **no network and no Go toolchain**. The large artifacts are versioned
(tracked) alongside this file and `SHA256SUMS`, so a clone is a complete
offline setup. `install.sh` verifies every one of them against `SHA256SUMS`
before use and aborts on a mismatch.

| Path | What it is | Version |
| --- | --- | --- |
| `bin/go-mtpfs` | prebuilt patched go-mtpfs (the mount daemon) | this repo's build |
| `bin/mtptest` | prebuilt diagnostic tool | this repo's build |
| `bin/android-mtp-watch` | prebuilt event-watcher shim (default watcher) | this repo's build |
| `lib/libusb-1.0.0.dylib` | USB library the binaries link against | 1.0.30 |
| `macfuse/macFUSE-5.5.0.dmg` | macFUSE installer package | 5.5.0 |

The two Go binaries are relinked to `@loader_path/../lib/libusb-1.0.0.dylib`, so
once installed into `/opt/homebrew/bin` they load the library from
`/opt/homebrew/lib` (which `install.sh` populates from `lib/` if needed).
`android-mtp-watch` is a small C/Objective-C shim (built with `clang -fblocks`)
used only by the default event watcher; it links against nothing but libSystem.

`SHA256SUMS` records the digests of the files as bundled.

## Regenerating the bundle

From the repo root, after `go build`-ing a fresh `go-mtpfs`/`mtptest`:

```sh
cp /opt/homebrew/bin/go-mtpfs vendor/bin/
cp /opt/homebrew/bin/mtptest  vendor/bin/
clang -fblocks -O2 -o vendor/bin/android-mtp-watch src/android-mtp-watch.c
cp /opt/homebrew/opt/libusb/lib/libusb-1.0.0.dylib vendor/lib/
install_name_tool -change /opt/homebrew/opt/libusb/lib/libusb-1.0.0.dylib \
  @loader_path/../lib/libusb-1.0.0.dylib vendor/bin/go-mtpfs
install_name_tool -change /opt/homebrew/opt/libusb/lib/libusb-1.0.0.dylib \
  @loader_path/../lib/libusb-1.0.0.dylib vendor/bin/mtptest
cp "$(brew --cache --cask macfuse)" vendor/macfuse/macFUSE-5.5.0.dmg
( cd vendor && shasum -a 256 bin/* lib/* macfuse/* > SHA256SUMS )
```
