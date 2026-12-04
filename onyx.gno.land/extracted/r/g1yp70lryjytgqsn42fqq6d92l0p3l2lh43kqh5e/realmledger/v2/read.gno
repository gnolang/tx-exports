package realmledger

// The functions below let other realms and tools consume the ledger. They are
// read-only, take and return plain values, and never hand out pointers into the
// registry. Unknown project IDs abort, so check them against Count first.

// Count returns the number of registered projects. Valid IDs are 1 to Count.
func Count() int {
	return len(projects)
}

// Find returns the ID of the project the publisher registered under name, or 0.
func Find(publisher address, name string) int {
	for i, p := range projects {
		if p.owner == publisher && p.name == name {
			return i + 1
		}
	}
	return 0
}

// Latest returns the version and realm path of the project's newest notice, or
// two empty strings when it has none.
func Latest(id int) (version, realmPath string) {
	p := lookup(id)
	if len(p.notices) == 0 {
		return "", ""
	}
	n := p.notices[len(p.notices)-1]
	return n.version, n.path
}

// Status reports whether the project is retired and, if its publisher named
// one, the ID of its successor (0 otherwise). The successor is a publisher's
// claim, not a verified fact.
func Status(id int) (retired bool, successor int) {
	p := lookup(id)
	return p.retired, p.replacement
}
