package linkkey

import (
	"crypto/sha256"
	"encoding/hex"
	"strconv"
)

const (
	// CommitLength is the number of hex chars of a seal commitment (16 bytes).
	CommitLength = 32
	// SealLength is the number of hex chars of a sealed-mode seal:
	// the commitment plus 16 hex chars of the amount encrypted for the link holder
	// (not interpreted on chain).
	SealLength = CommitLength + 16
	// SaltLength is the number of hex chars of the salt that opens a seal.
	SaltLength = CommitLength
)

// sealMessagePrefix versions the seal commitment format.
const sealMessagePrefix = "coo:seal:v1|"

// SealCommit is the commitment stored for a sealed-mode link: the first 16 bytes, hex, of
//
//	sha256("coo:seal:v1|<campaignId>|<publicKey>|<amount>|<salt>")
//
// The salt (SaltLength hex chars) is derived from the link secret,
// so only the link holder and the creator can open it.
func SealCommit(campaignID uint64, publicKey string, amount int64, salt string) string {
	digest := sha256.Sum256([]byte(sealMessagePrefix + strconv.FormatUint(campaignID, 10) + "|" +
		publicKey + "|" + strconv.FormatInt(amount, 10) + "|" + salt))

	return hex.EncodeToString(digest[:CommitLength/2])
}

// OpensSeal reports whether amount and salt open seal, the stored SealLength hex char seal of a link.
func OpensSeal(seal string, campaignID uint64, publicKey string, amount int64, salt string) bool {
	if len(seal) != SealLength || len(salt) != SaltLength || !IsLowerHex(salt) {
		return false
	}

	return SealCommit(campaignID, publicKey, amount, salt) == seal[:CommitLength]
}
