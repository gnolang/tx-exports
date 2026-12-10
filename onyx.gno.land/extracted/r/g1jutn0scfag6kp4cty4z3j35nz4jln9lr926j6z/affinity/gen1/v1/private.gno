package gen1

import (
	"chain"
	"chain/runtime"
	"strconv"
)

// Private affinity: a declaration that stays hidden until it is answered
// (graph.CommitTag and DESIGN.md, "Private affinity", for the protocol and
// for what it hides from whom).
//
//  1. Publish your X25519 public key once: SetPublicKey.
//  2. Derive the pair key with the other person's published key, then your
//     direction key (graph.DirKey), compute graph.CommitTag(scope, you,
//     them, weight, dir) locally, and Commit it.
//  3. The other person, who can compute the same pair key, finds your
//     commitment and answers it with Reveal: both edges appear.
//
// Events: PublicKey{addr}, Committed{from,scope,tag}, Withdrawn{from,scope,tag},
// Swept{owner,scope,tag,by}, Revealed{a,b,scope}, then the AffinitySet events
// of the edges it wrote, with via "reveal".

// SetPublicKey publishes the caller's X25519 public key, 64 lowercase hex;
// "" removes it.
func SetPublicKey(cur realm, key string) {
	a := caller(cur).Address()
	must(g.SetPublicKey(a, key))
	chain.Emit("PublicKey", "addr", a.String())
}

// Commit stores a private declaration: tag is graph.CommitTag of the caller's
// edge. Committing the same tag again renews it for graph.CommitTTL blocks.
func Commit(cur realm, scope, tag string) {
	a := caller(cur).Address()
	must(g.Commit(scope, a, tag, runtime.ChainHeight()))
	chain.Emit("Committed", "from", a.String(), "scope", scope, "tag", tag)
}

// Withdraw deletes one of the caller's commitments, and returns its deposit.
func Withdraw(cur realm, scope, tag string) {
	a := caller(cur).Address()
	must(g.Withdraw(scope, a, tag))
	chain.Emit("Withdrawn", "from", a.String(), "scope", scope, "tag", tag)
}

// Sweep deletes anybody's expired commitment; the signer collects its
// storage deposit.
func Sweep(cur realm, scope string, owner address, tag string) {
	by := caller(cur).Address()
	must(g.Sweep(scope, owner, tag, runtime.ChainHeight()))
	chain.Emit("Swept", "owner", owner.String(), "scope", scope, "tag", tag, "by", by.String())
}

// Reveal answers to's commitment toward the caller: dir is to's direction key
// toward the caller (graph.DirKey(pair, to, you)), theirWeight the weight they
// committed (found by trying 1..100 against their rows), myWeight the caller's
// answer. Both edges appear; a side that already has a public edge keeps it.
// myTag, when not "", is the caller's own commitment toward to, withdrawn in
// the same call so it cannot be answered again later. Check everything
// locally first: a refused reveal is still on chain, dir included.
func Reveal(cur realm, scope string, to address, dir string, theirWeight, myWeight int, myTag string) {
	a := caller(cur).Address()
	rv, err := g.Reveal(scope, a, to, dir, theirWeight, myWeight, runtime.ChainHeight())
	must(err)
	chain.Emit("Revealed", "a", a.String(), "b", to.String(), "scope", scope)
	for i, e := range rv.Edges {
		chain.Emit("AffinitySet", "from", e.From.String(), "to", e.To.String(), "scope", scope,
			"weight", strconv.Itoa(e.Weight), "via", "reveal")
		emitChange(scope, rv.Changes[i], "reveal")
	}
	if myTag != "" {
		must(g.Withdraw(scope, a, myTag))
		chain.Emit("Withdrawn", "from", a.String(), "scope", scope, "tag", myTag)
	}
}
