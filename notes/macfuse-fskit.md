# Enabling macFUSE's FSKit extension

This stack uses macFUSE's **FSKit** backend so the phone mounts without a
kernel extension. FSKit mounts are allowed only for File System Extensions
that macOS has been told to enable. Normally you flip these on in:

**System Settings → General → Login Items & Extensions → File System Extensions**
→ enable **macFUSE** and **macFUSE (local)**.

## If the toggles are greyed out / ignore clicks

There is a known macOS 26/27 bug (macfuse issues #1194, #1132) where those
toggles are unresponsive. The enablement is really read from a plist, so it
can be set directly:

1. Back up and edit
   `~/Library/Group Containers/group.com.apple.fskit.settings/enabledModules.plist`
   and add these two keys (as `<true/>`):

   - `io.macfuse.app.fsmodule.macfuse`
   - `io.macfuse.app.fsmodule.macfuse-local`

2. Restart the FSKit daemon so it re-reads the file:

   ```sh
   sudo killall fskitd
   ```

3. Mount again. The macFUSE approval dialog should appear; approve it.

Do **not** try to use `pluginkit -e use -i <id>` for this — FSKit does not
read pluginkit's store, and setting it there has no effect (it was tried and
reverted).

## After a macFUSE upgrade or a major macOS update

A macFUSE upgrade or an OS update can reset the extension approval. Symptoms:

- `MFMount: ... File system extension not enabled`
- `fskit mount failed: fskit: macFUSE FSKit extension is not approved`

Re-check the System Settings toggle first; if it's greyed out, repeat the
plist edit above.

## Installing macFUSE on macOS 26/27 (the System Files gate)

On macOS 26/27 the macFUSE *package* itself cannot be installed headlessly.
Writing to `/Library/Filesystems` now requires the System Files permission
(`kTCCServiceSystemPolicySysAdminFiles`), and a process with no GUI (a
background `sudo installer`, or an AppleScript `do shell script`) has nowhere
to show that prompt — macOS just denies it:

```
shove: System Policy: deny(1) file-write-create /Library/Filesystems/macfuse.fs
installer: Error ... NSPOSIXErrorDomain Code=1 "Operation not permitted"
```

(`/Library/Filesystems` also carries the `sunlnk` flag, but the TCC requirement
is the real blocker.) The fix is simply to install from a **GUI context**,
which can present the prompt:

- Run `open "/Volumes/macFUSE/Install macFUSE.pkg"` and click through the
  Installer (**Continue → Agree → Install**, admin password, and **Allow** any
  *App Management / System Files* dialog). `install.sh` does this for you.
- Or, from **Terminal.app** (a GUI app, so it can prompt):
  `sudo installer -pkg "/Volumes/macFUSE/Install macFUSE.pkg" -target /`

Then approve the extension (above) and reboot.

## Why the patched go-fuse

`third_party/go-fuse` carries a one‑line change in
`fskit/fskit_darwin.go` (the `api.mount(...)` call passes a "quiet" flag of
`false` instead of `true`) so that macFUSE actually presents the approval
dialog instead of failing silently. Without it you get "not approved" with no
way to approve.
