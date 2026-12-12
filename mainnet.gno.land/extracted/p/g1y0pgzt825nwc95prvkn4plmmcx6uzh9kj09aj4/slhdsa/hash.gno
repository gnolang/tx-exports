package slhdsa

import "crypto/sha256"

// thashOffset is the length of PK.seed || toByte(0, 64-n); the compressed
// address starts here in the tweakable-hash input.
const thashOffset = 64

// verifier holds the per-call scratch space for one verification. All
// tweakable-hash calls (F, H and T_l) reuse buf, so the hash-heavy inner
// loops do not allocate.
type verifier struct {
	p *params

	// buf = PK.seed || toByte(0, 64-n) || ADRSc || M, with room for the
	// longest M (the len*n-byte input of T_len).
	buf []byte
	// tmp holds the WOTS+ chain values, then the FORS roots, before they
	// are compressed by T_len or T_k.
	tmp []byte
	// node is the running XMSS / FORS tree node; base holds base_2b output.
	node []byte
	base []int
}

func newVerifier(p *params, pkSeed []byte) *verifier {
	// The longest tweakable-hash message is T_len (len n-byte values) or
	// T_k (k values); base_2b produces len or k digits.
	maxVals := p.wotsLen
	if p.k > maxVals {
		maxVals = p.k
	}
	v := &verifier{
		p:    p,
		buf:  make([]byte, thashOffset+len(adrsC{})+maxVals*p.n),
		tmp:  make([]byte, maxVals*p.n),
		node: make([]byte, p.n),
		base: make([]int, maxVals),
	}
	copy(v.buf[:p.n], pkSeed) // the zero padding is already in place
	return v
}

// thash computes F, H or T_l (FIPS 205, Section 11.2.1):
//
//	Trunc_n(SHA-256(PK.seed || toByte(0, 64-n) || ADRSc || m1 || m2))
//
// and writes the n-byte result to out. out may alias m1 or m2, because the
// inputs are copied into the scratch buffer before hashing.
func (v *verifier) thash(adrs *adrsC, m1, m2, out []byte) {
	copy(v.buf[thashOffset:], adrs[:])
	off := thashOffset + len(adrs)
	off += copy(v.buf[off:], m1)
	off += copy(v.buf[off:], m2)
	sum := sha256.Sum256(v.buf[:off])
	copy(out, sum[:v.p.n])
}

// hMsg computes H_msg(R, PK.seed, PK.root, M) for M = prefix || msg
// (FIPS 205, Section 11.2.1):
//
//	MGF1-SHA-256(R || PK.seed || SHA-256(R || PK.seed || PK.root || M), m)
func (v *verifier) hMsg(r, pkSeed, pkRoot, prefix, msg []byte) []byte {
	n := v.p.n
	in := make([]byte, 3*n+len(prefix)+len(msg))
	off := copy(in, r)
	off += copy(in[off:], pkSeed)
	off += copy(in[off:], pkRoot)
	off += copy(in[off:], prefix)
	copy(in[off:], msg)
	inner := sha256.Sum256(in)

	// MGF1 (RFC 8017, Appendix B.2.1) with seed R || PK.seed || inner:
	// T = Hash(seed || I2OSP(0, 4)) || Hash(seed || I2OSP(1, 4)) || ...
	seed := make([]byte, 2*n+len(inner)+4)
	off = copy(seed, r)
	off += copy(seed[off:], pkSeed)
	off += copy(seed[off:], inner[:])
	out := make([]byte, 0, v.p.m+len(inner))
	for counter := uint32(0); len(out) < v.p.m; counter++ {
		putUint32(seed[off:], counter)
		block := sha256.Sum256(seed)
		out = append(out, block[:]...)
	}
	return out[:v.p.m]
}

// base2b is base_2b (FIPS 205, Algorithm 4): it writes the first outLen
// b-bit big-endian values of x to out[:outLen].
func base2b(x []byte, b uint, outLen int, out []int) {
	in := 0
	var bits uint
	var total uint32
	mask := (uint32(1) << b) - 1
	for i := 0; i < outLen; i++ {
		for bits < b {
			total = total<<8 | uint32(x[in])
			in++
			bits += 8
		}
		bits -= b
		out[i] = int((total >> bits) & mask)
	}
}
