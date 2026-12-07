package linkkey

import (
	"crypto/ed25519"
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/p/nym-pigeon999/rc0/coo/fault/v0"
)

const (
	// PublicKeyLength is the number of hex chars of an ed25519 public key.
	PublicKeyLength = 64
	// SignatureLength is the number of hex chars of an ed25519 signature.
	SignatureLength = 128
)

// claimMessagePrefix versions the claim message format.
const claimMessagePrefix = "coo:claim:v1|"

// Error details of malformed keys and signatures.
const (
	malformedPublicKey = "public key must be 64 hex chars"
	malformedSignature = "signature must be 128 hex chars"
)

// IsLowerHex reports whether text is made of lowercase hex digits only.
// The empty string is lowercase hex.
func IsLowerHex(text string) bool {
	for index := 0; index < len(text); index++ {
		character := text[index]
		if (character < '0' || character > '9') && (character < 'a' || character > 'f') {
			return false
		}
	}

	return true
}

// NormalizePublicKey trims and lowercases a link public key
// and checks that it is PublicKeyLength hex chars.
func NormalizePublicKey(text string) (string, error) {
	publicKey := strings.ToLower(strings.TrimSpace(text))
	if len(publicKey) != PublicKeyLength {
		return "", fault.InvalidArgument(malformedPublicKey)
	}

	if !IsLowerHex(publicKey) {
		return "", fault.InvalidArgument("public key is not hex")
	}

	return publicKey, nil
}

// ClaimMessage is the exact byte string a link key signs to claim a gift.
// Binding the chain, realm, campaign, recipient and keeper
// means a signature cannot be replayed elsewhere,
// and neither the keeper nor anyone watching the mempool can redirect the gift.
//
//	coo:claim:v1|<chainId>|<realmPath>|<campaignId>|<recipient>|<keeper>
func ClaimMessage(chainID, realmPath string, campaignID uint64, recipient, keeper address) string {
	return claimMessagePrefix + chainID + "|" + realmPath + "|" +
		strconv.FormatUint(campaignID, 10) + "|" + recipient.String() + "|" + keeper.String()
}

// VerifyClaim checks the link key's signature over message.
// signature is SignatureLength hex chars; spaces around it and uppercase digits are accepted.
// publicKey must be normalized (NormalizePublicKey).
//
// hex.DecodeString accepts both letter cases,
// so the signature is lowercased first and the public key must equal its lowercase form.
func VerifyClaim(publicKey, message, signature string) error {
	signature = strings.ToLower(strings.TrimSpace(signature))
	if len(signature) != SignatureLength {
		return fault.InvalidArgument(malformedSignature)
	}

	signatureBytes, err := hex.DecodeString(signature)
	if err != nil {
		return fault.InvalidArgument(malformedSignature)
	}

	if len(publicKey) != PublicKeyLength || strings.ToLower(publicKey) != publicKey {
		return fault.InvalidArgument(malformedPublicKey)
	}

	publicKeyBytes, err := hex.DecodeString(publicKey)
	if err != nil {
		return fault.InvalidArgument(malformedPublicKey)
	}

	if !ed25519.Verify(publicKeyBytes, []byte(message), signatureBytes) {
		return fault.BadSignature("signature does not match the link key")
	}

	return nil
}
