// Package groth16 provides a universal BN254 Groth16 zero-knowledge proof
// verifier built natively on GnoVM's EIP-196/197 crypto/bn254 bindings.
//
// Supports BOTH:
//   - Standard 4-pairing Groth16 (Circom / snarkjs, uncommitted gnark) — 256-byte proofs
//   - BSB22 Pedersen-committed Groth16 (modern Consensys gnark with lookup tables
//     such as std/hash/sha2, std/math/uints, std/rangecheck) — 384-byte proofs
//
// Security note: crypto/bn254.G1Mul internally reduces scalars mod R.
// This package explicitly enforces strict canonical range (0 <= input < R)
// on every caller-supplied public input to prevent proof malleability and
// nullifier replay attacks.
package groth16

import (
	"crypto/bn254"
	"crypto/sha256"

	"gno.land/p/g1m70cfdara82m4thk20n5gwmdf7rea6j0902ehg/latent/field"
)

const (
	G1Size             = 64
	G2Size             = 128
	ProofSize          = G1Size + G2Size + G1Size           // 256 bytes: A(64) | B(128) | C(64)
	CommittedProofSize = ProofSize + G1Size + G1Size        // 384 bytes: A | B | C | Commitment | CommitmentPok
)

// G1Point is a 64-byte big-endian affine point (x | y) on BN254 G1.
type G1Point [G1Size]byte

// G2Point is a 128-byte big-endian affine point on BN254 G2 in EIP-197
// imaginary-first coordinate order: (x_imag | x_real | y_imag | y_real).
type G2Point [G2Size]byte

// VerifyingKey holds a Groth16 verifying key with pre-negated G2 elements
// (-Beta, -Gamma, -Delta) so verification runs a single 4-pairing check:
//
//	e(A, B) * e(vkX, -Gamma) * e(C, -Delta) * e(Alpha, -Beta) == 1
//
// When HasCommitment is true (gnark BSB22 extension), IC has length
// len(publicInputs)+2 (the final entry corresponds to the commitment challenge
// wire), and PedersenG / PedersenGRootSigmaNeg verify the commitment PoK.
type VerifyingKey struct {
	Alpha                  G1Point
	BetaNeg                G2Point
	GammaNeg               G2Point
	DeltaNeg               G2Point
	IC                     []G1Point
	HasCommitment          bool
	PedersenG              G2Point
	PedersenGRootSigmaNeg  G2Point
	CommittedPublicIndices []int // 1-based gnark public witness indices hashed with commitment
}

// Proof holds a BN254 Groth16 proof (256B standard, or 384B with BSB22 commitment).
type Proof struct {
	A             G1Point
	B             G2Point
	C             G1Point
	HasCommitment bool
	Commitment    G1Point
	CommitmentPok G1Point
}

// ParseProof decodes either a 256-byte standard proof (A|B|C) or a 384-byte
// BSB22-committed proof (A|B|C|Commitment|CommitmentPok).
func ParseProof(raw []byte) (Proof, bool) {
	if len(raw) != ProofSize && len(raw) != CommittedProofSize {
		return Proof{}, false
	}
	var p Proof
	copy(p.A[:], raw[0:64])
	copy(p.B[:], raw[64:192])
	copy(p.C[:], raw[192:256])
	if len(raw) == CommittedProofSize {
		p.HasCommitment = true
		copy(p.Commitment[:], raw[256:320])
		copy(p.CommitmentPok[:], raw[320:384])
	}
	return p, true
}

