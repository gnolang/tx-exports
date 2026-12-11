// Package facilities is Envydia's building system. It runs the nightly
// sync that corrects door and badge logs, so it has a real reason to write
// records. That makes it the perfect cover: a change written by facilities
// looks routine. The trail still shows who was behind it.
package facilities

import (
	"chain"
	"strings"

	"gno.land/r/g1mf806xf5u6r2adwa3zkzs2tum6dgat89y7k9x4/hq/records"
)

// MaxBatch caps how many records one SyncAll may write.
const MaxBatch = 40

// operator runs the game server. scripts/deploy rewrites this address to the
// deploy key's address; the tests use this fixed test address.
var operator = address("g1mf806xf5u6r2adwa3zkzs2tum6dgat89y7k9x4") // OPERATOR

var (
	syncs int
)

// Sync corrects one record. The game server (the operator) calls it for
// routine fixes; ARIA calls it when she wants a change to look routine.
func Sync(cur realm, caseID, key, value, note string) int {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	prev := cur.Previous()
	if !(prev.PkgPath() == "" && prev.Address() == operator) && prev.PkgPath() != sibling(cur.PkgPath(), "aria") &&
		prev.PkgPath() != sibling(cur.PkgPath(), "archive") {
		panic("facilities: sync refused for " + prev.String())
	}
	syncs++
	n := records.Set(cross(cur), caseID, key, value, note)
	chain.Emit("FacilitiesSync", "case", caseID, "key", key)
	return n
}

// SyncAll writes the night's records for a case in one transaction, one
// "key=value" per line. Operator wallet or the archive only: ARIA cannot batch her edits,
// each one she makes is its own trail entry. Returns the first entry's seq.
func SyncAll(cur realm, caseID, lines, note string) int {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	prev := cur.Previous()
	if !(prev.PkgPath() == "" && prev.Address() == operator) && prev.PkgPath() != sibling(cur.PkgPath(), "archive") {
		panic("facilities: batch sync is for the operator wallet and the archive only")
	}
	rows := strings.Split(strings.TrimSpace(lines), "\n")
	if len(rows) == 0 || rows[0] == "" || len(rows) > MaxBatch {
		panic("facilities: batch needs 1 to 40 lines")
	}
	first := 0
	for i, row := range rows {
		eq := strings.Index(row, "=")
		if eq <= 0 {
			panic("facilities: line " + itoa(i+1) + " is not key=value")
		}
		n := records.Set(cross(cur), caseID, row[:eq], row[eq+1:], note)
		if i == 0 {
			first = n
		}
		syncs++
	}
	chain.Emit("FacilitiesSyncAll", "case", caseID, "count", itoa(len(rows)))
	return first
}

// SetOperator hands the operator role to a new address.
func SetOperator(cur realm, next address) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	if cur.Previous().Address() != operator {
		panic("facilities: operator only")
	}
	operator = next
}

// Operator returns the current operator address.
func Operator() address { return operator }

// Render shows the building system's page in gnoweb.
func Render(path string) string {
	return "# Envydia Facilities\n\n" +
		"Nightly sync for doors, badges and vault logs.\n\n" +
		"Syncs run so far: " + itoa(syncs) + "\n\n" +
		"Facilities may be called by the operator for routine fixes, or by ARIA. " +
		"Check the records trail: when a change says *Writer: facilities*, look at *Behind*.\n"
}

// sibling returns the path of another realm in the same namespace.
func sibling(self, name string) string {
	for i := len(self) - 1; i >= 0; i-- {
		if self[i] == '/' {
			return self[:i+1] + name
		}
	}
	return name
}

func itoa(n int) string {
	if n == 0 {
		return "0"
	}
	s := ""
	for n > 0 {
		s = string(rune('0'+n%10)) + s
		n /= 10
	}
	return s
}
