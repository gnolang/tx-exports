// Render is the gnoweb page for the board: every finding, with its severity
// and lifecycle status, plus the counts.
package gnosec2

import (
	"strconv"
)

func Render(path string) string {
	out := "# GnoSec — Audit-Finding Board\n\n"
	out += "Public findings against Gno realms. Post a finding, watch its lifecycle on-chain: open → acknowledged → fixed (or dismissed). No coin custody — this board is a record, not an escrow.\n\n"
	out += "Total findings: " + strconv.Itoa(len(findings)) + "\n\n"
	out += "## By severity\n\n"
	for _, sev := range []string{"Critical", "High", "Medium", "Low", "Info"} {
		out += "- " + sev + ": " + strconv.Itoa(CountBySeverity(sev)) + "\n"
	}
	out += "\n## By status\n\n"
	for _, st := range []string{"open", "acknowledged", "fixed", "dismissed"} {
		out += "- " + st + ": " + strconv.Itoa(CountByStatus(st)) + "\n"
	}
	out += "\n## Findings\n\n"
	if len(findings) == 0 {
		out += "_No findings yet. Be the first to post one — use the Actions tab._\n"
		return out
	}
	for _, f := range findings {
		out += "### #" + strconv.Itoa(f.ID) + " [" + f.Severity + "] " + f.Title + "\n\n"
		out += "- Realm: `" + f.Realm + "`\n"
		out += "- Status: " + f.Status + "\n"
		out += "- Reporter: `" + f.Reporter.String() + "`\n"
		out += "- " + f.Description + "\n\n"
	}
	return out
}
