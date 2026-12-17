package ethgroth16

import (
	"bytes"
	"crypto/bn254"
	"crypto/keccak256"
	"crypto/modexp"
	"encoding/hex"
	"errors"
)

var (
	ErrProofLength       = errors.New("ethgroth16: invalid proof length")
	ErrInputNotInField   = errors.New("ethgroth16: public input not in field")
	ErrCommitmentInvalid = errors.New("ethgroth16: invalid commitment")
	ErrProofInvalid      = errors.New("ethgroth16: invalid proof")
)

// rModulus is the BN254 scalar field modulus, big-endian.
var rModulus = mustHex("30644e72e131a029b85045b68181585d2833e84879b9709143e1f593f0000001")

var oneBE = []byte{1}

// verifyingKey holds a gnark Groth16 verifying key with one Pedersen commitment
// in EIP-196/197 encodings: G1 points x|y, G2 points x_imag|x_real|y_imag|y_real.
type verifyingKey struct {
	alpha, betaNeg, gammaNeg, deltaNeg []byte
	pedersenG, pedersenGSigmaNeg       []byte
	// ic is CONSTANT then PUB_0..PUB_3; PUB_3 multiplies the commitment hash.
	ic [][]byte
}

func newVerifyingKey(alpha, betaNeg, gammaNeg, deltaNeg, pedersenG, pedersenGSigmaNeg string, ic ...string) *verifyingKey {
	vk := &verifyingKey{
		alpha:             mustHex(alpha),
		betaNeg:           mustHex(betaNeg),
		gammaNeg:          mustHex(gammaNeg),
		deltaNeg:          mustHex(deltaNeg),
		pedersenG:         mustHex(pedersenG),
		pedersenGSigmaNeg: mustHex(pedersenGSigmaNeg),
	}
	for _, p := range ic {
		vk.ic = append(vk.ic, mustHex(p))
	}
	if len(vk.ic) != 5 {
		panic("ethgroth16: verifying key must have 5 IC points")
	}
	return vk
}

// verify mirrors gnark's exported Solidity verifyProof for one commitment that
// commits to no public input.
func verify(vk *verifyingKey, proof []byte, input [3][32]byte) error {
	if len(proof) != ProofSize {
		return ErrProofLength
	}
	commitment := proof[256:320]
	pok := proof[320:384]

	// Commitment public value: keccak256(commitment) mod R, as the Solidity
	// target of gnark computes it (the default prover hashes differently).
	digest := keccak256.Sum256(commitment)
	commitmentHash := modexp.ModExp(digest[:], oneBE, rModulus)
	if len(commitmentHash) != 32 {
		return ErrCommitmentInvalid
	}

	// e(commitment, -sigma*G) * e(PoK, G) == 1
	if !pairingIsOne(commitment, vk.pedersenGSigmaNeg, pok, vk.pedersenG) {
		return ErrCommitmentInvalid
	}

	// L = CONSTANT + commitment + sum(input_i * PUB_i) + commitmentHash * PUB_3
	acc := g1Add(vk.ic[0], commitment)
	if acc == nil {
		return ErrCommitmentInvalid
	}
	scalars := [4][]byte{input[0][:], input[1][:], input[2][:], commitmentHash}
	for i, s := range scalars {
		if bytes.Compare(s, rModulus) >= 0 {
			return ErrInputNotInField
		}
		term := bn254.G1Mul(concat(vk.ic[i+1], s))
		if term == nil {
			return ErrProofInvalid
		}
		if acc = g1Add(acc, term); acc == nil {
			return ErrProofInvalid
		}
	}

	// e(A, B) * e(C, -delta) * e(alpha, -beta) * e(L, -gamma) == 1
	if !pairingIsOne(proof[0:192], proof[192:256], vk.deltaNeg, vk.alpha, vk.betaNeg, acc, vk.gammaNeg) {
		return ErrProofInvalid
	}
	return nil
}

func g1Add(p, q []byte) []byte {
	return bn254.G1Add(concat(p, q))
}

// pairingIsOne is true iff the pairing check of the concatenated chunks succeeds;
// malformed input (nil output) fails.
func pairingIsOne(parts ...[]byte) bool {
	out := bn254.PairingCheck(concat(parts...))
	if len(out) != bn254.PairingOutputSize {
		return false
	}
	for i := 0; i < 31; i++ {
		if out[i] != 0 {
			return false
		}
	}
	return out[31] == 1
}

func concat(parts ...[]byte) []byte {
	var out []byte
	for _, p := range parts {
		out = append(out, p...)
	}
	return out
}

func mustHex(s string) []byte {
	b, err := hex.DecodeString(s)
	if err != nil {
		panic("ethgroth16: invalid hex constant: " + err.Error())
	}
	return b
}
