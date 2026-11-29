// Package semaphore verifies Semaphore v4 proofs on gno.land.
//
// A proof says: "I know the secret of one identity commitment in the group whose Merkle root is
// Root, and this is my nullifier for Scope", without saying which commitment. The nullifier is
// fixed per identity and scope, so a realm that records nullifiers stops the same member from
// acting twice in one scope (a poll, a round), while the member stays anonymous.
//
// Proofs come from the standard Semaphore tooling (@semaphore-protocol/core); this package checks
// them with the trusted-setup keys of the Semaphore v4 ceremony and the native BN254 pairing.
package semaphore

import (
	"crypto/bn254"
	"crypto/keccak256"
	"encoding/hex"
	"errors"
	"strings"
)

// Proof is a Semaphore proof. All values are 32 bytes, big-endian. Message and Scope are the raw
// values the prover chose; Verify hashes them the way Semaphore does.
type Proof struct {
	Depth     int // tree depth the proof was made for, 1 to 32
	Root      []byte
	Nullifier []byte
	Message   []byte
	Scope     []byte
	Points    [8][]byte // packed Groth16 proof, as @semaphore-protocol/core returns it
}

var (
	ErrDepth   = errors.New("semaphore: tree depth must be 1 to 32")
	ErrInput   = errors.New("semaphore: a value is not 32 bytes or out of range")
	ErrInvalid = errors.New("semaphore: invalid proof")
)

var (
	q = mustHex("30644e72e131a029b85045b68181585d97816a916871ca8d3c208c16d87cfd47") // base field
	r = mustHex("30644e72e131a029b85045b68181585d2833e84879b9709143e1f593f0000001") // scalar field
)

func mustHex(s string) []byte {
	b, err := hex.DecodeString(s)
	if err != nil {
		panic(err)
	}
	return b
}

func below(a, m []byte) bool {
	if len(a) != 32 {
		return false
	}
	for i := 0; i < 32; i++ {
		if a[i] != m[i] {
			return a[i] < m[i]
		}
	}
	return false
}

// HashToField is Semaphore's hash for a message or scope: keccak256 of the 32-byte value, shifted
// right by 8 bits so it fits the scalar field.
func HashToField(x []byte) []byte {
	h := keccak256.Sum256(x)
	out := make([]byte, 32)
	copy(out[1:], h[:31])
	return out
}

// negate returns the G1 point (x, q - y).
func negate(x, y []byte) []byte {
	out := append(append([]byte{}, x...), make([]byte, 32)...)
	zero := true
	for _, c := range y {
		zero = zero && c == 0
	}
	if zero {
		return out
	}
	borrow := 0
	for i := 31; i >= 0; i-- {
		d := int(q[i]) - int(y[i]) - borrow
		borrow = 0
		if d < 0 {
			d += 256
			borrow = 1
		}
		out[32+i] = byte(d)
	}
	return out
}

// Verify checks p and returns nil if it is valid. It does not check that the root belongs to a
// group or that the nullifier is new: that is the caller's state.
func Verify(p Proof) error {
	if p.Depth < 1 || p.Depth > 32 {
		return ErrDepth
	}
	if len(p.Message) != 32 || len(p.Scope) != 32 {
		return ErrInput
	}
	pub := [4][]byte{p.Root, p.Nullifier, HashToField(p.Message), HashToField(p.Scope)}
	for _, s := range pub {
		if !below(s, r) {
			return ErrInput
		}
	}
	for _, c := range p.Points {
		if !below(c, q) {
			return ErrInput
		}
	}
	// vk_x = IC0 + sum(pub_i * IC_(i+1))
	keys := ic[p.Depth-1]
	vkx := mustHex(keys[0])
	for i := 0; i < 4; i++ {
		term := bn254.G1Mul(append(mustHex(keys[i+1]), pub[i]...))
		if len(term) == 0 { // the natives return no bytes on invalid input
			return ErrInvalid
		}
		if vkx = bn254.G1Add(append(vkx, term...)); len(vkx) == 0 {
			return ErrInvalid
		}
	}
	// e(-A, B) * e(alpha, beta) * e(vk_x, gamma) * e(C, delta) == 1
	in := make([]byte, 0, 4*bn254.PairingChunkSize)
	in = append(in, negate(p.Points[0], p.Points[1])...)
	for i := 2; i < 6; i++ {
		in = append(in, p.Points[i]...)
	}
	in = append(in, mustHex(alpha1)...)
	in = append(in, mustHex(beta2)...)
	in = append(in, vkx...)
	in = append(in, mustHex(gamma2)...)
	in = append(in, p.Points[6]...)
	in = append(in, p.Points[7]...)
	in = append(in, mustHex(delta2[p.Depth-1])...)
	out := bn254.PairingCheck(in)
	if len(out) != 32 || out[31] != 1 {
		return ErrInvalid
	}
	return nil
}

// Decode32 parses a 32-byte value written as 64 hex digits (an optional 0x is allowed).
func Decode32(s string) ([]byte, error) {
	b, err := hex.DecodeString(strings.TrimPrefix(s, "0x"))
	if err != nil || len(b) != 32 {
		return nil, ErrInput
	}
	return b, nil
}

// ParsePoints parses the eight packed proof points written as comma-separated Decode32 values.
func ParsePoints(s string) ([8][]byte, error) {
	var pts [8][]byte
	parts := strings.Split(s, ",")
	if len(parts) != 8 {
		return pts, ErrInput
	}
	for i, part := range parts {
		b, err := Decode32(strings.TrimSpace(part))
		if err != nil {
			return pts, err
		}
		pts[i] = b
	}
	return pts, nil
}
