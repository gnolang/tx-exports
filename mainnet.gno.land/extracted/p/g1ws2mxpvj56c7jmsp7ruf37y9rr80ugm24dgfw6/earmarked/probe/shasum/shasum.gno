package shasum

import (\n\t"crypto/sha256"\n\t"encoding/hex"\n)

func Probe() string {
	h := sha256.Sum256([]byte("x")); return hex.EncodeToString(h[:])
}
