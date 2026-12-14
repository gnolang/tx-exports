// Package ethgroth16 verifies decentrio/tmp-circuits' Ethereum Groth16 proofs
// (committeekeys, step and the step fast variant, sync committee size 4) with the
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
// The verifying keys in vk.gno come from one setup; see testdata/groth16/README.md.
package ethgroth16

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
