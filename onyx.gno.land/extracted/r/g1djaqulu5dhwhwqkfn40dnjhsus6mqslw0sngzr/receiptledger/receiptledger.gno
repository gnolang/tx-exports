// Package receiptledger is Receipt Ledger: an on-chain registry for
// hashes of off-chain due-diligence reports.
//
// A report stays off-chain. Its canonical bytes are hashed with
// SHA-256 by the companion tool in ../tools, and only the digest,
// a title, the subject, a 0-100 risk score and an optional link are
// anchored here. Anyone can later recompute the hash of a shared
// report and check it against this realm: a match proves the report
// is byte-for-byte the one that was anchored, at the recorded block
// height, by the recorded address. Changing any figure changes the
// hash and fails verification.
//
// Rules enforced on-chain:
//   - a hash is 64 lowercase/uppercase hex characters, stored lowercase
//   - first anchor wins: a hash can never be re-anchored or overwritten
//   - only the registrant can revoke, and revocation is a visible
//     tombstone (the record stays, marked revoked, with a reason)
//   - anyone except the registrant can endorse a live receipt, once
//   - the realm holds no coins and makes no external calls
package receiptledger

import (
	"strconv"
	"strings"

	"chain"
	"chain/runtime"
)

type receipt struct {
	Hash         string
	Title        string
	Subject      string
	URI          string
	Risk         int
	Registrant   address
	Height       int64
	Revoked      bool
	RevokeReason string
	Endorsements int
	endorsers    map[address]bool
}

var (
	receipts map[string]*receipt
	order    []string
)

func init() {
	receipts = make(map[string]*receipt)
}

// Anchor registers a report hash. It returns the normalised hash.
// It panics on an invalid hash, title, subject, risk score or URI,
// and on a hash that has already been anchored by anyone.
func Anchor(cur realm, hash, title, subject string, risk int, uri string) string {
	caller := cur.Previous().Address()
	h := normaliseHash(hash)
	title = strings.TrimSpace(title)
	subject = strings.TrimSpace(subject)
	uri = strings.TrimSpace(uri)
	if title == "" || len(title) > 120 {
		panic("receiptledger: title must be 1-120 characters")
	}
	if subject == "" || len(subject) > 80 {
		panic("receiptledger: subject must be 1-80 characters")
	}
	if risk < 0 || risk > 100 {
		panic("receiptledger: risk must be between 0 and 100")
	}
	if uri != "" {
		if len(uri) > 200 || strings.Contains(uri, " ") ||
			!(strings.HasPrefix(uri, "https://") || strings.HasPrefix(uri, "ipfs://")) {
			panic("receiptledger: uri must be empty or an https:// or ipfs:// link")
		}
	}
	if _, exists := receipts[h]; exists {
		panic("receiptledger: hash already anchored")
	}
	r := &receipt{
		Hash:       h,
		Title:      title,
		Subject:    subject,
		URI:        uri,
		Risk:       risk,
		Registrant: caller,
		Height:     runtime.ChainHeight(),
		endorsers:  make(map[address]bool),
	}
	receipts[h] = r
	order = append(order, h)
	chain.Emit("Anchored",
		"hash", h,
		"registrant", caller.String(),
		"risk", strconv.Itoa(risk),
		"height", strconv.FormatInt(r.Height, 10))
	return h
}

// Verify reports whether hash is anchored and not revoked. This is
// the check a reader runs after recomputing a report's SHA-256.
func Verify(hash string) bool {
	r, ok := receipts[strings.ToLower(strings.TrimSpace(hash))]
	return ok && !r.Revoked
}

// Exists reports whether hash has ever been anchored, revoked or not.
func Exists(hash string) bool {
	_, ok := receipts[strings.ToLower(strings.TrimSpace(hash))]
	return ok
}

// Count returns the number of anchored receipts, revoked included.
func Count() int {
	return len(order)
}

// HashAt returns the hash anchored at position i (0-based), for
// enumeration by indexers and UIs. It panics out of range.
func HashAt(i int) string {
	if i < 0 || i >= len(order) {
		panic("receiptledger: index out of range")
	}
	return order[i]
}

// Get returns the stored fields for a hash. found is false when the
// hash was never anchored; the other values are then zero values.
func Get(hash string) (found bool, title, subject, uri string, risk int, registrant string, height int64, revoked bool, endorsements int) {
	r, ok := receipts[strings.ToLower(strings.TrimSpace(hash))]
	if !ok {
		return false, "", "", "", 0, "", 0, false, 0
	}
	return true, r.Title, r.Subject, r.URI, r.Risk, r.Registrant.String(), r.Height, r.Revoked, r.Endorsements
}

// Endorse records the caller's endorsement of a live receipt and
// returns the new endorsement count. The registrant cannot endorse
// their own receipt, and each address can endorse at most once.
func Endorse(cur realm, hash string) int {
	caller := cur.Previous().Address()
	r := mustReceipt(hash)
	if r.Revoked {
		panic("receiptledger: cannot endorse a revoked receipt")
	}
	if caller == r.Registrant {
		panic("receiptledger: registrant cannot endorse their own receipt")
	}
	if r.endorsers[caller] {
		panic("receiptledger: already endorsed by this address")
	}
	r.endorsers[caller] = true
	r.Endorsements++
	chain.Emit("Endorsed", "hash", r.Hash, "by", caller.String(),
		"endorsements", strconv.Itoa(r.Endorsements))
	return r.Endorsements
}

