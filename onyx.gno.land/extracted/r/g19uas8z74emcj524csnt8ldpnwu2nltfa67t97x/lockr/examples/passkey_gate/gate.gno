// Package passkey_gate is a minimal 45-line reference example showing how any
// Gno.land realm can gate state transitions with TouchID / Windows Hello Passkeys
// by importing Lockr's pure-Gno p256 and webauthn libraries.
package passkey_gate

import (
	"crypto/sha256"
	"encoding/hex"
	"strconv"

	"gno.land/p/g19uas8z74emcj524csnt8ldpnwu2nltfa67t97x/lockr/v1/p256"
	"gno.land/p/g19uas8z74emcj524csnt8ldpnwu2nltfa67t97x/lockr/v1/webauthn"
)

var (
	ownerComb *p256.CombTable
	ownerRPID = "lockr.gno.land"
	ownerOrig = "https://lockr.gno.land"
	counter   uint64
	lastNote  string
)

// RegisterOwner stores a NIST P-256 Passkey (33-byte compressed or 65-byte uncompressed)
// and precomputes its 4-chunk CombTable once for fast 64-doubling verification.
func RegisterOwner(cur realm, pubKeyHex string) {
	raw, err := hex.DecodeString(pubKeyHex)
	if err != nil {
		panic("invalid hex pubkey")
	}
	pk, ok := p256.ParsePubKey(raw)
	if !ok {
		panic("invalid NIST P-256 public key")
	}
	comb, ok := p256.BuildCombTable(pk.X, pk.Y)
	if !ok {
		panic("failed to build CombTable")
	}
	ownerComb = comb
}

// PostSignedNote executes a state update authorized purely by a hardware Passkey assertion.
func PostSignedNote(cur realm, note, authDataHex, clientDataJSON, sigHex string) {
	if ownerComb == nil {
		panic("owner not registered")
	}
	ch := sha256.Sum256([]byte("gate:v1:" + strconv.FormatUint(counter, 10) + ":" + note))
	ad, err := hex.DecodeString(authDataHex)
	if err != nil {
		panic("invalid authenticatorData hex")
	}
	sig, err := hex.DecodeString(sigHex)
	if err != nil {
		panic("invalid signature hex")
	}
	_, err = webauthn.VerifyP256Assertion(nil, nil, ownerComb, webauthn.Assertion{
		AuthenticatorData: ad,
		ClientDataJSON:    []byte(clientDataJSON),
		Signature:         sig,
	}, webauthn.VerifyOptions{
		ExpectedRPID:      ownerRPID,
		ExpectedOrigin:    ownerOrig,
		ExpectedChallenge: ch[:],
		RequireUV:         true,
	})
	if err != nil {
		panic("passkey auth failed: " + err.Error())
	}
	counter++
	lastNote = note
}

func Render(_ string) string {
	return "# Passkey Gate Example\n\nCounter: " + strconv.FormatUint(counter, 10) + "\nLast Note: " + lastNote + "\n"
}
