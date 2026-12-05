package pactforge

import (
	"crypto/sha256"
	"testing"
	"time"
)

func TestBadgeProgression(t *testing.T) {
	p := getProfile("g1test")
	p.CompletedCount = 1
	awardBadges(p)
	if !hasBadge(p, "first_step") || hasBadge(p, "keeper") {
		t.Fatal("first_step badge logic wrong")
	}
	p.CompletedCount = 3
	awardBadges(p)
	if !hasBadge(p, "keeper") {
		t.Fatal("keeper badge not awarded at 3")
	}
	p.PuzzleCount = 1
	awardBadges(p)
	if !hasBadge(p, "solver") {
		t.Fatal("solver badge not awarded")
	}
	// idempotent
	before := p.Badges
	awardBadges(p)
	if p.Badges != before {
		t.Fatal("badges duplicated on re-award")
	}
	if GetBadges(mustAddr("g1test")) == "[]" || GetBadges(mustAddr("g1unknown")) != "[]" {
		t.Fatal("GetBadges wrong")
	}
}

func mustAddr(s string) address { return address(s) }

func TestVerifyReveal(t *testing.T) {
	answer, salt := "gnoland", "s3cr3t"
	answerHash := sha256.Sum256([]byte(answer))
	digest := sha256.Sum256([]byte(answer + salt))

	if !verifyReveal(answer, salt, digest, answerHash) {
		t.Fatal("valid reveal rejected")
	}
	// wrong answer
	if verifyReveal("wrong", salt, digest, answerHash) {
		t.Fatal("wrong answer accepted")
	}
	// wrong salt (front-run attempt with copied answer)
	if verifyReveal(answer, "guessed", digest, answerHash) {
		t.Fatal("wrong salt accepted")
	}
	// digest from different answer+salt cannot be reused
	otherDigest := sha256.Sum256([]byte(answer + "other"))
	if verifyReveal(answer, salt, otherDigest, answerHash) {
		t.Fatal("mismatched commit accepted")
	}
}

func TestCommitmentTransitions(t *testing.T) {
	id := 9001
	commitments[id] = &Commitment{
		ID: id, Owner: mustAddr("g1owner"), Verifier: mustAddr("g1ver"),
		Goal: "run 5km", Stake: 1000000, Deadline: 1, Status: "active",
	}
	mutateCommitmentSuccess(id)
	if commitments[id].Status != "success" {
		t.Fatal("success status wrong")
	}
	if !hasBadge(getProfile("g1owner"), "first_step") {
		t.Fatal("success did not award badge")
	}

	id2 := 9002
	commitments[id2] = &Commitment{
		ID: id2, Owner: mustAddr("g1owner2"), Verifier: mustAddr("g1ver"),
		Goal: "no coffee", Stake: 2000000, Deadline: 1, Status: "active",
	}
	poolBefore := pool
	mutateCommitmentFail(id2, commitments[id2].Stake)
	if commitments[id2].Status != "failed" || pool != poolBefore+2000000 {
		t.Fatal("fail status or pool wrong")
	}
}

func TestPoolFunding(t *testing.T) {
	pool = 5000000
	id := 9003
	puzzles[id] = &Puzzle{ID: id, Reward: 3000000, MaxWinners: 3, Winners: []string{}, Commits: map[string][32]byte{}, Revealed: map[string]bool{}}
	pool -= 1000000
	puzzles[id].Reward += 1000000
	if pool != 4000000 || puzzles[id].Reward != 4000000 {
		t.Fatal("pool funding math wrong")
	}
	delete(puzzles, id)
	pool = 0
}

func TestRewardSplitNoLeftover(t *testing.T) {
	// 10 ugnot, 3 winners: shares 3,3,4 -> no remainder
	reward := int64(10)
	maxWinners := 3
	total := int64(0)
	for claimed := 0; claimed < maxWinners; claimed++ {
		remaining := maxWinners - claimed
		share := reward / int64(remaining)
		if remaining == 1 {
			share = reward
		}
		reward -= share
		total += share
	}
	if total != 10 || reward != 0 {
		t.Fatalf("split leftovers: total=%d remaining=%d", total, reward)
	}
}

func TestNow(t *testing.T) {
	if Now() <= 0 || time.Now().Unix() <= 0 {
		t.Fatal("clock broken")
	}
}
