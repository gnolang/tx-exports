// Package voterb is a second voter identity for the Quest 3 verifier. When the
// questline realm asks it to vote, the learner's app sees voterb's address as
// the caller, so the verifier can check that two different voters are both
// allowed to vote.
package voterb

import "errors"

// verifierPath is the only realm allowed to use this voter.
const verifierPath = "gno.land/r/g16hx9qj9jrhjekwagl937txl7ensh3rkyc7kjzd/questline"

type VoteFn = func(realm, int, int) error

// CastVote calls vote as this realm.
func CastVote(cur realm, vote VoteFn, pollID, option int) error {
	if cur.Previous().PkgPath() != verifierPath {
		return errors.New("only the questline verifier can use this voter")
	}
	return vote(cross(cur), pollID, option)
}
