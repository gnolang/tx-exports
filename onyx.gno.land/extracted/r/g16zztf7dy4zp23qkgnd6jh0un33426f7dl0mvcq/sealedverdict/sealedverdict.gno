package sealedverdict

import (
	"crypto/sha256"
	"encoding/hex"
)

var lastInput string
var lastHash string

func StoreHash(cur realm, input string) string {
	sum := sha256.Sum256([]byte(input))
	lastInput = input
	lastHash = hex.EncodeToString(sum[:])
	return lastHash
}

func Render(path string) string {
	if lastHash == "" {
		return "# Sealed Verdict\n\nBelum ada hash tersimpan."
	}
	return "# Sealed Verdict\n\nInput: " + lastInput + "\n\nSHA-256: " + lastHash
}
