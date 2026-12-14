package bhcrypto

import (
	"crypto/modexp"
	"crypto/sha256"
	"encoding/binary"
)

const domain = "blindhat/v1/"

const noIndex = 0xffffffff

// RoundRef names one round of one deployment.
type RoundRef struct {
	ChainID string
	Realm   string
	Round   uint64
}

// Context is everything a proof is bound to. Step is how many changes the hat
// has had (the version an action builds on), and Redraws how many redraws the
// round has had.
type Context struct {
	ChainID string
	Realm   string
	Round   uint64
	Caller  string
	Step    uint32
	Redraws uint32
}

// Ref returns the round the context belongs to.
func (c Context) Ref() RoundRef {
	return RoundRef{ChainID: c.ChainID, Realm: c.Realm, Round: c.Round}
}

// transcript builds the bytes that are hashed: a domain tag, then each field
// prefixed by its length as a big-endian u32, as packages/crypto does.
type transcript struct {
	buf []byte
}

func newTranscript(kind string) *transcript {
	t := &transcript{}
	t.bytes([]byte(domain + kind))
	return t
}

func (t *transcript) bytes(b []byte) *transcript {
	var n [4]byte
	binary.BigEndian.PutUint32(n[:], uint32(len(b)))
	t.buf = append(t.buf, n[:]...)
	t.buf = append(t.buf, b...)
	return t
}

func (t *transcript) str(s string) *transcript { return t.bytes([]byte(s)) }

func (t *transcript) u32(v uint32) *transcript {
	var n [4]byte
	binary.BigEndian.PutUint32(n[:], v)
	return t.bytes(n[:])
}

func (t *transcript) u64(v uint64) *transcript {
	var n [8]byte
	binary.BigEndian.PutUint64(n[:], v)
	return t.bytes(n[:])
}

func (t *transcript) point(p Point) *transcript { return t.bytes(p[:]) }

func (t *transcript) ref(r RoundRef) *transcript {
	return t.str(r.ChainID).str(r.Realm).u64(r.Round)
}

func (t *transcript) ctx(c Context) *transcript {
	return t.ref(c.Ref()).str(c.Caller).u32(c.Step).u32(c.Redraws)
}

// HashToScalar widens two SHA-256 calls to 512 bits and reduces them mod r,
// so the scalar is uniform. Zero becomes 1, which never happens in practice.
func HashToScalar(msg []byte) Scalar {
	h0 := sha256.Sum256(append([]byte{0}, msg...))
	h1 := sha256.Sum256(append([]byte{1}, msg...))
	wide := make([]byte, 64)
	copy(wide, h0[:])
	copy(wide[32:], h1[:])
	var s Scalar
	copy(s[:], modexp.ModExp(wide, []byte{1}, groupOrder[:]))
	zero := true
	for _, b := range s {
		if b != 0 {
			zero = false
			break
		}
	}
	if zero {
		s[31] = 1
	}
	return s
}

// NamePoint is a member's name point M, which the realm builds itself.
func NamePoint(ref RoundRef, address string) Point {
	return Mul(Generator(), HashToScalar(newTranscript("name").ref(ref).str(address).buf))
}

// Card is one card: the encrypted name point (C1, C2) and its owner's tag.
type Card struct {
	C1  Point
	C2  Point
	Tag Point
}

// Hat is the tag base B, the sum of every member's lock Y, and the cards.
type Hat struct {
	Base    Point
	LockSum Point
	Cards   []Card
}

// HatHash is the hash the realm stores for a hat.
func HatHash(ref RoundRef, h Hat) [32]byte {
	t := newTranscript("hat").ref(ref).point(h.Base).point(h.LockSum).u32(uint32(len(h.Cards)))
	for _, c := range h.Cards {
		t.point(c.C1).point(c.C2).point(c.Tag)
	}
	return sha256.Sum256(t.buf)
}

// permFrom is a Fisher–Yates shuffle driven by SHA-256: perm[k] is the input
// position that lands at output position k.
func permFrom(seed []byte, n int) []int {
	p := make([]int, n)
	for i := range p {
		p[i] = i
	}
	for i := n - 1; i > 0; i-- {
		h := sha256.Sum256(newTranscript("perm").bytes(seed).u32(uint32(i)).buf)
		j := int(binary.BigEndian.Uint64(h[:8]) % uint64(i+1))
		p[i], p[j] = p[j], p[i]
	}
	return p
}

// mixPlan is a permutation, one re-encryption scalar per card, and the tag scale.
type mixPlan struct {
	perm []int
	rho  []Scalar
	s    Scalar
}

func planFrom(seed []byte, n int) mixPlan {
	rho := make([]Scalar, n)
	for k := range rho {
		rho[k] = HashToScalar(newTranscript("rho").bytes(seed).u32(uint32(k)).buf)
	}
	return mixPlan{perm: permFrom(seed, n), rho: rho, s: HashToScalar(newTranscript("scale").bytes(seed).buf)}
}
