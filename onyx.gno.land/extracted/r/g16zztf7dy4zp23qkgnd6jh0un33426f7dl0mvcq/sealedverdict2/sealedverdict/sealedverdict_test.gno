package sealedverdict

import (
	"strings"
	"testing"
)

const voterAddr address = "g1vnctjtdhjwjamhq5p3ccrj2dwhym4s6pq4t3r0"

func setupVoter(height int64) {
	testing.SetHeight(height)
	testing.SetRealm(testing.NewUserRealm(voterAddr))
}

func TestCommitThenRevealCounts(cur realm, t *testing.T) {
	setupVoter(100)
	id := CreateProposal(cross(cur), "Best color", "Pick one", "Yes,No", 110, 120)
	setupVoter(100)
	CommitVote(cross(cur), id, HashVote("Yes", "salt-1", string(voterAddr)))
	setupVoter(111)
	RevealVote(cross(cur), id, "Yes", "salt-1")
	if tally(getProposal(id), "Yes") != 1 {
		t.Fatal("revealed vote was not counted")
	}
	testing.SetHeight(121)
	if !strings.Contains(Render(""), "Sealed Verdict") {
		t.Fatal("render missing title")
	}
}

func TestRevealWrongSaltRejected(cur realm, t *testing.T) {
	setupVoter(100)
	id := CreateProposal(cross(cur), "Salt check", "Pick one", "Yes,No", 110, 120)
	setupVoter(100)
	CommitVote(cross(cur), id, HashVote("Yes", "right-salt", string(voterAddr)))
	setupVoter(111)
	rec := revive(func() {
		RevealVote(cross(cur), id, "Yes", "wrong-salt")
	})
	if rec == nil {
		t.Fatal("expected wrong salt reveal to panic")
	}
}

func TestDoubleCommitRejected(cur realm, t *testing.T) {
	setupVoter(100)
	id := CreateProposal(cross(cur), "Double check", "Pick one", "Yes,No", 110, 120)
	setupVoter(100)
	CommitVote(cross(cur), id, HashVote("Yes", "salt-1", string(voterAddr)))
	setupVoter(100)
	rec := revive(func() {
		CommitVote(cross(cur), id, HashVote("No", "salt-2", string(voterAddr)))
	})
	if rec == nil {
		t.Fatal("expected double commit to panic")
	}
}

func TestRevealTooEarlyRejected(cur realm, t *testing.T) {
	setupVoter(100)
	id := CreateProposal(cross(cur), "Early check", "Pick one", "Yes,No", 110, 120)
	setupVoter(100)
	CommitVote(cross(cur), id, HashVote("Yes", "salt-1", string(voterAddr)))
	setupVoter(100)
	rec := revive(func() {
		RevealVote(cross(cur), id, "Yes", "salt-1")
	})
	if rec == nil {
		t.Fatal("expected early reveal to panic")
	}
}
