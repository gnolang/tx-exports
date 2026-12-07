package ariadne

import (
	"chain"
	"strings"

	"gno.land/p/nt/avl/v0"
)

// followers maps a family base path to the set of addresses watching
// that family. Values are the sentinel `true`; using an avl set lets
// the reader iterate alphabetically and avoids the O(N) scan a plain
// slice would need on every Follow.
var followers = avl.NewTree() // family base -> *avl.Tree of addresses

// following is the inverse index: address -> set of family bases.
// Keeping both directions lets `followers/<base>` and
// `following/<address>` each be a direct AVL lookup rather than a
// full-tree scan.
var following = avl.NewTree() // address string -> *avl.Tree of bases

// Follow adds the calling address to the follower set of familyBase.
// Public: anyone can follow anything. Idempotent — following an
// already-followed family is a no-op.
//
// familyBase is checked against the live families registry only in
// the sense that it must start with "gno.land/"; following a family
// that has not been indexed yet is allowed because the follow should
// precede the first release that fires an alert.
func Follow(cur realm, familyBase string) {
	if !cur.IsCurrent() {
		panic("ariadne: realm context mismatch")
	}
	addr := cur.Previous().Address()
	if !addr.IsValid() {
		panic("ariadne: invalid caller address")
	}
	if familyBase == "" || len(familyBase) > maxPackagePathLen {
		panic("ariadne: invalid familyBase length")
	}
	if !strings.HasPrefix(familyBase, pathPrefix) {
		panic("ariadne: familyBase must start with gno.land/")
	}

	fset := loadFollowerSet(familyBase)
	addrStr := addr.String()
	if fset.Has(addrStr) {
		return // idempotent
	}
	fset.Set(addrStr, true)
	followers.Set(familyBase, fset)

	fwd := loadFollowingSet(addrStr)
	fwd.Set(familyBase, true)
	following.Set(addrStr, fwd)

	chain.Emit("Follow", "family", familyBase, "addr", addrStr)
}

// Unfollow removes the calling address from the follower set of
// familyBase. No-op if not currently following.
func Unfollow(cur realm, familyBase string) {
	if !cur.IsCurrent() {
		panic("ariadne: realm context mismatch")
	}
	addr := cur.Previous().Address()
	if !addr.IsValid() {
		panic("ariadne: invalid caller address")
	}
	addrStr := addr.String()
	fset := loadFollowerSet(familyBase)
	if !fset.Has(addrStr) {
		return
	}
	fset.Remove(addrStr)
	followers.Set(familyBase, fset)

	fwd := loadFollowingSet(addrStr)
	fwd.Remove(familyBase)
	following.Set(addrStr, fwd)

	chain.Emit("Unfollow", "family", familyBase, "addr", addrStr)
}

func loadFollowerSet(familyBase string) *avl.Tree {
	if v := followers.Get(familyBase); v != nil {
		return v.(*avl.Tree)
	}
	return avl.NewTree()
}

func loadFollowingSet(addr string) *avl.Tree {
	if v := following.Get(addr); v != nil {
		return v.(*avl.Tree)
	}
	return avl.NewTree()
}

// followerCount is the public count, exposed for render use.
func followerCount(familyBase string) int {
	fset := loadFollowerSet(familyBase)
	return fset.Size()
}
