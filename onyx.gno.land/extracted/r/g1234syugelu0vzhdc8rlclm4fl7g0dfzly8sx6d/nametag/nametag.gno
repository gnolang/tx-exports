// Package nametag stores one display name per account.
// Only the signing account can set or clear its own name. Stool reads Of
// when it draws a table, so a name set here shows up there.
package nametag

import (
	"chain"

	"gno.land/p/g1234syugelu0vzhdc8rlclm4fl7g0dfzly8sx6d/stoolrules"
)

const errDirect = "direct calls only"
const errNoName = "no name to clear"

type record struct {
	addr address
	name string
}

var records []record

// Set stores a display name for the caller, replacing any name already stored.
func Set(cur realm, name string) {
	caller := mustUser(cur)
	if err := applySet(caller, name); err != "" {
		panic(err)
	}
	chain.Emit("NameSet", "addr", caller.String(), "name", name)
}

// Clear removes the caller's display name.
func Clear(cur realm) {
	caller := mustUser(cur)
	if err := applyClear(caller); err != "" {
		panic(err)
	}
	chain.Emit("NameCleared", "addr", caller.String())
}

// Of returns the display name for addr, or an empty string when none is set.
func Of(addr address) string {
	for _, rec := range records {
		if rec.addr == addr {
			return rec.name
		}
	}
	return ""
}

func applySet(caller address, name string) string {
	if msg := stoolrules.ValidateName(name); msg != "" {
		return msg
	}
	for i := range records {
		if records[i].addr == caller {
			records[i].name = name
			return ""
		}
	}
	records = append(records, record{addr: caller, name: name})
	return ""
}

func applyClear(caller address) string {
	for i := range records {
		if records[i].addr == caller {
			records = append(records[:i], records[i+1:]...)
			return ""
		}
	}
	return errNoName
}

func mustUser(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic(errDirect)
	}
	return prev.Address()
}
