package probestd

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
)

var ErrEmpty = errors.New("empty")

func Hash(s string) (string, error) {
	if s == "" {
		return "", ErrEmpty
	}
	h := sha256.Sum256([]byte(s))
	return hex.EncodeToString(h[:]), nil
}
