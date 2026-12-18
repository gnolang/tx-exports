// Package members is a public member list. Each address has at most one
// profile, names are unique, and only the owner of a profile can change it.
package members

import (
	"chain"
	"chain/runtime"
	"strconv"

	"gno.land/p/nt/avl/v0"
)

const (
	MinName = 3
	MaxName = 24
)

type member struct {
	address address
	name    string
	seq     int   // join order, used for listing
	joined  int64 // block height
}

var (
	byAddress avl.Tree // address -> *member
	byName    avl.Tree // name -> address
	order     avl.Tree // padded seq -> *member
	nextSeq   = 1
	self      string // path of this realm, so links keep working in copies
)

func init(cur realm) {
	self = cur.PkgPath()
}

// Join adds the caller to the list with a name: 3 to 24 lowercase letters,
// digits, dashes or underscores, starting with a letter.
func Join(cur realm, name string) {
	caller := cur.Previous().Address()
	if byAddress.Has(caller.String()) {
		panic("this address is already a member")
	}
	checkName(name)
	m := &member{address: caller, name: name, seq: nextSeq, joined: runtime.ChainHeight()}
	nextSeq++
	byAddress.Set(caller.String(), m)
	byName.Set(name, caller)
	order.Set(key(m.seq), m)
	chain.Emit("Joined", "address", caller.String(), "name", name)
}

// Rename changes the caller's name.
func Rename(cur realm, name string) {
	caller := cur.Previous().Address()
	m := mine(caller)
	if name == m.name {
		panic("that is already your name")
	}
	checkName(name)
	byName.Remove(m.name)
	m.name = name
	byName.Set(name, caller)
	chain.Emit("Renamed", "address", caller.String(), "name", name)
}

// Leave removes the caller from the list. The name becomes free again.
func Leave(cur realm) {
	caller := cur.Previous().Address()
	m := mine(caller)
	byAddress.Remove(caller.String())
	byName.Remove(m.name)
	order.Remove(key(m.seq))
	chain.Emit("Left", "address", caller.String())
}

// Count returns how many members there are.
func Count() int {
	return byAddress.Size()
}

// NameOf returns the name of a member, or "" for an address that has not joined.
func NameOf(addr address) string {
	if value := byAddress.Get(addr.String()); value != nil {
		return value.(*member).name
	}
	return ""
}

// AddressOf returns the address that holds a name, or "" if nobody does.
func AddressOf(name string) address {
	if value := byName.Get(name); value != nil {
		return value.(address)
	}
	return ""
}

func mine(caller address) *member {
	value := byAddress.Get(caller.String())
	if value == nil {
		panic("this address is not a member")
	}
	return value.(*member)
}

func checkName(name string) {
	if len(name) < MinName || len(name) > MaxName {
		panic("a name has " + strconv.Itoa(MinName) + " to " + strconv.Itoa(MaxName) + " characters")
	}
	for i := 0; i < len(name); i++ {
		c := name[i]
		letter := c >= 'a' && c <= 'z'
		if i == 0 && !letter {
			panic("a name starts with a lowercase letter")
		}
		if !letter && !(c >= '0' && c <= '9') && c != '-' && c != '_' {
			panic("a name uses only lowercase letters, digits, dashes and underscores")
		}
	}
	if byName.Has(name) {
		panic("that name is taken")
	}
}

// key pads the sequence number so that the tree sorts by join order.
func key(seq int) string {
	s := strconv.Itoa(seq)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}
