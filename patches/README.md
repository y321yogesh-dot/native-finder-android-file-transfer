# patches

The forks this project carries, kept as reviewable patches rather than prose.

## go-fuse

`go-fuse-v3.0.0-rc1-fskit-quiet.patch` — the one change in `third_party/go-fuse`
(v3.0.0-rc1): the FSKit backend passes `quiet=false` to `MFMount` so macFUSE
presents its extension-approval dialog instead of failing silently. Apply from
the `third_party/go-fuse` directory:

```sh
cd third_party/go-fuse && patch -p1 < ../../patches/go-fuse-v3.0.0-rc1-fskit-quiet.patch
```

The vendored copy under `src/go-mtpfs/vendor/` is generated from the patched
tree (`go mod vendor`), so the same change appears there. `scripts/check-go-fuse-drift.sh`
fails if the two copies ever disagree.

## go-mtpfs

The go-mtpfs fixes (base upstream `90e1693`) are carried **directly** in
`src/go-mtpfs/`, because the fork also changes the module's own layout:

1. `mtp/mtp.go` — `bulkWrite` sends the terminating short packet only when the
   streamed data actually ended on a packet boundary (upstream sent a
   zero-length transfer whenever the payload fit in one packet, which blocks
   until the USB timeout on macOS's libusb).
2. `mtp/select.go` — `FindDevices` guards the empty device list that used to
   panic when no phone was attached.
3. `mtp/proplist.go` + `fs/fs.go` — batched `GetObjectPropList` directory
   listings, with a per-file fallback for devices (and storage roots) that do
   not support it.
4. `mtp/mtp.go` + `main.go` — `OnFatalError`, so a lost USB connection exits the
   daemon instead of leaving a dead mount.

To see the fork against upstream:

```sh
git clone https://github.com/hanwen/go-mtpfs
diff -ru go-mtpfs/ src/go-mtpfs/ -x vendor -x .git
```

`mtp/proplist_test.go` (upstream has no such test) covers fix 3's decoder.
