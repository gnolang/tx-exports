// Package ethgroth16 (v2) verifies decentrio/tmp-circuits' Ethereum Groth16 proofs
// (committeekeys, step and the step fast variant, sync committee size 512: Sepolia
// and mainnet) with the
// crypto/bn254 natives. Each function accepts exactly what the circuit's Solidity
// verifier, exported by gnark, accepts in verifyProof(bytes proof, uint256[3] input):
// the 384-byte MarshalSolidity proof of a Solidity-target prover and three public
// inputs, each a 32-byte big-endian field element.
//
// Public inputs, as tmp-circuits' docs/circuits.md defines them:
//
//	committeekeys:   [KeysHash hi, KeysHash lo, Fingerprint]
//	step, stepfast:  [Fingerprint, signing root hi, signing root lo]
//
// The verifying keys in vk.gno come from one setup; see testdata/groth16/v2/README.md.
// The code is gno.land/p/g1k0mme0wv97cu6l9p9l9wn7l2czqq8sxu7mdyea/v2/spectre/ethgroth16's (committee size 4, devnet keys); only
// the keys and CommitteeSize differ, so the two setups never mix.
package ethgroth16

// CommitteeSize is the sync committee size of the circuits whose keys are in vk.gno.
const CommitteeSize = 512

// Verifier is this package as a value: gno.land/p/g1k0mme0wv97cu6l9p9l9wn7l2czqq8sxu7mdyea/v2/spectre/ethclient takes the
// verifier of one setup and committee size.
type Verifier struct{}

func (Verifier) CommitteeSize() uint64 { return CommitteeSize }

func (Verifier) VerifyCommitteeKeys(proof []byte, input [3][32]byte) error {
	return VerifyCommitteeKeys(proof, input)
}

func (Verifier) VerifyStep(proof []byte, input [3][32]byte) error { return VerifyStep(proof, input) }

// ProofSize is the byte length of a proof: A(64) | B(128) | C(64) |
// Pedersen commitment(64) | commitment proof of knowledge(64).
const ProofSize = 384

// VerifyCommitteeKeys verifies a committee-keys proof.
func VerifyCommitteeKeys(proof []byte, input [3][32]byte) error {
	return verify(committeeKeysVK, proof, input)
}

// VerifyStep verifies a step proof of the full step circuit.
func VerifyStep(proof []byte, input [3][32]byte) error {
	return verify(stepVK, proof, input)
}

// VerifyStepFast verifies a step proof of the fast variant (fewer absent members).
func VerifyStepFast(proof []byte, input [3][32]byte) error {
	return verify(stepFastVK, proof, input)
}
