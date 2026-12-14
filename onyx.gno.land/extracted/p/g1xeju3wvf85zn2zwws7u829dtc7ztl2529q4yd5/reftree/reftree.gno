// Package reftree records who invited whom.
//
// A Tree starts from one root address. Every other member joins under a
// referrer who is already a member, so the structure is always a tree:
// members only attach to earlier members, which makes loops impossible.
//
// Depth and invite counts are kept up to date on Join, so every read costs
// the same however large the tree grows.
//
// The package holds no coins and pays no rewards. A realm that imports it
// decides what, if anything, an invitation is worth. Note that one person
// can control many addresses: the tree records invitations, it does not
// prove that invitees are different people.
package reftree

import (
	"errors"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

var (
	ErrAlreadyMember   = errors.New("reftree: address is already a member")
	ErrSelfReferral    = errors.New("reftree: an address cannot refer itself")
	ErrUnknownReferrer = errors.New("reftree: referrer is not a member")
	ErrInvalidAddress  = errors.New("reftree: invalid address")
)

// Member is a read-only copy of one member's record.
type Member struct {
	Address  address
	Referrer address // empty for the root
	Depth    int     // 0 for the root
	Invites  int     // direct invitees
	Order    int     // 0 for the root, then 1, 2, ... in join order
}

type node struct {
	referrer address
	depth    int
	order    int
	children avl.Tree // padded index -> address, in join order
}

// Tree is a referral tree. The zero value is not usable; call New.
type Tree struct {
	root    address
	members avl.Tree // address string -> *node
	order   avl.Tree // padded join index -> address
	maxDep  int
}

// New returns a tree whose root is the given address.
func New(root address) *Tree {
	if !root.IsValid() {
		panic(ErrInvalidAddress)
	}
	t := &Tree{root: root}
	t.members.Set(root.String(), &node{})
	t.order.Set(pad(0), root)
	return t
}

// Join records who under referrer. It fails if who is already a member,
// refers itself, or the referrer is not a member.
func (t *Tree) Join(who, referrer address) error {
	if !who.IsValid() || !referrer.IsValid() {
		return ErrInvalidAddress
	}
	if who == referrer {
		return ErrSelfReferral
	}
	if t.members.Has(who.String()) {
		return ErrAlreadyMember
	}
	parent := t.get(referrer)
	if parent == nil {
		return ErrUnknownReferrer
	}
	// Trees, not slices: each join writes a few nodes instead of re-saving
	// a list that grows with every member.
	n := &node{referrer: referrer, depth: parent.depth + 1, order: t.order.Size()}
	parent.children.Set(pad(parent.children.Size()), who)
	t.members.Set(who.String(), n)
	t.order.Set(pad(n.order), who)
	if n.depth > t.maxDep {
		t.maxDep = n.depth
	}
	return nil
}

// Root returns the root address.
func (t *Tree) Root() address { return t.root }

// Size returns the number of members, root included.
func (t *Tree) Size() int { return t.order.Size() }

// MaxDepth returns the depth of the deepest member.
func (t *Tree) MaxDepth() int { return t.maxDep }

// IsMember reports whether addr is in the tree.
func (t *Tree) IsMember(addr address) bool { return t.members.Has(addr.String()) }

// ReferrerOf returns the address that invited addr. ok is false for the root
// and for non-members.
func (t *Tree) ReferrerOf(addr address) (referrer address, ok bool) {
	n := t.get(addr)
	if n == nil || addr == t.root {
		return "", false
	}
	return n.referrer, true
}

// InviteCount returns how many members addr invited directly.
func (t *Tree) InviteCount(addr address) int {
	n := t.get(addr)
	if n == nil {
		return 0
	}
	return n.children.Size()
}

// Depth returns how many steps addr is from the root, or -1 for non-members.
func (t *Tree) Depth(addr address) int {
	n := t.get(addr)
	if n == nil {
		return -1
	}
	return n.depth
}

// Ancestors returns up to levels referrers above addr, nearest first.
func (t *Tree) Ancestors(addr address, levels int) []address {
	var out []address
	cur := t.get(addr)
	for cur != nil && levels > 0 && cur.depth > 0 {
		out = append(out, cur.referrer)
		cur = t.get(cur.referrer)
		levels--
	}
	return out
}

// Invitees returns the members addr invited directly, in join order.
func (t *Tree) Invitees(addr address) []address {
	n := t.get(addr)
	if n == nil {
		return nil
	}
	out := make([]address, 0, n.children.Size())
	n.children.Iterate("", "", func(_ string, v any) bool {
		out = append(out, v.(address))
		return false
	})
	return out
}

// Get returns a copy of addr's record.
func (t *Tree) Get(addr address) (Member, bool) {
	n := t.get(addr)
	if n == nil {
		return Member{}, false
	}
	return Member{
		Address:  addr,
		Referrer: n.referrer,
		Depth:    n.depth,
		Invites:  n.children.Size(),
		Order:    n.order,
	}, true
}

// Iterate calls fn for members in join order, starting at offset, until fn
// returns true or the members run out.
func (t *Tree) Iterate(offset int, fn func(m Member) bool) {
	if offset < 0 {
		offset = 0
	}
	if offset >= t.order.Size() {
		return
	}
	t.order.IterateByOffset(offset, t.order.Size()-offset, func(_ string, v any) bool {
		m, _ := t.Get(v.(address))
		return fn(m)
	})
}

// Top returns up to n members with the most direct invites. Ties go to the
// earlier member. It walks every member, so call it from Render, not from
// transactions.
func (t *Tree) Top(n int) []Member {
	var top []Member
	t.Iterate(0, func(m Member) bool {
		if m.Invites == 0 {
			return false
		}
		i := len(top)
		for i > 0 && top[i-1].Invites < m.Invites {
			i--
		}
		if i < n {
			top = append(top, Member{})
			copy(top[i+1:], top[i:])
			top[i] = m
			if len(top) > n {
				top = top[:n]
			}
		}
		return false
	})
	return top
}

func (t *Tree) get(addr address) *node {
	v := t.members.Get(addr.String())
	if v == nil {
		return nil
	}
	return v.(*node)
}

// pad makes indexes sort numerically as tree keys.
func pad(i int) string {
	s := strconv.Itoa(i)
	return strings.Repeat("0", 10-len(s)) + s
}
