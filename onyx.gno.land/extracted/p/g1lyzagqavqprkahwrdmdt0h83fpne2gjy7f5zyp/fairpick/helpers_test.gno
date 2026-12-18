package fairpick

import (
	"crypto/sha256"
	"strconv"
)

func sha256Sum(s string) [32]byte { return sha256.Sum256([]byte(s)) }
func itoa(i int) string           { return strconv.Itoa(i) }
