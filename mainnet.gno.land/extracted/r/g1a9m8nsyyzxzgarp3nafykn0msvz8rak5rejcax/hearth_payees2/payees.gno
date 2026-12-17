// Package hearth_payees2 is the payee registry, version 2 (adds Rename and a
// List function so an app can read one owner's payees).
//
// Package hearth_payees is the payee registry. A depositor proposes a payee;
// the payee must accept before the vault will pay them. This stops anyone
// being paid (or spammed) without consent, and pins the exact address.
package hearth_payees2

import (
	"chain"
)

// Entry is one owner->payee relationship.
type Entry struct {
	Owner    address
	Payee    address
	Label    string
	Accepted bool
	Declined bool
	Removed  bool
}

var entries = map[string]*Entry{}
var keys []string

func key(owner, payee address) string { return owner.String() + "/" + payee.String() }

// Propose lets the caller (the depositor) add a payee, pending acceptance.
func Propose(cur realm, payee address, label string) {
	owner := cur.Previous().Address()
	if !payee.IsValid() {
		panic("invalid payee address")
	}
	k := key(owner, payee)
	if _, ok := entries[k]; !ok {
		keys = append(keys, k)
	}
	entries[k] = &Entry{Owner: owner, Payee: payee, Label: label}
	chain.Emit("PayeeProposed", "owner", owner.String(), "payee", payee.String())
}

// Accept lets the caller (the payee) agree to be paid by owner.
func Accept(cur realm, owner address) {
	payee := cur.Previous().Address()
	e, ok := entries[key(owner, payee)]
	if !ok {
		panic("no such proposal")
	}
	e.Accepted, e.Declined = true, false
	chain.Emit("PayeeAccepted", "owner", owner.String(), "payee", payee.String())
}

// Decline lets the caller (the payee) refuse to be paid by owner.
func Decline(cur realm, owner address) {
	payee := cur.Previous().Address()
	e, ok := entries[key(owner, payee)]
	if !ok {
		panic("no such proposal")
	}
	e.Accepted, e.Declined = false, true
	chain.Emit("PayeeDeclined", "owner", owner.String(), "payee", payee.String())
}

// Remove lets the caller (the depositor) drop a payee.
func Remove(cur realm, payee address) {
	owner := cur.Previous().Address()
	k := key(owner, payee)
	e, ok := entries[k]
	if !ok {
		panic("no such payee")
	}
	e.Accepted = false
	e.Declined = true
	e.Removed = true
	chain.Emit("PayeeRemoved", "owner", owner.String(), "payee", payee.String())
}

// Rename changes only the label the depositor sees. The address is unchanged.
func Rename(cur realm, payee address, label string) {
	owner := cur.Previous().Address()
	e, ok := entries[key(owner, payee)]
	if !ok || e.Removed {
		panic("no such payee")
	}
	e.Label = label
	chain.Emit("PayeeRenamed", "owner", owner.String(), "payee", payee.String())
}

// List returns one owner's payees: "payee|label|status" records separated by
// ";". Status is pending, accepted or declined. Removed payees are left out.
func List(owner string) string {
	out := ""
	for _, k := range keys {
		e := entries[k]
		if e.Owner.String() != owner || e.Removed {
			continue
		}
		status := "pending"
		if e.Accepted {
			status = "accepted"
		} else if e.Declined {
			status = "declined"
		}
		if out != "" {
			out += ";"
		}
		out += e.Payee.String() + "|" + clean(e.Label) + "|" + status
	}
	return out
}

func clean(s string) string {
	out := ""
	for _, r := range s {
		if r == ';' || r == '|' || r == '\n' {
			r = ' '
		}
		out += string(r)
	}
	return out
}

// IsAccepted reports whether payee has agreed to be paid by owner.
func IsAccepted(owner, payee address) bool {
	e, ok := entries[key(owner, payee)]
	return ok && e.Accepted
}

// Render lists every relationship.
func Render(path string) string {
	out := "# Hearth payees\n\nA payee must accept before it can be paid.\n\n"
	if len(keys) == 0 {
		return out + "No payees yet.\n"
	}
	for _, k := range keys {
		e := entries[k]
		status := "pending"
		if e.Accepted {
			status = "accepted"
		} else if e.Declined {
			status = "declined"
		}
		out += "- " + e.Owner.String() + " -> " + e.Payee.String() + " (" + e.Label + "): " + status + "\n"
	}
	return out
}
