module github.com/hanwen/go-mtpfs

go 1.25.0

require (
	github.com/hanwen/go-fuse/v3 v3.0.0-rc1
	github.com/hanwen/usb v0.0.0-20141217151552-69aee4530ac7
)

require (
	github.com/ebitengine/purego v0.10.0 // indirect
	golang.org/x/sys v0.45.0 // indirect
)

replace github.com/hanwen/go-fuse/v3 => ../../third_party/go-fuse
