package pixelsvg

import "errors"

// Buffer is a rectangular grid of pixels packed at a fixed bit depth. Each
// pixel is an unsigned value in [0, 2^Bpp). Pixels are laid out row-major and
// packed most-significant-first within each byte, so the hex form reads
// left-to-right, top-to-bottom.
type Buffer struct {
	w, h int
	bpp  int
	data []byte
}

var (
	ErrBadBpp    = errors.New("pixelsvg: bpp must be 1, 2, 4 or 8")
	ErrBadDims   = errors.New("pixelsvg: width and height must be positive")
	ErrOutOfRange = errors.New("pixelsvg: coordinate out of range")
	ErrBadColor  = errors.New("pixelsvg: color value does not fit in bpp")
	ErrBadHex    = errors.New("pixelsvg: invalid hex string")
	ErrHexLen    = errors.New("pixelsvg: hex length does not match buffer size")
)

// validBpp reports whether b is a supported bit depth (a divisor of 8).
func validBpp(b int) bool { return b == 1 || b == 2 || b == 4 || b == 8 }

// byteLen returns the number of bytes needed to pack w*h pixels at bpp bits.
func byteLen(w, h, bpp int) int {
	bits := w * h * bpp
	return (bits + 7) / 8
}

// New returns a zeroed Buffer (every pixel is color 0). bpp must be 1, 2, 4 or
// 8. It panics on invalid arguments, because a bad Buffer size is a programming
// error, not runtime data.
func New(w, h, bpp int) *Buffer {
	if w <= 0 || h <= 0 {
		panic(ErrBadDims)
	}
	if !validBpp(bpp) {
		panic(ErrBadBpp)
	}
	return &Buffer{w: w, h: h, bpp: bpp, data: make([]byte, byteLen(w, h, bpp))}
}

// Width, Height and Bpp report the buffer geometry.
func (b *Buffer) Width() int  { return b.w }
func (b *Buffer) Height() int { return b.h }
func (b *Buffer) Bpp() int    { return b.bpp }

// MaxColor returns the exclusive upper bound on a pixel value (2^Bpp).
func (b *Buffer) MaxColor() int { return 1 << uint(b.bpp) }

// In reports whether (x, y) is inside the buffer.
func (b *Buffer) In(x, y int) bool { return x >= 0 && x < b.w && y >= 0 && y < b.h }

// pixelIndex returns the linear pixel index for (x, y); caller must bounds-check.
func (b *Buffer) pixelIndex(x, y int) int { return y*b.w + x }

// Get returns the color value at (x, y). It returns 0 for out-of-range
// coordinates so rendering of untrusted data never panics.
func (b *Buffer) Get(x, y int) int {
	if !b.In(x, y) {
		return 0
	}
	idx := b.pixelIndex(x, y)
	ppb := 8 / b.bpp               // pixels per byte
	byteOff := idx / ppb
	// position within the byte, counting from the most-significant pixel slot
	slot := idx % ppb
	shift := uint(8 - b.bpp*(slot+1))
	mask := byte((1 << uint(b.bpp)) - 1)
	return int((b.data[byteOff] >> shift) & mask)
}

// Set writes color at (x, y). It returns an error for an out-of-range
// coordinate or a color that does not fit in Bpp bits, so realms can validate
// user input without a panic.
func (b *Buffer) Set(x, y, color int) error {
	if !b.In(x, y) {
		return ErrOutOfRange
	}
	if color < 0 || color >= b.MaxColor() {
		return ErrBadColor
	}
	idx := b.pixelIndex(x, y)
	ppb := 8 / b.bpp
	byteOff := idx / ppb
	slot := idx % ppb
	shift := uint(8 - b.bpp*(slot+1))
	mask := byte((1 << uint(b.bpp)) - 1)
	b.data[byteOff] = (b.data[byteOff] &^ (mask << shift)) | (byte(color)&mask)<<shift
	return nil
}

// Fill sets every pixel to color. It panics if color does not fit in Bpp bits.
func (b *Buffer) Fill(color int) {
	if color < 0 || color >= b.MaxColor() {
		panic(ErrBadColor)
	}
	if color == 0 {
		for i := range b.data {
			b.data[i] = 0
		}
		return
	}
	for y := 0; y < b.h; y++ {
		for x := 0; x < b.w; x++ {
			_ = b.Set(x, y, color)
		}
	}
}

const hexDigits = "0123456789abcdef"

// Hex returns the packed pixel data as a lowercase hex string. Two hex chars
// per byte; length is 2*ceil(w*h*bpp/8).
func (b *Buffer) Hex() string {
	out := make([]byte, len(b.data)*2)
	for i, c := range b.data {
		out[i*2] = hexDigits[c>>4]
		out[i*2+1] = hexDigits[c&0x0f]
	}
	return string(out)
}

// hexVal decodes one hex digit, or returns (0, false).
func hexVal(c byte) (byte, bool) {
	switch {
	case c >= '0' && c <= '9':
		return c - '0', true
	case c >= 'a' && c <= 'f':
		return c - 'a' + 10, true
	case c >= 'A' && c <= 'F':
		return c - 'A' + 10, true
	}
	return 0, false
}

// LoadHex overwrites the buffer's pixels from a hex string previously produced
// by Hex() for a buffer of the same geometry. It returns an error on a bad
// character or wrong length, and leaves the buffer unchanged in that case.
func (b *Buffer) LoadHex(s string) error {
	want := len(b.data) * 2
	if len(s) != want {
		return ErrHexLen
	}
	tmp := make([]byte, len(b.data))
	for i := 0; i < len(b.data); i++ {
		hi, ok1 := hexVal(s[i*2])
		lo, ok2 := hexVal(s[i*2+1])
		if !ok1 || !ok2 {
			return ErrBadHex
		}
		tmp[i] = hi<<4 | lo
	}
	copy(b.data, tmp)
	return nil
}

// FromHex builds a new w*h buffer at the given bpp from a hex string. It is the
// inverse of Hex() and validates both bpp and length.
func FromHex(w, h, bpp int, s string) (*Buffer, error) {
	if w <= 0 || h <= 0 {
		return nil, ErrBadDims
	}
	if !validBpp(bpp) {
		return nil, ErrBadBpp
	}
	b := &Buffer{w: w, h: h, bpp: bpp, data: make([]byte, byteLen(w, h, bpp))}
	if err := b.LoadHex(s); err != nil {
		return nil, err
	}
	return b, nil
}

// Clone returns a deep copy of the buffer.
func (b *Buffer) Clone() *Buffer {
	d := make([]byte, len(b.data))
	copy(d, b.data)
	return &Buffer{w: b.w, h: b.h, bpp: b.bpp, data: d}
}
