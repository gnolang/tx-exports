package speakeasy

import "crypto/bn254"

// fieldModulus is r, the BN254 scalar field modulus. Every public input
// must be below it: G1Mul reduces scalars mod r, so x and x+r would pass the
// same proof, and a nullifier accepted in both forms is a double spend.
const fieldModulus = "\x30\x64\x4e\x72\xe1\x31\xa0\x29\xb8\x50\x45\xb6\x81\x81\x58\x5d" +
	"\x28\x33\xe8\x48\x79\xb9\x70\x91\x43\xe1\xf5\x93\xf0\x00\x00\x01"

// verifyingKey is a Groth16 key in EIP-197 byte layout. Its fields are
// string constants (see vk.gno), so loading a key touches no stored object.
type verifyingKey struct {
	alphaBeta string // α (G1, 64) | β (G2, 128)
	gamma     string // γ (G2, 128)
	delta     string // δ (G2, 128)
	ic        string // K₀..Kₙ (G1, 64 each); one per public input plus K₀
}

// proofSize is -A (64) | B (128) | C (64). The prover negates A.
const proofSize = 256

// isFieldElement reports whether b is a canonical 32-byte scalar (< r).
func isFieldElement(b []byte) bool {
	if len(b) != 32 {
		return false
	}
	for i := 0; i < 32; i++ {
		if b[i] != fieldModulus[i] {
			return b[i] < fieldModulus[i]
		}
	}
	return false
}

// verify checks e(-A,B)·e(α,β)·e(L,γ)·e(C,δ) == 1 with L = K₀ + Σ xᵢKᵢ.
// It never panics on bad input; it returns false.
func verify(vk verifyingKey, proof []byte, inputs [][]byte) bool {
	if len(proof) != proofSize || (len(inputs)+1)*64 != len(vk.ic) {
		return false
	}
	acc := []byte(vk.ic[:64])
	buf := make([]byte, bn254.G1MulInputSize)
	sum := make([]byte, bn254.G1AddInputSize)
	for i, x := range inputs {
		if !isFieldElement(x) {
			return false
		}
		copy(buf, vk.ic[(i+1)*64:(i+2)*64])
		copy(buf[64:], x)
		p := bn254.G1Mul(buf)
		if p == nil {
			return false
		}
		copy(sum, acc)
		copy(sum[64:], p)
		if acc = bn254.G1Add(sum); acc == nil {
			return false
		}
	}
	in := make([]byte, 0, 4*bn254.PairingChunkSize)
	in = append(in, proof[:192]...) // -A | B
	in = append(in, vk.alphaBeta...)
	in = append(in, acc...)
	in = append(in, vk.gamma...)
	in = append(in, proof[192:]...) // C
	in = append(in, vk.delta...)
	out := bn254.PairingCheck(in)
	return len(out) == 32 && out[31] == 1 && isZero(out[:31])
}

func isZero(b []byte) bool {
	for _, c := range b {
		if c != 0 {
			return false
		}
	}
	return true
}

// u64Field encodes v as a 32-byte big-endian scalar.
func u64Field(v uint64) []byte {
	out := make([]byte, 32)
	for i := 31; i >= 24; i-- {
		out[i] = byte(v)
		v >>= 8
	}
	return out
}
