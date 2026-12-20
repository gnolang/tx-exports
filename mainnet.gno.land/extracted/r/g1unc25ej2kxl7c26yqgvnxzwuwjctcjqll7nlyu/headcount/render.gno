package headcount

import (
	"strconv"
	"strings"
)

// self is this realm's own path, taken once at deploy time so the page
// can show the import line and link to the board. It is a string, not a
// stored realm value.
var self string

func init(cur realm) {
	self = cur.PkgPath()
}

// Render is deliberately plain. This realm holds the counts and cannot
// be changed after deployment, so its code is kept small. The charts
// live in the board realm next to it, which only reads.
//
//	""               what Headcount is and how to add it
//	"r/alice/dice"   the numbers of one realm
func Render(path string) string {
	board := strings.TrimPrefix(self, "gno.land") + "/board"
	route := strings.Trim(path, "/")
	if route == "" {
		return "# Headcount\n\n" +
			"**How many real people use a realm, counted on chain.**\n\n" +
			"[Open the board](" + board + ") to see every counted realm with charts. " +
			"This page belongs to the realm that does the counting.\n\n" +
			"Realms counted so far: " + strconv.Itoa(realms) + ".\n\n" +
			"## Add it to a realm\n\n" +
			"```go\nimport \"" + self + "\"\n\nfunc Play(cur realm) {\n\theadcount.Hit(cross(cur))\n\t// your code\n}\n```\n\n" +
			"The realm is named by the VM and the person is the wallet that signed the transaction. " +
			"Neither is an argument, so neither can be invented. " +
			"There is no owner, no admin function, and no coins are held.\n"
	}

	if !strings.HasPrefix(route, "gno.land/") {
		route = "gno.land/" + route
	}
	// Only a path that is in the directory is ever printed, so the text
	// below never carries anything a visitor typed.
	m := getMeter(route)
	if m == nil {
		return "# Not counted\n\nNo realm with that path has called `headcount.Hit` yet.\n"
	}
	now := today()
	n := func(v int64) string { return strconv.FormatInt(v, 10) }
	return "# " + strings.TrimPrefix(m.path, "gno.land/") + "\n\n" +
		"| Number | Value |\n|---|---:|\n" +
		"| People | " + n(m.users) + " |\n" +
		"| Came back on another day | " + n(m.returning) + " |\n" +
		"| Active in the last 30 days | " + n(m.activeBetween(now-29, now)) + " |\n" +
		"| Here today | " + n(m.day(now).active) + " |\n" +
		"| Calls | " + n(m.calls) + " |\n\n" +
		"[See the charts](" + board + ":" + strings.TrimPrefix(m.path, "gno.land/") + ")\n"
}
