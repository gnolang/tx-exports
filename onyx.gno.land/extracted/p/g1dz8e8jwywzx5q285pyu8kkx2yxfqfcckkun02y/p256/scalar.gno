package p256

import (
	"bytes"
	"crypto/modexp"
)

var (
	// P-256 curve order n
	p256NBytes = []byte{
		0xff, 0xff, 0xff, 0xff, 0x00, 0x00, 0x00, 0x00,
		0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
		0xbc, 0xe6, 0xfa, 0xad, 0xa7, 0x17, 0x9e, 0x84,
		0xf3, 0xb9, 0xca, 0xc2, 0xfc, 0x63, 0x25, 0x51,
	}
	// n - 2 (for Fermat inversion s^-1 = s^(n-2) mod n via crypto/modexp)
	p256Nm2Bytes = []byte{
		0xff, 0xff, 0xff, 0xff, 0x00, 0x00, 0x00, 0x00,
		0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
		0xbc, 0xe6, 0xfa, 0xad, 0xa7, 0x17, 0x9e, 0x84,
		0xf3, 0xb9, 0xca, 0xc2, 0xfc, 0x63, 0x25, 0x4f,
	}
	// floor(n / 2) for canonical low-S malleability protection
	p256HalfNBytes = []byte{
		0x7f, 0xff, 0xff, 0xff, 0x80, 0x00, 0x00, 0x00,
		0x7f, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
		0xde, 0x73, 0x7d, 0x56, 0xd3, 0x8b, 0xcf, 0x42,
		0x79, 0xdc, 0xe5, 0x61, 0x7e, 0x31, 0x92, 0xa8,
	}
	// p - n: when r < p - n, affine X in [n, p-1] reduces mod n to r
	p256PMinusNBytes = []byte{
		0x00, 0x00, 0x00, 0x00, 0xff, 0xff, 0xff, 0xff,
		0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
		0x43, 0x19, 0x05, 0x52, 0x58, 0xe8, 0x61, 0x7b,
		0x0c, 0x46, 0x35, 0x3d, 0x03, 0x9c, 0xda, 0xb0,
	}
	zero32 = make([]byte, 32)
)

// isValidScalar returns true iff len(b) == 32 and 1 <= b < n.
func isValidScalar(b []byte) bool {
	if len(b) != 32 {
		return false
	}
	if bytes.Equal(b, zero32) {
		return false
	}
	return bytes.Compare(b, p256NBytes) < 0
}

// IsLowS returns true iff s is a valid P-256 scalar with 1 <= s <= n/2.
func IsLowS(s []byte) bool {
	if !isValidScalar(s) {
		return false
	}
	return bytes.Compare(s, p256HalfNBytes) <= 0
}

// NormalizeLowS returns s unchanged if s <= n/2, or n - s if s > n/2.
// Returns nil if s is not a valid scalar in [1, n-1].
func NormalizeLowS(s []byte) []byte {
	if !isValidScalar(s) {
		return nil
	}
	if bytes.Compare(s, p256HalfNBytes) <= 0 {
		out := make([]byte, 32)
		copy(out, s)
		return out
	}
	return bytesSub32(p256NBytes, s)
}

// reduceModN reduces a 32-byte big-endian hash e into [0, n-1].
func reduceModN(e []byte) []byte {
	out := make([]byte, 32)
	copy(out, e)
	if bytes.Compare(out, p256NBytes) >= 0 {
		return bytesSub32(out, p256NBytes)
	}
	return out
}

func bytesAdd32Carry(a, b []byte) []byte {
	out := make([]byte, 33)
	var c uint16
	for i := 31; i >= 0; i-- {
		s := uint16(a[i]) + uint16(b[i]) + c
		out[i+1] = byte(s)
		c = s >> 8
	}
	out[0] = byte(c)
	return out
}

func bytesSub32(a, b []byte) []byte {
	out := make([]byte, 32)
	var borrow int16
	for i := 31; i >= 0; i-- {
		d := int16(a[i]) - int16(b[i]) - borrow
		if d < 0 {
			d += 256
			borrow = 1
		} else {
			borrow = 0
		}
		out[i] = byte(d)
	}
	return out
}

