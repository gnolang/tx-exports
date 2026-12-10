package tone

import (
	"crypto/sha256"
	"encoding/hex"
)

func H(w string) string {
	h := sha256.Sum256([]byte(w))
	return hex.EncodeToString(h[:])
}

func Render(p string) string { return H("a") }
