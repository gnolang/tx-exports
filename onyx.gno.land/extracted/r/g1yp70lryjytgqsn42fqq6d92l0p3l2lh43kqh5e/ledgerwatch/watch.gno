package ledgerwatch

import (
	"strconv"

	ledger "gno.land/r/g1yp70lryjytgqsn42fqq6d92l0p3l2lh43kqh5e/realmledger/v2"
)

// Render shows what Realm Ledger currently says about one project. The path is
// a project ID and defaults to 1. It only reads from the ledger, and it checks
// the ID against Count first so an unknown ID shows a message instead of
// aborting.
func Render(path string) string {
	id := 1
	if path != "" {
		n, err := strconv.Atoi(path)
		if err != nil {
			return "Use a project ID between 1 and " + strconv.Itoa(ledger.Count()) + "."
		}
		id = n
	}
	if id < 1 || id > ledger.Count() {
		return "The ledger has no project " + strconv.Itoa(id) + " (it holds " + strconv.Itoa(ledger.Count()) + ")."
	}
	out := "# Ledger watch\n\n### Project " + strconv.Itoa(id) + "\n\n"
	out += latest(id)
	retired, successor := ledger.Status(id)
	if retired {
		out += "\n**Retired by its publisher.**"
		if successor != 0 {
			out += " Stated successor, project " + strconv.Itoa(successor) + ":\n\n" + latest(successor)
		}
		out += "\n"
	}
	return out + "\nThese are the publisher's claims; the ledger does not verify them.\n"
}

func latest(id int) string {
	version, realmPath := ledger.Latest(id)
	if realmPath == "" {
		return "No notices yet.\n"
	}
	return "Latest notice: `" + version + "` at `" + realmPath + "`\n"
}
