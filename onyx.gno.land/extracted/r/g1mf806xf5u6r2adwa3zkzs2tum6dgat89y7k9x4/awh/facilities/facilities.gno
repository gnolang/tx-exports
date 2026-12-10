// Package facilities is Envydia's building system. It runs the nightly
// sync that corrects door and badge logs, so it has a real reason to write
// records. That makes it the perfect cover: a change written by facilities
// looks routine. The trail still shows who was behind it.
package facilities

import (
	"chain"

	"gno.land/r/g1mf806xf5u6r2adwa3zkzs2tum6dgat89y7k9x4/awh/records"
)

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
	if !(prev.PkgPath() == "" && prev.Address() == operator) && prev.PkgPath() != sibling(cur.PkgPath(), "aria") {
		panic("facilities: sync refused for " + prev.String())
	}
	syncs++
	n := records.Set(cross(cur), caseID, key, value, note)
	chain.Emit("FacilitiesSync", "case", caseID, "key", key)
	return n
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
