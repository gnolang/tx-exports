package competition

import "testing"

func TestWeeklyAttemptsAndBest(t *testing.T) {
	s := newSeason(1, defaultShares())
	alice, bob := address("alice"), address("bob")
	for i := 0; i < 3; i++ {
		s.record(alice, ScoreSubmission{Score: 10 - i, AcceptedAt: int64(i + 1), Digest: decimal(int64(i))})
	}
	if s.pilots[alice].Attempts != 3 || s.pilots[alice].Best.Score != 10 {
		t.Fatal("expected three attempts and the earliest high score")
	}
	s.record(bob, ScoreSubmission{Score: 10, AcceptedAt: 2})
	expectPanic(t, func() { s.record(bob, ScoreSubmission{Score: 10, AcceptedAt: 3}) })
	if s.pilots[bob].Attempts != 1 {
		t.Fatal("a repeated replay must leave attempts unchanged")
	}
	_, leader := s.ranking.GetByIndex(0)
	if leader.(address) != alice {
		t.Fatal("the earlier equal score leads")
	}
	expectPanic(t, func() { s.record(alice, ScoreSubmission{Score: 11, AcceptedAt: 5, Digest: "3"}) })
	s.FinalizedAt = 6
	expectPanic(t, func() { s.record(bob, ScoreSubmission{Score: 12, AcceptedAt: 7}) })
}

func TestAddressBreaksSimultaneousTies(t *testing.T) {
	s := newSeason(1, defaultShares())
	s.record(address("bob"), ScoreSubmission{Score: 20, AcceptedAt: 10})
	s.record(address("alice"), ScoreSubmission{Score: 20, AcceptedAt: 10})
	_, leader := s.ranking.GetByIndex(0)
	if leader.(address) != address("alice") {
		t.Fatal("simultaneous scores must order by address")
	}
	s.record(address("bob"), ScoreSubmission{Score: 21, AcceptedAt: 11, Digest: "second"})
	_, leader = s.ranking.GetByIndex(0)
	if leader.(address) != address("bob") || s.ranking.Size() != 2 {
		t.Fatal("a new best replaces the previous ranking key")
	}
}

func TestScoreBoundsAndDeadlines(t *testing.T) {
	digest := "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
	checkEvidence(100, 101, 102, 27, 27, ruleset, maxScore, digest)
	expectPanic(t, func() { checkEvidence(102, 103, 102, 27, 27, ruleset, 10, digest) })
	expectPanic(t, func() { checkEvidence(100, 100, 102, 27, 27, ruleset, 10, digest) })
	expectPanic(t, func() { checkEvidence(100, 101, 102, 27, 26, ruleset, 10, digest) })
	expectPanic(t, func() { checkEvidence(100, 101, 102, 27, 27, "old", 10, digest) })
	expectPanic(t, func() { checkEvidence(100, 101, 102, 27, 27, ruleset, maxScore+1, digest) })
	expectPanic(t, func() { checkEvidence(100, 101, 102, 27, 27, ruleset, 10, "invalid") })
}

func expectPanic(t *testing.T, action func()) {
	t.Helper()
	defer func() {
		if recover() == nil {
			t.Error("expected rejection")
		}
	}()
	action()
}