// Verify checks a BN254 Groth16 proof against vk and publicInputs.
func Verify(vk *VerifyingKey, proof Proof, publicInputs [][32]byte) bool {
	if vk == nil {
		return false
	}
	expectedIC := len(publicInputs) + 1
	if vk.HasCommitment {
		if !proof.HasCommitment {
			return false
		}
		expectedIC++
	} else if proof.HasCommitment {
		return false
	}
	if len(vk.IC) != expectedIC {
		return false
	}

	// 1. Validate every caller-supplied public input is strictly < R.
	for i := 0; i < len(publicInputs); i++ {
		if !field.IsCanonicalBytes(publicInputs[i][:]) {
			return false
		}
	}

	// 2. If BSB22 commitment is active, verify Pedersen proof-of-knowledge:
	//    e(Commitment, PedersenGRootSigmaNeg) * e(CommitmentPok, PedersenG) == 1
	if vk.HasCommitment {
		pokInput := make([]byte, 0, 2*bn254.PairingChunkSize)
		pokInput = append(pokInput, proof.Commitment[:]...)
		pokInput = append(pokInput, vk.PedersenGRootSigmaNeg[:]...)
		pokInput = append(pokInput, proof.CommitmentPok[:]...)
		pokInput = append(pokInput, vk.PedersenG[:]...)
		if !pairingEqualsOne(pokInput) {
			return false
		}
	}

	// 3. Compute vkX = IC[0] + sum(publicInputs[i] * IC[i+1]).
	vkX := make([]byte, G1Size)
	copy(vkX, vk.IC[0][:])

	var mulBuf [bn254.G1MulInputSize]byte
	var addBuf [bn254.G1AddInputSize]byte

	for i := 0; i < len(publicInputs); i++ {
		inp := publicInputs[i]
		if isAllZero32(inp) {
			continue
		}
		copy(mulBuf[0:64], vk.IC[i+1][:])
		copy(mulBuf[64:96], inp[:])
		term := bn254.G1Mul(mulBuf[:])
		if len(term) != G1Size {
			return false
		}
		copy(addBuf[0:64], vkX)
		copy(addBuf[64:128], term)
		sum := bn254.G1Add(addBuf[:])
		if len(sum) != G1Size {
			return false
		}
		vkX = sum
	}

	// 4. Fold BSB22 commitment challenge wire + commitment point into vkX.
	if vk.HasCommitment {
		preimage := make([]byte, 0, G1Size+len(vk.CommittedPublicIndices)*32)
		preimage = append(preimage, proof.Commitment[:]...)
		for _, pubIdx := range vk.CommittedPublicIndices {
			if pubIdx < 1 || pubIdx > len(publicInputs) {
				return false
			}
			preimage = append(preimage, publicInputs[pubIdx-1][:]...)
		}
		commitHash := sha256.Sum256(preimage)

		// bn254.G1Mul reduces commitHash modulo R, matching gnark's fr.Element.SetBytes.
		copy(mulBuf[0:64], vk.IC[len(publicInputs)+1][:])
		copy(mulBuf[64:96], commitHash[:])
		commitTerm := bn254.G1Mul(mulBuf[:])
		if len(commitTerm) != G1Size {
			return false
		}
		copy(addBuf[0:64], vkX)
		copy(addBuf[64:128], commitTerm)
		vkX = bn254.G1Add(addBuf[:])
		if len(vkX) != G1Size {
			return false
		}

		// vkX += proof.Commitment
		copy(addBuf[0:64], vkX)
		copy(addBuf[64:128], proof.Commitment[:])
		vkX = bn254.G1Add(addBuf[:])
		if len(vkX) != G1Size {
			return false
		}
	}

	// 5. Final 4-pairing Groth16 check:
	//    e(A, B) * e(vkX, -Gamma) * e(C, -Delta) * e(Alpha, -Beta) == 1.
	pairInput := make([]byte, 0, 4*bn254.PairingChunkSize)
	pairInput = append(pairInput, proof.A[:]...)
	pairInput = append(pairInput, proof.B[:]...)
	pairInput = append(pairInput, vkX...)
	pairInput = append(pairInput, vk.GammaNeg[:]...)
	pairInput = append(pairInput, proof.C[:]...)
	pairInput = append(pairInput, vk.DeltaNeg[:]...)
	pairInput = append(pairInput, vk.Alpha[:]...)
	pairInput = append(pairInput, vk.BetaNeg[:]...)

	return pairingEqualsOne(pairInput)
}

func pairingEqualsOne(pairInput []byte) bool {
	res := bn254.PairingCheck(pairInput)
	if len(res) != bn254.PairingOutputSize {
		return false
	}
	for i := 0; i < 31; i++ {
		if res[i] != 0 {
			return false
		}
	}
	return res[31] == 1
}

func isAllZero32(b [32]byte) bool {
	var acc byte
	for i := 0; i < 32; i++ {
		acc |= b[i]
	}
	return acc == 0
}
