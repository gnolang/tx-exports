package bhcrypto

import (
	"encoding/binary"
)

// FormatVersion is the first byte of every versioned encoding.
const FormatVersion = 1

// DecodeHat reads version | B | Y | n | n × (c1 | c2 | tag). The length is
// checked before any point is read. c1 may be the identity only in a card that
// has never been mixed, and Y only in an empty hat.
func DecodeHat(b []byte) (Hat, bool) {
	const head = 1 + 2*64
	if len(b) < head+4 || b[0] != FormatVersion {
		return Hat{}, false
	}
	n := int(binary.BigEndian.Uint32(b[head : head+4]))
	if n < 0 || n > (len(b)-head-4)/192 || len(b) != head+4+192*n {
		return Hat{}, false
	}
	base, ok := DecodePoint(b[1:65], false)
	if !ok {
		return Hat{}, false
	}
	lockSum, ok := DecodePoint(b[65:129], n == 0)
	if !ok {
		return Hat{}, false
	}
	cards := make([]Card, n)
	for k := range cards {
		at := head + 4 + 192*k
		var okc1, okc2, oktag bool
		cards[k].C1, okc1 = DecodePoint(b[at:at+64], true)
		cards[k].C2, okc2 = DecodePoint(b[at+64:at+128], false)
		cards[k].Tag, oktag = DecodePoint(b[at+128:at+192], false)
		if !okc1 || !okc2 || !oktag {
			return Hat{}, false
		}
	}
	return Hat{Base: base, LockSum: lockSum, Cards: cards}, true
}
