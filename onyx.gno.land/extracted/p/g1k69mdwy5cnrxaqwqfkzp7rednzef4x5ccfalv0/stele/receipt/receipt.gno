// Package receipt is a certified Stele receipt as other realms read it.
//
// A pure package cannot read realm state, so the Stele realm returns these
// values from IsCertified, Content and ReceiptAt. A realm that cites a proof
// imports both:
//
//	import (
//		"gno.land/p/g1k69mdwy5cnrxaqwqfkzp7rednzef4x5ccfalv0/stele/receipt"
//		stele "gno.land/r/.../stele/v2"
//	)
//
//	r, ok := stele.Content(captureID)
//	if ok && r.Status == receipt.Deleted { ... }
package receipt

import (
	"encoding/base32"
	"strings"
)

// Status of the source when the witnesses checked it.
const (
	Available          uint8 = 1
	Deleted            uint8 = 2
	AccountUnavailable uint8 = 3
)

// Receipt is what a quorum of witnesses certified for one capture window.
type Receipt struct {
	CaptureID   uint64
	URL         string
	WindowStart int64 // Unix seconds
	Status      uint8
	NormVersion string
	TextHash    [32]byte // all zeros unless Status is Available
	Text        string   // the normalized text, empty when it is on IPFS only
	TextOnChain bool
	Witnesses   [][32]byte // public keys that signed, in bundle order
}

// StatusName is "available", "deleted" or "account unavailable".
func (r Receipt) StatusName() string {
	switch r.Status {
	case Available:
		return "available"
	case Deleted:
		return "deleted"
	case AccountUnavailable:
		return "account unavailable"
	}
	return "unknown"
}

// TextCID is the IPFS CIDv1 (raw, sha2-256) of the text, or "" when no text
// was certified.
func (r Receipt) TextCID() string {
	if r.Status != Available {
		return ""
	}
	raw := append([]byte{0x01, 0x55, 0x12, 0x20}, r.TextHash[:]...)
	return "b" + strings.ToLower(base32.StdEncoding.WithPadding(base32.NoPadding).EncodeToString(raw))
}
