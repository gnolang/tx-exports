package commitments

import (
	"encoding/hex"
	"testing"
)

func TestCommitmentOpening(t *testing.T) {
	salt := [32]byte{1, 2, 3}
	payload := []byte("approve")
	digest, ok := Commit("voting/round-1/wallet", payload, salt)
	if !ok || !Verify(digest, "voting/round-1/wallet", payload, salt) {
		t.Fatal("valid opening was rejected")
	}
	if hex.EncodeToString(digest[:]) != "dbb61002c8d6be04bfcfe6fd778ee419d256e4d8959cdc7cb56755f3792893a4" {
		t.Fatal("commitment does not match the SHA-256 interoperability vector")
	}
	if Verify(digest, "voting/round-2/wallet", payload, salt) ||
		Verify(digest, "voting/round-1/wallet", []byte("reject"), salt) ||
		Verify(digest, "voting/round-1/wallet", payload, [32]byte{1}) ||
		Verify(Digest{}, "", payload, salt) {
		t.Fatal("incorrect domain, payload, or salt matched")
	}
}
