package dropkit

import (
	"strconv"
	"time"
)

// Receipt is the public, tamper-evident record of a drop at the moment it
// landed on-chain. Its Fingerprint can be quoted in an article ("receipt
// 4f1c...") and anyone can recompute it from the fields shown on the page.
type Receipt struct {
	DropID      int
	Desk        string
	ContentHash string // sha256 of the encrypted file, hex
	Link        string // where the encrypted file lives
	Commitment  string // payout-bound secret commitment, hex
	Height      int64
	Time        time.Time
}

// Canonical is the exact string that gets hashed into the fingerprint.
func (r Receipt) Canonical() string {
	return "sealeddrop-receipt/v1|" + strconv.Itoa(r.DropID) + "|" + r.Desk + "|" +
		r.ContentHash + "|" + r.Link + "|" + r.Commitment + "|" +
		strconv.FormatInt(r.Height, 10) + "|" + r.Time.UTC().Format(time.RFC3339)
}

// Fingerprint is hex(sha256(Canonical())).
func (r Receipt) Fingerprint() string {
	return HashHex(r.Canonical())
}

// Markdown renders the receipt as a block for gnoweb.
func (r Receipt) Markdown() string {
	return "```\n" +
		"SEALED DROP RECEIPT\n" +
		"drop        #" + strconv.Itoa(r.DropID) + "\n" +
		"desk        " + r.Desk + "\n" +
		"content     sha256:" + r.ContentHash + "\n" +
		"link        " + r.Link + "\n" +
		"commitment  " + r.Commitment + "\n" +
		"block       " + strconv.FormatInt(r.Height, 10) + "\n" +
		"time        " + r.Time.UTC().Format(time.RFC3339) + "\n" +
		"fingerprint " + r.Fingerprint() + "\n" +
		"```\n"
}
