// Package pack writes and reads compact binary records stored as Gno
// strings.
//
// Why strings: a string is stored inline in its parent object, while every
// struct, slice or pointer becomes a separate object with ~130-300 bytes of
// overhead (SPIKES.md, "Phase 2 optimization"). Redline therefore keeps
// commits, chunks, branches and signatures as packed strings.
//
// Encoding: unsigned LEB128 varints, length-prefixed strings, and raw
// fixed-size byte runs. Writer appends to one []byte (bulk copies are
// native); Reader slices the source string (no per-byte loops).
package pack

// Writer builds a record.
type Writer struct{ b []byte }

// NewWriter returns a writer with capacity n.
func NewWriter(n int) *Writer { return &Writer{b: make([]byte, 0, n)} }

// Uvarint appends v as an unsigned LEB128 varint.
func (w *Writer) Uvarint(v uint64) {
	for v >= 0x80 {
		w.b = append(w.b, byte(v)|0x80)
		v >>= 7
	}
	w.b = append(w.b, byte(v))
}

// Int appends a non-negative int as a varint.
func (w *Writer) Int(v int) {
	if v < 0 {
		panic("pack: negative int")
	}
	w.Uvarint(uint64(v))
}

// Byte appends one byte.
func (w *Writer) Byte(c byte) { w.b = append(w.b, c) }

// String appends a length-prefixed string.
func (w *Writer) String(s string) {
	w.Int(len(s))
	w.b = append(w.b, s...)
}

// Raw appends s without a length prefix (for fixed-size fields).
func (w *Writer) Raw(s string) { w.b = append(w.b, s...) }

// Len is the number of bytes written so far.
func (w *Writer) Len() int { return len(w.b) }

// Done returns the record.
func (w *Writer) Done() string { return string(w.b) }

// Reader decodes a record produced by Writer. Every method panics with
// "pack: short record" on truncated input.
type Reader struct {
	s string
	i int
}

// NewReader reads s.
func NewReader(s string) *Reader { return &Reader{s: s} }

// Uvarint reads a varint.
func (r *Reader) Uvarint() uint64 {
	var v uint64
	var shift uint
	for {
		if r.i >= len(r.s) || shift > 63 {
			panic("pack: short record")
		}
		c := r.s[r.i]
		r.i++
		v |= uint64(c&0x7f) << shift
		if c < 0x80 {
			return v
		}
		shift += 7
	}
}

// Int reads a varint as int.
func (r *Reader) Int() int { return int(r.Uvarint()) }

// Byte reads one byte.
func (r *Reader) Byte() byte {
	if r.i >= len(r.s) {
		panic("pack: short record")
	}
	c := r.s[r.i]
	r.i++
	return c
}

// String reads a length-prefixed string (a slice of the source, no copy).
func (r *Reader) String() string { return r.Raw(r.Int()) }

// Raw reads n bytes.
func (r *Reader) Raw(n int) string {
	if n < 0 || r.i+n > len(r.s) {
		panic("pack: short record")
	}
	s := r.s[r.i : r.i+n]
	r.i += n
	return s
}

// Rest returns the unread remainder.
func (r *Reader) Rest() string {
	s := r.s[r.i:]
	r.i = len(r.s)
	return s
}

// Done reports whether the whole record was read.
func (r *Reader) Done() bool { return r.i == len(r.s) }
