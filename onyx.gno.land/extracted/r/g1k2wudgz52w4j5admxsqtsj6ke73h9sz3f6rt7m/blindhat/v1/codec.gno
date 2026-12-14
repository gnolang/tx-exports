package blindhat

// Records the realm keeps many of (members, changes, flags, requests, wallet
// records) are packed into one string each. A struct or tree node of its own
// costs 1–2 KB of storage deposit whatever it holds; a packed string costs
// its bytes and a little more.
//
// A packed record is a run of fields: a string is a 2-byte length and its
// bytes, a number is 8 bytes, a bool 1 byte, all big-endian.

type packer struct{ b []byte }

func (p *packer) str(s string) *packer {
	if len(s) > 0xffff {
		panic("A stored text is too long.")
	}
	p.b = append(p.b, byte(len(s)>>8), byte(len(s)))
	p.b = append(p.b, s...)
	return p
}

func (p *packer) num(v int64) *packer {
	u := uint64(v)
	p.b = append(p.b, byte(u>>56), byte(u>>48), byte(u>>40), byte(u>>32), byte(u>>24), byte(u>>16), byte(u>>8), byte(u))
	return p
}

func (p *packer) bit(v bool) *packer {
	if v {
		p.b = append(p.b, 1)
	} else {
		p.b = append(p.b, 0)
	}
	return p
}

func (p *packer) done() string { return string(p.b) }

// unpacker reads fields in the order they were packed. The realm writes
// every record itself, so a short record is a bug and panics.
type unpacker struct {
	s  string
	at int
}

func (u *unpacker) str() string {
	n := int(u.s[u.at])<<8 | int(u.s[u.at+1])
	v := u.s[u.at+2 : u.at+2+n]
	u.at += 2 + n
	return v
}

func (u *unpacker) num() int64 {
	var v uint64
	for i := 0; i < 8; i++ {
		v = v<<8 | uint64(u.s[u.at+i])
	}
	u.at += 8
	return int64(v)
}

func (u *unpacker) bit() bool {
	v := u.s[u.at] != 0
	u.at++
	return v
}

// firstStr is the first field of a packed record, read without unpacking
// the rest.
func firstStr(s string) string {
	n := int(s[0])<<8 | int(s[1])
	return s[2 : 2+n]
}

// appendU32 adds v to a string of 4-byte indexes.
func appendU32(s string, v int) string {
	return s + string([]byte{byte(v >> 24), byte(v >> 16), byte(v >> 8), byte(v)})
}

func u32At(s string, i int) int {
	at := 4 * i
	return int(s[at])<<24 | int(s[at+1])<<16 | int(s[at+2])<<8 | int(s[at+3])
}
