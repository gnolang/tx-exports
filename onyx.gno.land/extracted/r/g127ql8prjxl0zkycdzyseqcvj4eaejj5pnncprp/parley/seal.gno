package parley

import (
	"chain/runtime"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
)

func itoa(n int64) string  { return strconv.FormatInt(n, 10) }
func utoa(n uint64) string { return strconv.FormatUint(n, 10) }
func isHex(s string) bool {
	if len(s)%2 != 0 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}

// contextOf hashes text with SHA-256 and sets the first byte to zero, so the
// number is always small enough to be a public input of a proof.
func contextOf(text string) string {
	sum := sha256.Sum256([]byte(text))
	sum[0] = 0
	return hex.EncodeToString(sum[:])
}

// handOverContext is the value a filler's hand-over proof must be bound to.
// It is made from the text
//
//	parley:handover:v1:<chain id>:<this realm's path>:<request id>:<filler address>
//
// It ties a proof to one filler on one request in this realm on this chain,
// so a locked copy taken from someone else, or from another request, is
// refused.
func handOverContext(requestID uint64, filler address) string {
	return contextOf("parley:handover:v1:" + runtime.ChainID() + ":" + selfPath + ":" + utoa(requestID) + ":" + filler.String())
}

// closeContext is the value a closing proof must be bound to. It is made
// from the text
//
//	parley:close:v2:<chain id>:<this realm's path>:<request id>
//
// It ties a proof to one request in this realm on this chain.
func closeContext(requestID uint64) string {
	return contextOf("parley:close:v2:" + runtime.ChainID() + ":" + selfPath + ":" + utoa(requestID))
}
