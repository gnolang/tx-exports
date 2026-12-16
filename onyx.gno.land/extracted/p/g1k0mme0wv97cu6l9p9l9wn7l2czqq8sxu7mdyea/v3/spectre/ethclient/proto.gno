package ethclient

import "errors"

// Minimal proto3 decoder for the gno.ethclient.v1 messages (decentrio/spectre
// branch gno, proto/gno/ethclient/v1/ethclient.proto). Fails closed on unknown
// fields, wrong wire types, repeated singular fields and truncated input.

type pmsg struct {
	u map[int]uint64
	b map[int][][]byte
}

func readVarint(bz []byte, i int) (uint64, int, error) {
	var v uint64
	for shift := uint(0); shift < 64; shift += 7 {
		if i >= len(bz) {
			return 0, 0, errors.New("proto: truncated varint")
		}
		c := bz[i]
		i++
		if shift == 63 && c > 1 {
			return 0, 0, errors.New("proto: varint overflow")
		}
		v |= uint64(c&0x7f) << shift
		if c < 0x80 {
			return v, i, nil
		}
	}
	return 0, 0, errors.New("proto: varint overflow")
}

func contains(list []int, f int) bool {
	for _, x := range list {
		if x == f {
			return true
		}
	}
	return false
}

// parse decodes a message whose varint fields are varints and whose
// length-delimited fields are lens.
func parse(bz []byte, varints, lens []int) (pmsg, error) {
	m := pmsg{u: map[int]uint64{}, b: map[int][][]byte{}}
	i := 0
	for i < len(bz) {
		t, j, err := readVarint(bz, i)
		if err != nil {
			return m, err
		}
		i = j
		f, wt := int(t>>3), int(t&7)
		switch {
		case wt == 0 && contains(varints, f):
			if _, dup := m.u[f]; dup {
				return m, errors.New("proto: repeated singular field")
			}
			v, j, err := readVarint(bz, i)
			if err != nil {
				return m, err
			}
			i = j
			m.u[f] = v
		case wt == 2 && contains(lens, f):
			n, j, err := readVarint(bz, i)
			if err != nil {
				return m, err
			}
			if n > uint64(len(bz)-j) {
				return m, errors.New("proto: truncated field")
			}
			i = j + int(n)
			m.b[f] = append(m.b[f], bz[j:i])
		default:
			return m, errors.New("proto: unknown field or wrong wire type")
		}
	}
	return m, nil
}

// one returns the single value of a singular length-delimited field (nil if absent).
func (m pmsg) one(f int) ([]byte, error) {
	switch len(m.b[f]) {
	case 0:
		return nil, nil
	case 1:
		return m.b[f][0], nil
	}
	return nil, errors.New("proto: repeated singular field")
}

// fixed returns a singular bytes field that must be exactly n bytes.
func (m pmsg) fixed(f, n int, name string) ([]byte, error) {
	v, err := m.one(f)
	if err != nil {
		return nil, err
	}
	if len(v) != n {
		return nil, errors.New("ethclient: " + name + " has the wrong length")
	}
	return v, nil
}

func (m pmsg) root(f int, name string) ([32]byte, error) {
	var r [32]byte
	v, err := m.fixed(f, 32, name)
	if err != nil {
		return r, err
	}
	copy(r[:], v)
	return r, nil
}

// roots returns a repeated field of 32-byte values.
func (m pmsg) roots(f int, name string) ([][32]byte, error) {
	out := make([][32]byte, len(m.b[f]))
	for i, v := range m.b[f] {
		if len(v) != 32 {
			return nil, errors.New("ethclient: " + name + " node has the wrong length")
		}
		copy(out[i][:], v)
	}
	return out, nil
}
