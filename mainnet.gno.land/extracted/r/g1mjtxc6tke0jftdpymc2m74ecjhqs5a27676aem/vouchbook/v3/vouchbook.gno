// Package vouchbook is a small human web of trust. People vouch for people; trust
// spreads only from seed addresses, so a ring of bots vouching for each other stays
// untrusted. Other realms import IsTrusted to gate actions to likely humans.
package vouchbook

import (
	"chain"

	"gno.land/p/nt/avl/v0"
)

const (
	MaxVouches = 3 // active vouches one address may give
	Threshold  = 2 // trusted vouchers needed to become trusted
	MaxHops    = 4 // trust stops this far from a seed, so colluding humans cannot grow an endless farm
)

// deployer is the namespace this realm lives under; it never changes.
const deployer = address("g1mjtxc6tke0jftdpymc2m74ecjhqs5a27676aem")

var (
	owner   = deployer      // admin; move it to a fresh key with SetOwner
	seeds   = avl.NewTree() // addr -> true
	given   = avl.NewTree() // voucher -> []address it vouches for
	got     = avl.NewTree() // vouchee -> []address vouching for it
	trusted = avl.NewTree() // addr -> int hops from a seed (0 = seed)
	recent  []string        // newest vouch lines for Render
	total   int             // vouches ever made
)

// The deployer is the first seed, so the web has a root from block one.
func init() {
	seeds.Set(owner.String(), true)
	recompute()
}

// Vouch says: I know the person behind addr is a real human.
func Vouch(cur realm, addr address) {
	from := caller(cur)
	if !addr.IsValid() {
		panic("invalid address")
	}
	if addr == from {
		panic("you cannot vouch for yourself")
	}
	mine := list(given, from)
	for _, a := range mine {
		if a == addr {
			panic("already vouched")
		}
	}
	if len(mine) >= MaxVouches {
		panic("you already gave 3 vouches; unvouch someone first")
	}
	given.Set(from.String(), append(mine, addr))
	got.Set(addr.String(), append(list(got, addr), from))
	total++
	recent = append(recent, from.String()+" → "+addr.String())
	if len(recent) > 10 {
		recent = recent[1:]
	}
	recompute()
	chain.Emit("Vouch", "from", from.String(), "to", addr.String())
}

// Unvouch takes back a vouch. Trust that depended on it disappears.
func Unvouch(cur realm, addr address) {
	from := caller(cur)
	mine, ok := without(list(given, from), addr)
	if !ok {
		panic("you did not vouch for this address")
	}
	setOrDrop(given, from, mine)
	theirs, _ := without(list(got, addr), from)
	setOrDrop(got, addr, theirs)
	recompute()
	chain.Emit("Unvouch", "from", from.String(), "to", addr.String())
}

// AddSeed / RemoveSeed: owner only. Seeds are addresses already known to be human
// (for example verified on ZeroBots); everyone else earns trust through vouches.
func AddSeed(cur realm, addr address) {
	onlyOwner(cur)
	seeds.Set(addr.String(), true)
	recompute()
}

func RemoveSeed(cur realm, addr address) {
	onlyOwner(cur)
	seeds.Remove(addr.String())
	recompute()
}

// SetOwner hands the admin role (AddSeed / RemoveSeed / SetOwner) to a new address.
func SetOwner(cur realm, addr address) {
	onlyOwner(cur)
	if !addr.IsValid() {
		panic("invalid address")
	}
	chain.Emit("OwnerChanged", "from", owner.String(), "to", addr.String())
	owner = addr
}

// Owner is the current admin address.
func Owner() address { return owner }

// IsTrusted reports whether addr is a seed or is vouched for by enough trusted addresses.
func IsTrusted(addr address) bool { return trusted.Has(addr.String()) }

// Hops is the distance from the nearest seed (0 for a seed), or -1 when not trusted.
func Hops(addr address) int {
	if v := trusted.Get(addr.String()); v != nil {
		return v.(int)
	}
	return -1
}

// Vouchers lists who vouches for addr.
func Vouchers(addr address) []address { return copyOf(list(got, addr)) }

func caller(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("only people can vouch, not realms or scripts")
	}
	return prev.Address()
}

func onlyOwner(cur realm) {
	if caller(cur) != owner {
		panic("owner only")
	}
}

// recompute rebuilds the trusted set from the seeds, one hop at a time.
// shortcut: full recompute on each change; fine for thousands of vouches, go incremental if it grows past that.
func recompute() {
	before := trusted
	trusted = avl.NewTree()
	defer emitChanges(before)
	seeds.Iterate("", "", func(k string, _ any) bool { trusted.Set(k, 0); return false })
	for hop := 1; hop <= MaxHops; hop++ {
		var add []string
		got.Iterate("", "", func(k string, v any) bool {
			if trusted.Has(k) {
				return false
			}
			n := 0
			for _, a := range v.([]address) {
				if h := trusted.Get(a.String()); h != nil && h.(int) < hop {
					n++
				}
			}
			if n >= Threshold {
				add = append(add, k)
			}
			return false
		})
		if len(add) == 0 {
			return
		}
		for _, k := range add {
			trusted.Set(k, hop)
		}
	}
}

// setOrDrop stores xs, or removes the key when xs is empty, so storage does not grow with churn.
func setOrDrop(t *avl.Tree, a address, xs []address) {
	if len(xs) == 0 {
		t.Remove(a.String())
		return
	}
	t.Set(a.String(), xs)
}

func list(t *avl.Tree, a address) []address {
	if v := t.Get(a.String()); v != nil {
		return v.([]address)
	}
	return nil
}

func without(xs []address, x address) ([]address, bool) {
	for i, a := range xs {
		if a == x {
			out := append(copyOf(xs[:i]), xs[i+1:]...)
			return out, true
		}
	}
	return xs, false
}

func copyOf(xs []address) []address { return append([]address{}, xs...) }

// emitChanges emits Trusted / Untrusted events for addresses whose status changed, so indexers and UIs can follow trust live.
func emitChanges(before *avl.Tree) {
	trusted.Iterate("", "", func(k string, _ any) bool {
		if !before.Has(k) {
			chain.Emit("Trusted", "addr", k)
		}
		return false
	})
	before.Iterate("", "", func(k string, _ any) bool {
		if !trusted.Has(k) {
			chain.Emit("Untrusted", "addr", k)
		}
		return false
	})
}
