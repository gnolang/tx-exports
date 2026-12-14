package webauthn

import (
	"crypto/sha256"
	"encoding/base64"
	"errors"

	"gno.land/p/g1dz8e8jwywzx5q285pyu8kkx2yxfqfcckkun02y/p256"
)

// AssertionResult contains the verified WebAuthn metadata extracted from a valid assertion.
type AssertionResult struct {
	AuthData   AuthData
	ClientData ClientData
	R          []byte
	S          []byte
}

func prepareAndValidate(
	expectedRPIDHash [32]byte,
	expectedOrigin string,
	expectedChallenge []byte,
	requireUV bool,
	authDataRaw []byte,
	clientDataJSON string,
	sig []byte,
) (AssertionResult, [32]byte, error) {
	var zeroHash [32]byte
	if len(expectedChallenge) == 0 {
		return AssertionResult{}, zeroHash, errors.New("webauthn: empty expected challenge")
	}

	ad, err := ParseAuthData(authDataRaw)
	if err != nil {
		return AssertionResult{}, zeroHash, err
	}
	if ad.RPIDHash != expectedRPIDHash {
		return AssertionResult{}, zeroHash, errors.New("webauthn: rpIdHash mismatch")
	}
	if !ad.UP {
		return AssertionResult{}, zeroHash, errors.New("webauthn: user presence (UP) flag not set")
	}
	if requireUV && !ad.UV {
		return AssertionResult{}, zeroHash, errors.New("webauthn: user verification (UV) flag required")
	}

	cd, err := ParseClientData(clientDataJSON)
	if err != nil {
		return AssertionResult{}, zeroHash, err
	}
	if cd.Type != "webauthn.get" {
		return AssertionResult{}, zeroHash, errors.New("webauthn: clientData.type must be 'webauthn.get'")
	}
	if cd.Origin != expectedOrigin {
		return AssertionResult{}, zeroHash, errors.New("webauthn: clientData.origin mismatch")
	}
	if cd.CrossOrigin {
		return AssertionResult{}, zeroHash, errors.New("webauthn: cross-origin assertions rejected")
	}

	wantChallenge := base64.RawURLEncoding.EncodeToString(expectedChallenge)
	if cd.Challenge != wantChallenge {
		return AssertionResult{}, zeroHash, errors.New("webauthn: clientData.challenge mismatch")
	}

	r, s, err := ParseSignature(sig)
	if err != nil {
		return AssertionResult{}, zeroHash, err
	}

	// W3C WebAuthn signing hash: SHA-256(authenticatorData || SHA-256(clientDataJSON))
	clientDataHash := sha256.Sum256([]byte(clientDataJSON))
	signed := make([]byte, len(authDataRaw)+32)
	copy(signed, authDataRaw)
	copy(signed[len(authDataRaw):], clientDataHash[:])
	msgHash := sha256.Sum256(signed)

	return AssertionResult{
		AuthData:   ad,
		ClientData: cd,
		R:          r,
		S:          s,
	}, msgHash, nil
}

// VerifyAssertion verifies a W3C WebAuthn ES256 (NIST P-256) assertion using stateless
// Joint wNAF and enforces canonical low-S (s <= n/2) to prevent signature malleability.
func VerifyAssertion(
	pubX, pubY []byte,
	expectedRPIDHash [32]byte,
	expectedOrigin string,
	expectedChallenge []byte,
	requireUV bool,
	authData []byte,
	clientDataJSON string,
	sig []byte,
) (AssertionResult, error) {
	res, msgHash, err := prepareAndValidate(
		expectedRPIDHash, expectedOrigin, expectedChallenge, requireUV,
		authData, clientDataJSON, sig,
	)
	if err != nil {
		return AssertionResult{}, err
	}
	if !p256.VerifyLowS(pubX, pubY, msgHash[:], res.R, res.S) {
		return AssertionResult{}, errors.New("webauthn: invalid P-256 signature (or non-canonical high-S)")
	}
	return res, nil
}

// VerifyAssertionComb verifies a W3C WebAuthn ES256 assertion using a precomputed
// p256.CombTable (~441M gas on GnoVM v1.8.1) and enforces canonical low-S.
func VerifyAssertionComb(
	table *p256.CombTable,
	expectedRPIDHash [32]byte,
	expectedOrigin string,
	expectedChallenge []byte,
	requireUV bool,
	authData []byte,
	clientDataJSON string,
	sig []byte,
) (AssertionResult, error) {
	res, msgHash, err := prepareAndValidate(
		expectedRPIDHash, expectedOrigin, expectedChallenge, requireUV,
		authData, clientDataJSON, sig,
	)
	if err != nil {
		return AssertionResult{}, err
	}
	if !p256.VerifyCombLowS(table, msgHash[:], res.R, res.S) {
		return AssertionResult{}, errors.New("webauthn: invalid P-256 signature (or non-canonical high-S)")
	}
	return res, nil
}
