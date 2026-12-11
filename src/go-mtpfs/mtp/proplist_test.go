package mtp

import (
	"bytes"
	"encoding/binary"
	"testing"
)

// le builds a little-endian byte slice by appending values in order.
func le(vals ...any) []byte {
	var b bytes.Buffer
	for _, v := range vals {
		if err := binary.Write(&b, byteOrder, v); err != nil {
			panic(err)
		}
	}
	return b.Bytes()
}

// str encodes a single ObjectPropList DTC_STR value the way the wire
// format does: one byte of UTF-16 code-unit count, then the units in
// little-endian order, terminated by a NUL unit.
func str(s string) []byte {
	units := make([]uint16, 0, len(s)+1)
	for _, r := range s {
		units = append(units, uint16(r))
	}
	units = append(units, 0) // NUL terminator
	var b bytes.Buffer
	b.WriteByte(byte(len(units)))
	for _, u := range units {
		_ = binary.Write(&b, byteOrder, u)
	}
	return b.Bytes()
}

// TestObjectPropListDecode covers the Decode path that the batched
// directory listing depends on: fixed-width values, strings, arrays and
// the 0/0 padding the spec tells hosts to ignore.
func TestObjectPropListDecode(t *testing.T) {
	var payload bytes.Buffer
	payload.Write(le(uint32(4))) // 4 entries
	// handle 0x1000, ObjectSize (0xDC04), UINT32 = 12345
	payload.Write(le(uint32(0x1000), uint16(OPC_ObjectSize), uint16(DTC_UINT32), uint32(12345)))
	// handle 0x1001, ObjectFileName (0xDC07), STR = "a.txt"
	payload.Write(le(uint32(0x1001), uint16(OPC_ObjectFileName), uint16(DTC_STR)))
	payload.Write(str("a.txt"))
	// handle 0x1002, an array of three UINT32s
	payload.Write(le(uint32(0x1002), uint16(0x9999), uint16(DTC_UINT32|DTC_ARRAY_MASK), uint32(3), uint32(10), uint32(20), uint32(30)))
	// 0/0 padding: must be dropped
	payload.Write(le(uint32(0), uint16(0), uint16(DTC_UINT32), uint32(0)))

	var list ObjectPropList
	if err := list.Decode(&payload); err != nil {
		t.Fatalf("Decode: %v", err)
	}
	if len(list) != 3 {
		t.Fatalf("got %d entries, want 3 (padding must be dropped)", len(list))
	}

	if v, ok := list.Get(0x1000, OPC_ObjectSize); !ok || v != uint32(12345) {
		t.Errorf("ObjectSize = %#v (ok=%v), want uint32(12345)", v, ok)
	}
	if v, ok := list.Get(0x1001, OPC_ObjectFileName); !ok || v != "a.txt" {
		t.Errorf("ObjectFileName = %#v (ok=%v), want \"a.txt\"", v, ok)
	}

	arr, ok := list.Get(0x1002, 0x9999)
	if !ok {
		t.Fatal("array entry missing")
	}
	got, ok := arr.([]any)
	if !ok {
		t.Fatalf("array value is %T, want []any", arr)
	}
	want := []any{uint32(10), uint32(20), uint32(30)}
	if len(got) != len(want) {
		t.Fatalf("array length %d, want %d", len(got), len(want))
	}
	for i := range want {
		if got[i] != want[i] {
			t.Errorf("array[%d] = %#v, want %#v", i, got[i], want[i])
		}
	}

	set := list.HandleSet()
	for _, h := range []uint32{0x1000, 0x1001, 0x1002} {
		if !set[h] {
			t.Errorf("HandleSet missing 0x%x", h)
		}
	}
	if set[0] {
		t.Error("HandleSet contains the 0/0 padding handle")
	}
}

func TestObjectPropListDecodeTruncated(t *testing.T) {
	// One entry announced, but the value is cut off.
	var payload bytes.Buffer
	payload.Write(le(uint32(1)))
	payload.Write(le(uint32(0x1000), uint16(OPC_ObjectSize), uint16(DTC_UINT32)))
	payload.Write([]byte{1, 2}) // half a uint32

	var list ObjectPropList
	if err := list.Decode(&payload); err == nil {
		t.Fatal("Decode succeeded on a truncated value, want an error")
	}
}

func TestObjectPropListRejectsImplausibleCount(t *testing.T) {
	var payload bytes.Buffer
	payload.Write(le(uint32(1 << 30)))

	var list ObjectPropList
	if err := list.Decode(&payload); err == nil {
		t.Fatal("Decode accepted an implausible element count, want an error")
	}
}
