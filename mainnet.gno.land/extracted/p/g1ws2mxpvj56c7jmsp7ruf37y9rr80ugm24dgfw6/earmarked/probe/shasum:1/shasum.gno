package shasum

import (
	"crypto/sha256"
	"encoding/hex"
)

func Probe() string {
	h := sha256.Sum256([]byte("x"))
	return hex.EncodeToString(h[:])
}
