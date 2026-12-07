package sealwax

import (
	"chain/runtime"
	"testing"

	"gno.land/p/nt/testutils/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
	dave  = testutils.TestAddress("dave")
)

const (
	saltA = "aaaaaaaaaaaaaaaa1111"
	saltB = "bbbbbbbbbbbbbbbb2222"
	saltC = "cccccccccccccccc3333"
)

// newRound creates a round from a fresh crossing frame of the test package,
// which plays the role of the owning realm.
func newRound(localID string, rlm realm, cfg Config) (r *Round, err error) {
	func(cur realm) {
		r, err = NewRound(0, cur, localID, cfg)
	}(cross(rlm))
	return
}

func mustRound(t *testing.T, rlm realm, localID string, commitBlocks, revealBlocks int64) *Round {
	t.Helper()
	h := runtime.ChainHeight()
	r, err := newRound(localID, rlm, Config{CommitEnd: h + commitBlocks, RevealEnd: h + commitBlocks + revealBlocks})
	if err != nil {
		t.Fatalf("NewRound: %v", err)
	}
	return r
}

// commitAs/revealAs run the call inside a crossing frame of the owning realm,
// mirroring `gnokey maketx call` -> realm -> sealwax. The test body must call
// testing.SetRealm(testing.NewUserRealm(who)) first (SetRealm acts on the
// caller's frame), which is what the `who` argument documents.
func commitAs(r *Round, rlm realm, _ address, seal string) (err error) {
	func(cur realm) {
		err = r.Commit(0, cur, seal)
	}(cross(rlm))
	return
}

func revealAs(r *Round, rlm realm, _ address, value, salt string) (e Entry, err error) {
	func(cur realm) {
		e, err = r.Reveal(0, cur, value, salt)
	}(cross(rlm))
	return
}

func seal(r *Round, who address, value, salt string) string {
	return Commitment(r.ID(), who, value, salt)
}
