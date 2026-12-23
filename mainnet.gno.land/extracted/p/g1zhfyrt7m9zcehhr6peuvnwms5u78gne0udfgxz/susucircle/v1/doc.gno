// Package susucircle holds the pure, stateless rules of a rotating savings
// circle — the "susu" of Ghana, the "esusu" of Nigeria, the "tontine" of
// francophone West Africa.
//
// A circle has a fixed number of members who each put the same amount into
// a shared pot every round. At the end of each round the whole pot goes to
// one member, in the order people joined, until everyone has collected once.
// Nobody earns interest and nobody pays it: the circle is simply a way for
// friends to turn small regular savings into one useful lump sum.
//
// This package deliberately stores nothing. It answers questions such as
// "is this amount the right contribution?", "who collects in round 3?" or
// "may a circle go from Open to Active?". The realm at
// gno.land/r/<deployer>/susucircle owns all state and all coins, and calls
// into these helpers so the money rules live in one small, well-tested place
// that other realms can import too.
//
// Version 1 adds three rules on top of v0: round deadlines and a fair way
// to close out a missed round (deadline.gno), invite-only circles
// (invites.gno) and a per-address reliability score (reliability.gno).
//
// Following the Gno security guide, no type exported here carries pointers
// or mutating methods, so importing it cannot leak write access to a
// caller's state.
package susucircle
