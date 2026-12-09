// Package escrow2 is a Phase 0 spike for Noren (test T-19): a newer version
// that reads goals still held by the older escrow, which keeps settling them.
package escrow2

import "gno.land/r/nym-noren001/spike/escrow"

// OldStatus reports the state of page's goal in the previous version.
func OldStatus(page string) string {
	return escrow.Status(page)
}

// Render shows a page's goal as the previous version holds it.
func Render(path string) string {
	if path == "" {
		return "# escrow v2 (spike)"
	}
	return "v1 sees: " + escrow.Render(path)
}
