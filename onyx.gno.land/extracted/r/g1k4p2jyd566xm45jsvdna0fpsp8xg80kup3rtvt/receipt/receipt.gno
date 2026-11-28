// Package receipt is the append-only audit log for Treasury Steward.
//
// Every treasury movement — agent execution, timelocked proposal,
// owner withdrawal — is recorded here with its on-chain timestamp,
// block height, amount, destination and the agent's stated reason.
// Only the vault realm may write; anyone may read. Entries are
// capped (oldest dropped) so storage stays bounded.
package receipt

import (
	"strconv"
	"strings"
	"time"

	"chain/runtime"
)

// Identity. Production value; tests override the var (same package)
// to impersonate the vault.
var vaultPkgPath = "gno.land/r/g1k4p2jyd566xm45jsvdna0fpsp8xg80kup3rtvt/vault"

const maxEntries = 200

// Receipt is one audited treasury movement. Values only — getters
// return copies, never pointers to stored state.
type Receipt struct {
	ID      int
	Time    int64 // unix seconds
	Height  int64 // block height
	Action  string
	Amount  int64 // ugnot
	Dest    address
	Reason  string
}

var entries []Receipt
var nextID int = 1

// Record appends one entry. Only the vault realm may call it.
func Record(cur realm, action string, amount int64, dest address, reason string) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	if cur.Previous().PkgPath() != vaultPkgPath {
		panic("only the vault may record receipts")
	}
	entries = append(entries, Receipt{
		ID:     nextID,
		Time:   time.Now().Unix(),
		Height: runtime.ChainHeight(),
		Action: action,
		Amount: amount,
		Dest:   dest,
		Reason: reason,
	})
	nextID++
	if len(entries) > maxEntries {
		entries = entries[len(entries)-maxEntries:]
	}
}

// Count returns the number of stored entries.
func Count() int {
	return len(entries)
}

// Get returns a copy of one entry by id.
func Get(id int) (Receipt, bool) {
	for _, e := range entries {
		if e.ID == id {
			return e, true
		}
	}
	return Receipt{}, false
}

// Recent returns up to n newest entries, newest first. Values, not
// pointers.
func Recent(n int) []Receipt {
	if n <= 0 {
		return nil
	}
	if n > len(entries) {
		n = len(entries)
	}
	out := make([]Receipt, n)
	copy(out, entries[len(entries)-n:])
	for i, j := 0, n-1; i < j; i, j = i+1, j-1 {
		out[i], out[j] = out[j], out[i]
	}
	return out
}

// Render shows the audit dashboard: the newest entries in a table.
// Free-form text (action, reason) is escaped so a crafted reason
// cannot inject markdown.
func Render(path string) string {
	out := "# Treasury Steward — Receipts\n\n"
	out += "Total entries: " + strconv.Itoa(len(entries)) + "\n\n"
	if len(entries) == 0 {
		return out + "No treasury movements recorded yet.\n"
	}
	out += "| id | time | height | action | amount (ugnot) | destination | reason |\n"
	out += "|---|---|---|---|---|---|---|\n"
	for _, e := range Recent(20) {
		out += "| " + strconv.Itoa(e.ID) +
			" | " + strconv.FormatInt(e.Time, 10) +
			" | " + strconv.FormatInt(e.Height, 10) +
			" | " + escapeInline(e.Action) +
			" | " + strconv.FormatInt(e.Amount, 10) +
			" | " + escapeInline(string(e.Dest)) +
			" | " + escapeInline(e.Reason) + " |\n"
	}
	return out
}

// escapeInline escapes markdown-special characters in free-form text
// before it is written into Render output, so a crafted reason cannot
// inject markdown (broken tables, links, headings). Minimal local
// escaper: backslash first, then pipe/brackets/backtick, newlines
// become spaces.
func escapeInline(s string) string {
	s = strings.ReplaceAll(s, "\\", "\\\\")
	s = strings.ReplaceAll(s, "|", "\\|")
	s = strings.ReplaceAll(s, "[", "\\[")
	s = strings.ReplaceAll(s, "]", "\\]")
	s = strings.ReplaceAll(s, "`", "\\`")
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.ReplaceAll(s, "\r", " ")
	return s
}
