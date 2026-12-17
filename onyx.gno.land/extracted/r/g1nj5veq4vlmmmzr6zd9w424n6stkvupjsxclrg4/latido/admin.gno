package latido

import (
	"chain/runtime"
	"encoding/hex"
)

// SetOracleKey installs the raw Ed25519 public key. This checks encoding
// and size only. Signature verification is responsible for small-order keys.
func SetOracleKey(cur realm, keyHex string) {
	runtime.AssertOriginCall()
	requireAdmin(cur.Previous().Address())
	setOracleKey(keyHex)
}

func setOracleKey(keyHex string) {
	if len(keyHex) != 64 {
		panic("latido: expected 64 hex characters")
	}
	key, err := hex.DecodeString(keyHex)
	if err != nil {
		panic("latido: invalid public key hex")
	}
	oracleKey = key
}
