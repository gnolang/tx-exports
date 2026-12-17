package gage

import (
	"crypto/sha256"
	"encoding/hex"
	"strconv"
)

// CommitHash is the value a challenger commits before revealing an input.
//
// It is the hex SHA-256 of the four fields, each prefixed with its byte
// length so that no two different tuples share an encoding:
//
//	"gage/v1" | len(input):input | len(salt):salt | len(addr):addr | claimID
//
// Binding the challenger's address means a hash copied from someone else's
// commit is useless: it will not match when the copier reveals.
func CommitHash(input, salt string, challenger address, claimID uint64) string {
	addr := string(challenger)
	pre := "gage/v1|" +
		strconv.Itoa(len(input)) + ":" + input + "|" +
		strconv.Itoa(len(salt)) + ":" + salt + "|" +
		strconv.Itoa(len(addr)) + ":" + addr + "|" +
		strconv.FormatUint(claimID, 10)
	sum := sha256.Sum256([]byte(pre))
	return hex.EncodeToString(sum[:])
}

// ValidHash reports whether h looks like a CommitHash (64 lowercase hex).
func ValidHash(h string) bool {
	if len(h) != 64 {
		return false
	}
	for i := 0; i < len(h); i++ {
		c := h[i]
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}

// MinSaltLen is the shortest salt the registry accepts at reveal.
const MinSaltLen = 16
