// Copyright 2012 Google Inc. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

package main

import (
	"flag"
	"fmt"
	"log"
	"os"
	"strings"
	"sync"
	"syscall"
	"time"

	fusefs "github.com/hanwen/go-fuse/v3/fs"
	"github.com/hanwen/go-fuse/v3/fskit"
	"github.com/hanwen/go-fuse/v3/fuse"
	"github.com/hanwen/go-mtpfs/fs"
	"github.com/hanwen/go-mtpfs/mtp"
)

// version is stamped at build time with
// -ldflags "-X main.version=$(git describe ...)".
var version = "dev"

func main() {
	showVersion := flag.Bool("version", false, "print version and exit")
	debug := flag.String("debug", "", "comma-separated list of debugging options: usb, data, mtp, fuse")
	usbTimeout := flag.Int("usb-timeout", 5000, "timeout in milliseconds")
	vfat := flag.Bool("vfat", true, "assume removable RAM media uses VFAT, and rewrite names.")
	other := flag.Bool("allow-other", false, "allow other users to access mounted fuse. Default: false.")
	deviceFilter := flag.String("dev", "",
		"regular expression to filter device IDs, "+
			"which are composed of manufacturer/product/serial.")
	storageFilter := flag.String("storage", "", "regular expression to filter storage areas.")
	android := flag.Bool("android", true, "use android extensions if available")
	backend := flag.String("backend", "auto", "macOS mount backend: auto, fskit, or kernel")
	volname := flag.String("volname", "Android",
		"macOS Finder volume name (macFUSE defaults to \"macFUSE Volume\")")
	flag.Parse()

	if *showVersion {
		fmt.Printf("go-mtpfs %s\n", version)
		return
	}

	if len(flag.Args()) != 1 {
		log.Fatalf("Usage: %s [options] MOUNT-POINT\n", os.Args[0])
	}
	mountpoint := flag.Arg(0)

	dev, err := mtp.SelectDevice(*deviceFilter)
	if err != nil {
		log.Fatalf("detect failed: %v", err)
	}
	defer dev.Close()
	debugs := map[string]bool{}
	for _, s := range strings.Split(*debug, ",") {
		debugs[s] = true
	}
	dev.MTPDebug = debugs["mtp"]
	dev.DataDebug = debugs["data"]
	dev.USBDebug = debugs["usb"]
	dev.Timeout = *usbTimeout
	if err = dev.Configure(); err != nil {
		log.Fatalf("Configure failed: %v", err)
	}

	sids, err := fs.SelectStorages(dev, *storageFilter)
	if err != nil {
		log.Fatalf("selectStorages failed: %v", err)
	}
	if len(sids) == 0 {
		log.Fatalf("the phone reports no storage areas.\n" +
			"This is usually transient: Android brings MTP storage up a few\n" +
			"seconds after the USB mode settles, so retrying normally works (the\n" +
			"automount watcher does exactly that). If it persists, the phone has\n" +
			"not been unlocked since it last booted -- shared storage is in\n" +
			"credential-encrypted storage, which stays unavailable until then.\n" +
			"Also confirm \"File transfer\" is chosen in the USB notification.")
	}

	opts := fs.DeviceFsOptions{
		RemovableVFat: *vfat,
		Android:       *android,
	}
	root, err := fs.NewDeviceFSRoot(dev, sids, opts)
	if err != nil {
		log.Fatalf("NewDeviceFs failed: %v", err)
	}

	// A USB error means the connection is gone for good: the phone was
	// unplugged, or the bus was reset and the device re-enumerated (what
	// happens to a laptop waking from sleep). Serving on would present a
	// mounted volume where every operation fails -- and nothing, not the
	// Finder nor the watcher, can tell that apart from a healthy mount.
	//
	// Exit instead, so the watcher sees the daemon go away, unmounts the
	// stale volume and mounts afresh. The one piece of teardown that is safe
	// here runs; dev.Close() is deliberately *not* called, because closing a
	// device that has already gone away blocks for the full USB timeout
	// (~20s) and would delay the remount. The callback may fire from a FUSE
	// thread mid-operation, so make it run at most once.
	var fatalOnce sync.Once
	dev.OnFatalError = func(err error) {
		fatalOnce.Do(func() {
			log.Printf("USB connection lost (%v); exiting for the watcher to remount", err)
			root.OnUnmount()
			os.Exit(1)
		})
	}

	sec := time.Second
	mountOpts := &fusefs.Options{
		MountOptions: fuse.MountOptions{
			SingleThreaded: true,
			AllowOther:     *other,
			Debug:          debugs["fuse"] || debugs["fs"],
			// Without this, macFUSE names the Finder volume "macFUSE Volume".
			Options: []string{"volname=" + *volname},
		},
		UID:          uint32(syscall.Getuid()),
		GID:          uint32(syscall.Getgid()),
		AttrTimeout:  &sec,
		EntryTimeout: &sec,
	}
	// On macOS, prefer the kext-free FSKit backend (macFUSE 5.3+, macOS 15.4+).
	// Fall back to the kernel-extension backend on older systems or on request.
	useFskit := false
	switch *backend {
	case "fskit":
		useFskit = true
	case "kernel":
		useFskit = false
	case "auto":
		useFskit = fskit.Available()
	default:
		log.Fatalf("unknown -backend %q (want auto, fskit or kernel)", *backend)
	}

	if useFskit {
		srv, err := fskit.Mount(mountpoint, root, mountOpts)
		if err != nil {
			log.Fatalf("fskit mount failed: %v", err)
		}
		log.Printf("mounted via macFUSE FSKit backend (no kernel extension)")
		srv.Wait()
	} else {
		server, err := fusefs.Mount(mountpoint, root, mountOpts)
		if err != nil {
			log.Fatalf("mount failed: %v", err)
		}
		server.WaitMount()
		log.Printf("mounted via macFUSE kernel-extension backend")
		server.Wait()
	}
	root.OnUnmount()
}