// Revoke marks a receipt revoked. Only the registrant can revoke,
// only once, and the record remains visible as a tombstone so a
// revoked report cannot quietly disappear from history.
func Revoke(cur realm, hash, reason string) {
	caller := cur.Previous().Address()
	r := mustReceipt(hash)
	if caller != r.Registrant {
		panic("receiptledger: only the registrant can revoke")
	}
	if r.Revoked {
		panic("receiptledger: receipt already revoked")
	}
	reason = strings.TrimSpace(reason)
	if reason == "" || len(reason) > 200 {
		panic("receiptledger: revoke reason must be 1-200 characters")
	}
	r.Revoked = true
	r.RevokeReason = reason
	chain.Emit("Revoked", "hash", r.Hash, "by", caller.String())
}

// RiskBand labels a 0-100 risk score. It is a display helper only;
// the score itself is whatever the report author anchored.
func RiskBand(risk int) string {
	switch {
	case risk < 0 || risk > 100:
		return "invalid"
	case risk < 25:
		return "low"
	case risk < 50:
		return "moderate"
	case risk < 75:
		return "elevated"
	default:
		return "high"
	}
}

func mustReceipt(hash string) *receipt {
	r, ok := receipts[strings.ToLower(strings.TrimSpace(hash))]
	if !ok {
		panic("receiptledger: unknown hash")
	}
	return r
}

func normaliseHash(hash string) string {
	h := strings.ToLower(strings.TrimSpace(hash))
	if len(h) != 64 {
		panic("receiptledger: hash must be 64 hex characters (SHA-256)")
	}
	for _, c := range h {
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			panic("receiptledger: hash must be 64 hex characters (SHA-256)")
		}
	}
	if h == strings.Repeat("0", 64) {
		panic("receiptledger: hash must not be all zeros")
	}
	return h
}

// escape makes user-supplied text safe to place in rendered
// markdown: newlines are flattened and markdown-active characters
// are backslash-escaped.
func escape(s string) string {
	s = strings.ReplaceAll(s, "\r", " ")
	s = strings.ReplaceAll(s, "\n", " ")
	var b strings.Builder
	for _, c := range s {
		switch c {
		case '\\', '`', '*', '_', '[', ']', '(', ')', '#', '<', '>', '|', '~':
			b.WriteByte('\\')
		}
		b.WriteRune(c)
	}
	return b.String()
}

func statusLine(r *receipt) string {
	if r.Revoked {
		return "revoked: " + escape(r.RevokeReason)
	}
	return "live"
}

// Render is the realm's public page on gnoweb.
//   - "" lists the most recent receipts
//   - "receipt/<hash>" shows one receipt in full
//   - "how" explains how to anchor and verify a report
func Render(path string) string {
	if path == "how" {
		return "# How Receipt Ledger works\n\n" +
			"1. Write the report off-chain. Every figure comes from a supplied payload; missing fields stay empty, never estimated.\n" +
			"2. Hash its canonical JSON with SHA-256 (see `tools/report_hash.py` in the repository).\n" +
			"3. Call `Anchor(hash, title, subject, risk, uri)`. First anchor wins; the record cannot be overwritten.\n" +
			"4. Anyone can recompute the hash of a shared report and call `Verify(hash)`. A match proves the report is unchanged since it was anchored.\n" +
			"5. Other readers can `Endorse(hash)` once each. Only the registrant can `Revoke(hash, reason)`, and the revoked record stays visible.\n\n" +
			"This is a provenance tool, not financial advice. The realm holds no coins.\n"
	}
	if strings.HasPrefix(path, "receipt/") {
		hash := strings.TrimPrefix(path, "receipt/")
		r, ok := receipts[strings.ToLower(strings.TrimSpace(hash))]
		if !ok {
			return "# Receipt Ledger\n\nNo receipt anchored for that hash.\n"
		}
		out := "# " + escape(r.Title) + "\n\n"
		out += "- Subject: " + escape(r.Subject) + "\n"
		out += "- SHA-256: `" + r.Hash + "`\n"
		out += "- Risk score: " + strconv.Itoa(r.Risk) + "/100 (" + RiskBand(r.Risk) + ")\n"
		out += "- Registrant: `" + r.Registrant.String() + "`\n"
		out += "- Anchored at block height: " + strconv.FormatInt(r.Height, 10) + "\n"
		out += "- Endorsements: " + strconv.Itoa(r.Endorsements) + "\n"
		out += "- Status: " + statusLine(r) + "\n"
		if r.URI != "" {
			out += "- Report link: " + escape(r.URI) + "\n"
		}
		return out
	}
	out := "# Receipt Ledger\n\n" +
		"Anchored hashes of off-chain due-diligence reports. " +
		"Recompute a report's SHA-256 and call `Verify(hash)` to check it is unchanged.\n\n" +
		"Receipts anchored: " + strconv.Itoa(len(order)) + "\n\n"
	if len(order) == 0 {
		return out + "No receipts yet. See the `how` page to anchor the first one.\n"
	}
	out += "| Subject | Risk | Status | Endorsements | Hash |\n|---|---|---|---|---|\n"
	start := 0
	if len(order) > 20 {
		start = len(order) - 20
	}
	for i := len(order) - 1; i >= start; i-- {
		r := receipts[order[i]]
		out += "| " + escape(r.Subject) + " | " + strconv.Itoa(r.Risk) +
			" (" + RiskBand(r.Risk) + ") | " + statusLine(r) + " | " +
			strconv.Itoa(r.Endorsements) + " | `" + r.Hash[:16] + "...` |\n"
	}
	return out
}
