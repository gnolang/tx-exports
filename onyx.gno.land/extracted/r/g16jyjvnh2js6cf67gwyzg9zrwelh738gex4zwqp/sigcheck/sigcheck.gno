package sigcheck

import (
	"crypto/ed25519"
	"encoding/hex"
)

// Spike 3: can a realm verify an ed25519 signature on-chain?
// Takes hex-encoded public key, message and signature.

func Check(pubHex string, msg string, sigHex string) bool {
	pub, err := hex.DecodeString(pubHex)
	if err != nil || len(pub) != ed25519.PublicKeySize {
		return false
	}
	sig, err := hex.DecodeString(sigHex)
	if err != nil {
		return false
	}
	return ed25519.Verify(pub, []byte(msg), sig)
}
