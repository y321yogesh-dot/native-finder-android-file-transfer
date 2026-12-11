# Third-party components

This project's own code is under the BSD 3-Clause license in `LICENSE`. It
bundles or adapts the following third-party components, which keep their own
licenses (each is included alongside the component).

| Component | Where | License |
|---|---|---|
| `github.com/hanwen/go-mtpfs` | `src/go-mtpfs/` | New BSD — `src/go-mtpfs/LICENSE` |
| `github.com/hanwen/go-fuse` (v3) | `third_party/go-fuse/` | New BSD — `third_party/go-fuse/LICENSE` |
| Go module dependencies (`golang.org/x/sys`, `github.com/ebitengine/purego`, `github.com/hanwen/usb`) | `src/go-mtpfs/vendor/` | see each package's `LICENSE` |
| libusb | `vendor/lib/libusb-1.0.0.dylib` | LGPL-2.1 |
| macFUSE | `vendor/macfuse/macFUSE-5.5.0.dmg` | see the license inside the package |

## Notes

- `third_party/go-fuse` is upstream `v3.0.0-rc1` with **one local patch**:
  in `fskit/fskit_darwin.go`, `api.mount(...)` passes a `quiet` flag of `false`
  instead of `true`, so macFUSE presents its FSKit approval dialog instead of
  failing silently. The patched copy is what `src/go-mtpfs/vendor/` was
  generated from.
- libusb is dynamically linked (LGPL-2.1). The bundled `libusb-1.0.0.dylib` is
  unmodified; the license text is available from the libusb project.
