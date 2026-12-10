package mtp

import (
	"encoding/binary"
	"fmt"
	"io"
)

// ObjectPropEntry is one property value in a GetObjectPropList response.
type ObjectPropEntry struct {
	ObjectHandle uint32
	Property     uint16
	DataType     uint16
	// Value is a string, a signed/unsigned integer, or a []any for
	// array-typed properties.
	Value any
}

// ObjectPropList is a GetObjectPropList response. The device returns a
// flat list of (handle, property, value) triples covering every object
// matched by the request, in whatever order it likes.
type ObjectPropList []ObjectPropEntry

// Get returns the value of prop for handle.
func (l ObjectPropList) Get(handle uint32, prop uint16) (any, bool) {
	for _, e := range l {
		if e.ObjectHandle == handle && e.Property == prop {
			return e.Value, true
		}
	}
	return nil, false
}

// HandleSet returns the distinct object handles in the list.
func (l ObjectPropList) HandleSet() map[uint32]bool {
	r := make(map[uint32]bool, len(l))
	for _, e := range l {
		r[e.ObjectHandle] = true
	}
	return r
}

// Decode reads a GetObjectPropList data set.
func (l *ObjectPropList) Decode(r io.Reader) error {
	var count uint32
	if err := binary.Read(r, byteOrder, &count); err != nil {
		return fmt.Errorf("prop list count: %w", err)
	}
	// A response is at most a few bytes per property; 16M entries is
	// already far beyond any real directory.
	if count > 1<<24 {
		return fmt.Errorf("prop list: implausible element count %d", count)
	}

	// Fixed-size values are read with io.ReadFull by the string decoder
	// too, so a truncated response is reported instead of silently
	// producing empty fields.
	fr := fullReader{r}

	res := make(ObjectPropList, 0, count)
	for i := uint32(0); i < count; i++ {
		var e ObjectPropEntry
		if err := binary.Read(fr, byteOrder, &e.ObjectHandle); err != nil {
			return fmt.Errorf("prop list element %d: %w", i, err)
		}
		if err := binary.Read(fr, byteOrder, &e.Property); err != nil {
			return fmt.Errorf("prop list element %d: %w", i, err)
		}
		if err := binary.Read(fr, byteOrder, &e.DataType); err != nil {
			return fmt.Errorf("prop list element %d: %w", i, err)
		}
		v, err := decodePropValue(fr, e.DataType)
		if err != nil {
			return fmt.Errorf("prop list element %d (handle 0x%x, property 0x%x): %w",
				i, e.ObjectHandle, e.Property, err)
		}
		e.Value = v

		// 0/0 elements are padding the spec tells hosts to ignore.
		if e.ObjectHandle == 0 && e.Property == 0 {
			continue
		}
		res = append(res, e)
	}
	*l = res
	return nil
}

func decodePropValue(r io.Reader, dt uint16) (any, error) {
	// DTC_STR (0xFFFF) has the array bit set too, so it must be
	// recognised before the array check.
	if dt == DTC_STR {
		return decodeStr(r)
	}
	if dt&DTC_ARRAY_MASK != 0 {
		var n uint32
		if err := binary.Read(r, byteOrder, &n); err != nil {
			return nil, fmt.Errorf("array length: %w", err)
		}
		if n > 1<<20 {
			return nil, fmt.Errorf("implausible array length %d", n)
		}
		arr := make([]any, n)
		for i := range arr {
			v, err := decodePropScalar(r, dt&^DTC_ARRAY_MASK)
			if err != nil {
				return nil, err
			}
			arr[i] = v
		}
		return arr, nil
	}
	return decodePropScalar(r, dt)
}

func decodePropScalar(r io.Reader, dt uint16) (any, error) {
	switch dt {
	case DTC_INT8:
		var v int8
		return v, binary.Read(r, byteOrder, &v)
	case DTC_UINT8:
		var v uint8
		return v, binary.Read(r, byteOrder, &v)
	case DTC_INT16:
		var v int16
		return v, binary.Read(r, byteOrder, &v)
	case DTC_UINT16:
		var v uint16
		return v, binary.Read(r, byteOrder, &v)
	case DTC_INT32:
		var v int32
		return v, binary.Read(r, byteOrder, &v)
	case DTC_UINT32:
		var v uint32
		return v, binary.Read(r, byteOrder, &v)
	case DTC_INT64:
		var v int64
		return v, binary.Read(r, byteOrder, &v)
	case DTC_UINT64:
		var v uint64
		return v, binary.Read(r, byteOrder, &v)
	}
	return nil, fmt.Errorf("unsupported property data type 0x%04x", dt)
}

// fullReader makes single Read calls complete, which is what the
// fixed-width decoders in this package assume.
type fullReader struct{ r io.Reader }

func (f fullReader) Read(p []byte) (int, error) { return io.ReadFull(f.r, p) }
