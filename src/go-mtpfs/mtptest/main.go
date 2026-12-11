// Command mtptest exercises the MTP protocol directly, bypassing the
// filesystem and the FSKit backend entirely. It exists to answer one
// question: do writes fail because of the phone/protocol, or because of
// the mount stack layered on top?
package main

import (
	"bytes"
	"flag"
	"fmt"
	"log"
	"os"
	"time"

	"github.com/hanwen/go-mtpfs/mtp"
)

const noParent = 0xFFFFFFFF

// version is stamped at build time with
// -ldflags "-X main.version=$(git describe ...)".
var version = "dev"

func step(name string, f func() error) error {
	start := time.Now()
	err := f()
	el := time.Since(start).Round(time.Millisecond)
	if err != nil {
		fmt.Printf("[FAIL] %-28s %10s  %v\n", name, el, err)
	} else {
		fmt.Printf("[ ok ] %-28s %10s\n", name, el)
	}
	return err
}

func main() {
	usbTimeout := flag.Int("usb-timeout", 10000, "USB timeout in milliseconds")
	debug := flag.Bool("debug", false, "print MTP request/response trace")
	size := flag.Int("size", 64, "number of bytes to write")
	propList := flag.Bool("proplist", false, "probe GetObjectPropList instead of running the write test")
	folder := flag.String("folder", "Download", "folder to probe with -proplist")
	showVersion := flag.Bool("version", false, "print version and exit")
	flag.Parse()

	if *showVersion {
		fmt.Printf("mtptest %s\n", version)
		return
	}

	log.SetFlags(log.Ltime | log.Lmicroseconds)

	fmt.Println("== selecting device ==")
	dev, err := mtp.SelectDevice("")
	if err != nil {
		log.Fatalf("select device: %v", err)
	}
	defer dev.Close()
	dev.Timeout = *usbTimeout
	dev.MTPDebug = *debug

	if err := step("Configure (open session)", dev.Configure); err != nil {
		os.Exit(1)
	}

	var devInfo mtp.DeviceInfo
	if err := step("GetDeviceInfo", func() error { return dev.GetDeviceInfo(&devInfo) }); err != nil {
		os.Exit(1)
	}
	fmt.Printf("     model=%q android ext=%v\n", devInfo.Model, devInfo.MTPExtension)

	var sids mtp.Uint32Array
	if err := step("GetStorageIDs", func() error { return dev.GetStorageIDs(&sids) }); err != nil {
		os.Exit(1)
	}
	if len(sids.Values) == 0 {
		log.Fatalf("no storage areas reported -- usually transient, retry;\n" +
			"if it persists the phone has not been unlocked since it booted")
	}
	sid := sids.Values[0]

	var st mtp.StorageInfo
	if err := step("GetStorageInfo", func() error { return dev.GetStorageInfo(sid, &st) }); err != nil {
		os.Exit(1)
	}
	fmt.Printf("     storage=%q free=%d\n", st.StorageDescription, st.FreeSpaceInBytes)

	if *propList {
		probePropList(dev, sid, *folder)
		return
	}

	// --- 1. enumerate the root of the storage ---
	var handles mtp.Uint32Array
	step("GetObjectHandles(root)", func() error {
		return dev.GetObjectHandles(sid, 0, noParent, &handles)
	})
	fmt.Printf("     %d objects at storage root\n", len(handles.Values))

	// --- 2. create a folder (SendObjectInfo only, like Mkdir) ---
	dirName := fmt.Sprintf("poco-mtptest-dir-%d", os.Getpid())
	dirObj := mtp.ObjectInfo{
		Filename:         dirName,
		ObjectFormat:     mtp.OFC_Association,
		ModificationDate: time.Now(),
		ParentObject:     noParent,
		StorageID:        sid,
	}
	var dirHandle uint32
	if err := step("mkdir: SendObjectInfo", func() error {
		_, _, h, err := dev.SendObjectInfo(sid, noParent, &dirObj)
		dirHandle = h
		return err
	}); err != nil {
		dev.Close()
		os.Exit(1)
	}
	fmt.Printf("     new folder handle=0x%x\n", dirHandle)

	// --- 3. create a file inside it: SendObjectInfo + SendObject ---
	fileName := "poco-mtptest.txt"
	content := bytes.Repeat([]byte("MTP"), (*size+2)/3)[:*size]
	fileObj := mtp.ObjectInfo{
		Filename:         fileName,
		ObjectFormat:     mtp.OFC_Undefined,
		ModificationDate: time.Now(),
		ParentObject:     dirHandle,
		StorageID:        sid,
		CompressedSize:   0,
	}
	var fileHandle uint32
	if err := step("file: SendObjectInfo", func() error {
		_, _, h, err := dev.SendObjectInfo(sid, dirHandle, &fileObj)
		fileHandle = h
		return err
	}); err != nil {
		cleanup(dev, dirHandle, 0)
		os.Exit(1)
	}
	fmt.Printf("     new file handle=0x%x\n", fileHandle)

	if err := step("file: SendObject(empty)", func() error {
		return dev.SendObject(&bytes.Buffer{}, 0)
	}); err != nil {
		cleanup(dev, dirHandle, fileHandle)
		os.Exit(1)
	}

	if err := step("file: AndroidBeginEdit", func() error {
		return dev.AndroidBeginEditObject(fileHandle)
	}); err != nil {
		cleanup(dev, dirHandle, fileHandle)
		os.Exit(1)
	}
	if err := step("file: AndroidSendPartial", func() error {
		return dev.AndroidSendPartialObject(fileHandle, 0, uint32(len(content)), bytes.NewBuffer(content))
	}); err != nil {
		cleanup(dev, dirHandle, fileHandle)
		os.Exit(1)
	}
	if err := step("file: AndroidEndEdit", func() error {
		return dev.AndroidEndEditObject(fileHandle)
	}); err != nil {
		cleanup(dev, dirHandle, fileHandle)
		os.Exit(1)
	}

	// --- 4. read it back ---
	var back bytes.Buffer
	if err := step("file: GetPartialObject64", func() error {
		return dev.AndroidGetPartialObject64(fileHandle, &back, 0, uint32(len(content)))
	}); err == nil {
		if bytes.Equal(back.Bytes(), content) {
			fmt.Printf("     ROUND-TRIP OK: %d bytes identical\n", len(content))
		} else {
			fmt.Printf("     ROUND-TRIP MISMATCH: wrote %d, read %d (%q)\n",
				len(content), back.Len(), back.Bytes())
		}
	}

	cleanup(dev, dirHandle, fileHandle)
	fmt.Println("== done ==")
}

