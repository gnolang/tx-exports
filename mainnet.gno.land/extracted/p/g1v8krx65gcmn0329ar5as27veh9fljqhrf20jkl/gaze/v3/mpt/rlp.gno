// Package mpt verifies Ethereum Merkle Patricia Trie proofs inside Gno.
//
// A light client cannot execute foreign contracts, but it can check that a
// value belongs to the state of a foreign chain. The chain identifies its state
// with a single 32 byte root, and every account and every storage slot is
// addressable by a path from that root. Given the nodes along one path, this
// package recomputes the hashes up to the root and returns the value that the
// path addresses. A proof is therefore a pure function of bytes, and a Gno realm
// can verify it deterministically with no network access and no trust in the
// caller that supplied it.
//
// The package implements the three layers that the proof format needs: RLP, the
// hex prefix path encoding of the trie, and the node walk. The Ethereum account
// and storage proof helpers built on top of them live in ethproof.gno.
//
// The package is a Gaze native extension. The upstream z-fi/pm contracts read
// foreign state through staticcall, which Gno cannot do, so this code has no
// upstream counterpart. See docs/DESIGN.md and docs/STATE-ORACLE-SPEC.md.
package mpt

// Item is one RLP item. An item is either a byte string or a list of items.
type Item struct {
	Bytes  []byte
	Items  []Item
	IsList bool
}

// StrItem wraps a byte string as an RLP item.
func StrItem(b []byte) Item {
	return Item{Bytes: b}
}

// ListItem wraps items as a list.
func ListItem(items ...Item) Item {
	return Item{Items: items, IsList: true}
}

// Encode returns the canonical RLP encoding of an item.
func Encode(it Item) []byte {
	return appendItem(nil, it)
}

// EncodeBytes returns the RLP encoding of a byte string.
func EncodeBytes(b []byte) []byte {
	return appendString(nil, b)
}

// EncodeList returns the RLP encoding of a list of byte strings.
func EncodeList(items [][]byte) []byte {
	body := make([]byte, 0, 64)
	for i := 0; i < len(items); i++ {
		body = appendString(body, items[i])
	}
	dst := appendHeader(nil, 0xc0, 0xf7, len(body))
	return append(dst, body...)
}

// Decode parses exactly one canonical RLP item and rejects trailing bytes.
func Decode(b []byte) (Item, bool) {
	it, pos, ok := decodeAt(b, 0)
	if !ok || pos != len(b) {
		return Item{}, false
	}
	return it, true
}

func appendItem(dst []byte, it Item) []byte {
	if !it.IsList {
		return appendString(dst, it.Bytes)
	}
	body := make([]byte, 0, 64)
	for i := 0; i < len(it.Items); i++ {
		body = appendItem(body, it.Items[i])
	}
	dst = appendHeader(dst, 0xc0, 0xf7, len(body))
	return append(dst, body...)
}

func appendString(dst, b []byte) []byte {
	// A single byte below 0x80 is its own encoding.
	if len(b) == 1 && b[0] < 0x80 {
		return append(dst, b[0])
	}
	dst = appendHeader(dst, 0x80, 0xb7, len(b))
	return append(dst, b...)
}

// appendHeader writes the length prefix of a string or a list. A payload shorter
// than 56 bytes carries its length in the first byte, and a longer payload
// carries the byte length of the length in the first byte.
func appendHeader(dst []byte, short, long byte, n int) []byte {
	if n <= 55 {
		return append(dst, short+byte(n))
	}
	var buf [8]byte
	i := 8
	for v := n; v > 0; v >>= 8 {
		i--
		buf[i] = byte(v)
	}
	dst = append(dst, long+byte(8-i))
	return append(dst, buf[i:]...)
}

// decodeAt parses one item starting at pos and returns the item and the position
// after it. The parser rejects every non canonical form, because a trie node is
// hashed over its exact encoding and a lenient parser would accept bytes that
// the chain never produced.
func decodeAt(b []byte, pos int) (Item, int, bool) {
	if pos < 0 || pos >= len(b) {
		return Item{}, 0, false
	}
	c := b[pos]
	switch {
	case c < 0x80:
		return Item{Bytes: b[pos : pos+1]}, pos + 1, true
	case c <= 0xb7:
		l := int(c - 0x80)
		start := pos + 1
		if start+l > len(b) {
			return Item{}, 0, false
		}
		if l == 1 && b[start] < 0x80 {
			return Item{}, 0, false
		}
		return Item{Bytes: b[start : start+l]}, start + l, true
	case c <= 0xbf:
		lengthOfLength := int(c - 0xb7)
		start := pos + 1
		if start+lengthOfLength > len(b) || b[start] == 0 {
			return Item{}, 0, false
		}
		l, ok := bigEndianInt(b[start : start+lengthOfLength])
		if !ok || l <= 55 {
			return Item{}, 0, false
		}
		body := start + lengthOfLength
		if l > len(b)-body {
			return Item{}, 0, false
		}
		return Item{Bytes: b[body : body+l]}, body + l, true
	case c <= 0xf7:
		l := int(c - 0xc0)
		start := pos + 1
		if start+l > len(b) {
			return Item{}, 0, false
		}
		items, ok := decodeList(b, start, start+l)
		if !ok {
			return Item{}, 0, false
		}
		return Item{Items: items, IsList: true}, start + l, true
	default:
		lengthOfLength := int(c - 0xf7)
		start := pos + 1
		if start+lengthOfLength > len(b) || b[start] == 0 {
			return Item{}, 0, false
		}
		l, ok := bigEndianInt(b[start : start+lengthOfLength])
		if !ok || l <= 55 {
			return Item{}, 0, false
		}
		body := start + lengthOfLength
		if l > len(b)-body {
			return Item{}, 0, false
		}
		items, ok := decodeList(b, body, body+l)
		if !ok {
			return Item{}, 0, false
		}
		return Item{Items: items, IsList: true}, body + l, true
	}
}

func decodeList(b []byte, start, end int) ([]Item, bool) {
	items := make([]Item, 0, 17)
	pos := start
	for pos < end {
		it, next, ok := decodeAt(b, pos)
		if !ok || next > end {
			return nil, false
		}
		items = append(items, it)
		pos = next
	}
	if pos != end {
		return nil, false
	}
	return items, true
}

func bigEndianInt(b []byte) (int, bool) {
	if len(b) == 0 || len(b) > 8 {
		return 0, false
	}
	n := 0
	for i := 0; i < len(b); i++ {
		n = n<<8 | int(b[i])
	}
	return n, true
}
