package attest

const attestationSize = 32 + 64

// VerifyQuorum checks every supplied public key and signature against one digest.
// The realm supplies the threshold, committee size and membership check.
// Reject invalid extras even after reaching k, as the public verifier does.
func VerifyQuorum(digest [32]byte, attestations []byte, k, n int, isActive func([32]byte) bool) bool {
	count := len(attestations) / attestationSize
	if k < 1 || count < k || count > n || len(attestations)%attestationSize != 0 || isActive == nil {
		return false
	}

	seen := make(map[[32]byte]bool)
	for len(attestations) > 0 {
		var key [32]byte
		var signature [64]byte
		copy(key[:], attestations[:32])
		if seen[key] || !isActive(key) {
			return false
		}
		seen[key] = true
		copy(signature[:], attestations[32:attestationSize])
		if !Verify(key, digest, signature) {
			return false
		}
		attestations = attestations[attestationSize:]
	}
	return true
}
