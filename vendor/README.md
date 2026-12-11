# vendor/ — offline bundle

Everything here exists so `../install.sh` can set the mount up on a machine
with **no network and no Go toolchain**. The large artifacts are kept on disk
but are git-ignored (see `../.gitignore`); only this file and `SHA256SUMS` are
tracked.

| Path | What it is | Version |
| --- | --- | --- |
| `bin/go-mtpfs` | prebuilt patched go-mtpfs (the mount daemon) | this repo's build |
| `bin/mtptest` | prebuilt diagnostic tool | this repo's build |
| `lib/libusb-1.0.0.dylib` | USB library the binaries link against | 1.0.30 |
| `macfuse/macFUSE-5.5.0.dmg` | macFUSE installer package | 5.5.0 |

The two binaries are relinked to `@loader_path/../lib/libusb-1.0.0.dylib`, so
once installed into `/opt/homebrew/bin` they load the library from
`/opt/homebrew/lib` (which `install.sh` populates from `lib/` if needed).

`SHA256SUMS` records the digests of the files as bundled.

## Regenerating the bundle

From the repo root, after `go build`-ing a fresh `go-mtpfs`/`mtptest`:

```sh
cp /opt/homebrew/bin/go-mtpfs vendor/bin/
cp /opt/homebrew/bin/mtptest  vendor/bin/
cp /opt/homebrew/opt/libusb/lib/libusb-1.0.0.dylib vendor/lib/
install_name_tool -change /opt/homebrew/opt/libusb/lib/libusb-1.0.0.dylib \
  @loader_path/../lib/libusb-1.0.0.dylib vendor/bin/go-mtpfs
install_name_tool -change /opt/homebrew/opt/libusb/lib/libusb-1.0.0.dylib \
  @loader_path/../lib/libusb-1.0.0.dylib vendor/bin/mtptest
cp "$(brew --cache --cask macfuse)" vendor/macfuse/macFUSE-5.5.0.dmg
( cd vendor && shasum -a 256 bin/* lib/* macfuse/* > SHA256SUMS )
```