func scalarSubModN(a, b []byte) []byte {
	out := make([]byte, 32)
	var borrow int16
	for i := 31; i >= 0; i-- {
		d := int16(a[i]) - int16(b[i]) - borrow
		if d < 0 {
			d += 256
			borrow = 1
		} else {
			borrow = 0
		}
		out[i] = byte(d)
	}
	if borrow != 0 {
		var c uint16
		for i := 31; i >= 0; i-- {
			s := uint16(out[i]) + uint16(p256NBytes[i]) + c
			out[i] = byte(s)
			c = s >> 8
		}
	}
	return out
}

func scalarDiv2ModN(a []byte) []byte {
	tmp := make([]byte, 33)
	copy(tmp[1:], a)
	if tmp[32]&1 == 1 {
		var c uint16
		for i := 31; i >= 0; i-- {
			s := uint16(tmp[i+1]) + uint16(p256NBytes[i]) + c
			tmp[i+1] = byte(s)
			c = s >> 8
		}
		tmp[0] = byte(c)
	}
	out := make([]byte, 32)
	for i := 0; i < 32; i++ {
		out[i] = (tmp[i] << 7) | (tmp[i+1] >> 1)
	}
	return out
}

// scalarInvModN computes s^-1 mod n via native crypto/modexp.
func scalarInvModN(s []byte) []byte {
	return modexp.ModExp(s, p256Nm2Bytes, p256NBytes)
}

// scalarMulModN computes (a * b) mod n = ((a+b)^2 - a^2 - b^2)/2 mod n via native crypto/modexp.
func scalarMulModN(a, b []byte) []byte {
	apb := bytesAdd32Carry(a, b)
	s1 := modexp.ModExp(apb, expTwo, p256NBytes)
	s2 := modexp.ModExp(a, expTwo, p256NBytes)
	s3 := modexp.ModExp(b, expTwo, p256NBytes)
	t := scalarSubModN(s1, s2)
	t = scalarSubModN(t, s3)
	return scalarDiv2ModN(t)
}

func getBit(b []byte, bit int) uint8 {
	byteIdx := 31 - (bit >> 3)
	bitIdx := uint(bit & 7)
	return (b[byteIdx] >> bitIdx) & 1
}

// computeWNAF computes width-w Non-Adjacent Form for a 32-byte big-endian scalar.
func computeWNAF(scalar []byte, w uint) [257]int8 {
	var naf [257]int8
	var d [5]uint64
	for i := 0; i < 4; i++ {
		off := (3 - i) * 8
		d[i] = uint64(scalar[off])<<56 | uint64(scalar[off+1])<<48 | uint64(scalar[off+2])<<40 | uint64(scalar[off+3])<<32 |
			uint64(scalar[off+4])<<24 | uint64(scalar[off+5])<<16 | uint64(scalar[off+6])<<8 | uint64(scalar[off+7])
	}
	mask := uint64((1 << w) - 1)
	half := int64(1 << (w - 1))
	modW := int64(1 << w)

	for i := 0; i < 257; i++ {
		if (d[0] | d[1] | d[2] | d[3] | d[4]) == 0 {
			break
		}
		if d[0]&1 == 1 {
			v := int64(d[0] & mask)
			if v >= half {
				v -= modW
			}
			naf[i] = int8(v)
			if v > 0 {
				uv := uint64(v)
				var bw uint64
				if d[0] < uv {
					bw = 1
				}
				d[0] -= uv
				for k := 1; k < 5 && bw != 0; k++ {
					if d[k] == 0 {
						d[k] = 0xffffffffffffffff
					} else {
						d[k]--
						bw = 0
					}
				}
			} else {
				uv := uint64(-v)
				s := d[0] + uv
				var c uint64
				if s < d[0] {
					c = 1
				}
				d[0] = s
				for k := 1; k < 5 && c != 0; k++ {
					d[k]++
					if d[k] != 0 {
						c = 0
					}
				}
			}
		}
		d[0] = (d[0] >> 1) | (d[1] << 63)
		d[1] = (d[1] >> 1) | (d[2] << 63)
		d[2] = (d[2] >> 1) | (d[3] << 63)
		d[3] = (d[3] >> 1) | (d[4] << 63)
		d[4] >>= 1
	}
	return naf
}
