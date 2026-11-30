package beacon

import (
	"strconv"

	pbeacon "gno.land/p/g14ypwxsv5m6q72a4jsyw6zf3wd6fe4pj0r3l86t/clearcast/beacon"
	"gno.land/p/nt/avl/v0"
)

// The entropy pool is the v1-to-v2 upgrade path mentioned in the README:
// v1 ships with zero participants and falls back to the block-hash
// baseline in beacon.gno; every commit/reveal that joins a round only adds
// honesty, never removes it. Bonding and slashing for no-shows is the
// natural next step and is called out as such below rather than shipped
// half-finished.

type poolRound struct {
	commits map[string][32]byte // address string -> commit
	reveals map[string][]byte   // address string -> revealed secret
}

var pools avl.Tree // key: target block string -> *poolRound

// JoinRound lets anyone strengthen the entropy a future Fulfill(targetBlock)
// will use, by committing to a secret ahead of time.
func JoinRound(cur realm, targetBlock int64, commit [32]byte) {
	if !cur.IsCurrent() {
		panic("clearcast/beacon: spoofed realm")
	}
	caller := cur.Previous().Address().String()
	round := roundFor(targetBlock)
	round.commits[caller] = commit
}

// RevealRound opens a secret committed earlier via JoinRound. Only a secret
// whose commit matches is folded into the round's entropy; a mismatched or
// missing reveal is simply excluded, never trusted.
func RevealRound(cur realm, targetBlock int64, secret, salt []byte) {
	if !cur.IsCurrent() {
		panic("clearcast/beacon: spoofed realm")
	}
	caller := cur.Previous().Address().String()
	round := roundFor(targetBlock)

	commit, ok := round.commits[caller]
	if !ok {
		panic("clearcast/beacon: no commit for this round")
	}
	if !pbeacon.VerifyCommit(commit, secret, salt) {
		panic("clearcast/beacon: secret does not match commit")
	}
	round.reveals[caller] = secret
}

// poolEntropyFor folds every valid reveal for targetBlock together. With
// zero participants it returns a fixed label, so Fulfill still works end
// to end on a fresh deployment.
func poolEntropyFor(targetBlock int64) []byte {
	v := pools.Get(poolKey(targetBlock))
	if v == nil {
		return []byte("clearcast-v1-empty-pool")
	}
	round := v.(*poolRound)
	if len(round.reveals) == 0 {
		return []byte("clearcast-v1-empty-pool")
	}

	var sources [][]byte
	for _, secret := range round.reveals {
		sources = append(sources, secret)
	}
	combined := pbeacon.Combine(sources...)
	return combined[:]
}

func roundFor(targetBlock int64) *poolRound {
	k := poolKey(targetBlock)
	v := pools.Get(k)
	if v != nil {
		return v.(*poolRound)
	}
	round := &poolRound{
		commits: make(map[string][32]byte),
		reveals: make(map[string][]byte),
	}
	pools.Set(k, round)
	return round
}

func poolKey(targetBlock int64) string {
	return "round-" + strconv.FormatInt(targetBlock, 10)
}