// probePropList measures GetObjectPropList on this device: which depth
// value returns a folder's children, and how a batched fetch compares
// with one GetObjectInfo per file.
func probePropList(dev *mtp.Device, sid uint32, folder string) {
	var handles mtp.Uint32Array
	if err := step("GetObjectHandles(root)", func() error {
		return dev.GetObjectHandles(sid, 0, noParent, &handles)
	}); err != nil {
		return
	}

	dirHandle := uint32(noParent)
	for _, h := range handles.Values {
		var info mtp.ObjectInfo
		if err := dev.GetObjectInfo(h, &info); err != nil {
			continue
		}
		if info.Filename == folder && info.ObjectFormat == mtp.OFC_Association {
			dirHandle = h
			fmt.Printf("     %q handle=0x%x\n", folder, h)
			break
		}
	}
	if dirHandle == noParent {
		fmt.Printf("no folder %q at the storage root\n", folder)
		return
	}

	var kids mtp.Uint32Array
	if err := step("GetObjectHandles("+folder+")", func() error {
		return dev.GetObjectHandles(sid, 0, dirHandle, &kids)
	}); err != nil {
		return
	}
	fmt.Printf("     %d objects directly inside\n", len(kids.Values))

	start := time.Now()
	got := 0
	for _, h := range kids.Values {
		var info mtp.ObjectInfo
		if err := dev.GetObjectInfo(h, &info); err == nil {
			got++
		}
	}
	el := time.Since(start)
	fmt.Printf("\n[baseline] %d x GetObjectInfo: %v (%.2f ms each)\n",
		got, el.Round(time.Millisecond), float64(el.Milliseconds())/float64(max(got, 1)))

	for _, depth := range []uint32{0, 1, 0xFFFFFFFF} {
		for _, prop := range []uint32{0xFFFFFFFF, uint32(mtp.OPC_ObjectFileName), uint32(mtp.OPC_ObjectSize)} {
			label := "all props"
			switch prop {
			case mtp.OPC_ObjectFileName:
				label = "FileName"
			case mtp.OPC_ObjectSize:
				label = "ObjectSize"
			}

			var list mtp.ObjectPropList
			start := time.Now()
			err := dev.GetObjectPropList(dirHandle, 0, prop, depth, &list)
			el := time.Since(start)
			if err != nil {
				fmt.Printf("[batch] depth=%-10d %-9s FAILED after %v: %v\n",
					depth, label, el.Round(time.Millisecond), err)
				continue
			}
			fmt.Printf("[batch] depth=%-10d %-9s %4d entries, %3d objects, %v\n",
				depth, label, len(list), len(list.HandleSet()), el.Round(time.Millisecond))

			if prop == 0xFFFFFFFF {
				printed := 0
				for _, e := range list {
					if e.ObjectHandle != kids.Values[0] || printed >= 12 {
						break
					}
					name := mtp.OPC_names[int(e.Property)]
					fmt.Printf("        handle 0x%-6x %-28s %-5s %v\n",
						e.ObjectHandle, name, mtp.DTC_names[int(e.DataType)],
						shortValue(e.Value))
					printed++
				}
			}
		}
	}
}

func shortValue(v any) string {
	s := fmt.Sprint(v)
	if len(s) > 48 {
		s = s[:45] + "..."
	}
	return s
}

func cleanup(dev *mtp.Device, dirHandle, fileHandle uint32) {
	fmt.Println("-- cleanup --")
	if fileHandle != 0 {
		step("delete file", func() error { return dev.DeleteObject(fileHandle) })
	}
	if dirHandle != 0 {
		step("delete folder", func() error { return dev.DeleteObject(dirHandle) })
	}
}
