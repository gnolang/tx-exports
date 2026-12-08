package jury

import "testing"

const sampleSalt = "8f05e8bcf8f05312dbdb209fc4af6a2c"

func TestQuorumAndMajority(t *testing.T) {
	addresses := []address{"a", "b", "c", "d", "e"}
	votes := []int{VoteNo, VoteNo, VoteNo, VoteYes, VoteInvalid}
	c := NewCase(20, 30, 3)
	for i, a := range addresses {
		c.Commit(a, CommitHash("case", a, votes[i], "Observed result", sampleSalt), 19)
	}
	for i, a := range addresses[:4] {
		c.Reveal("case", a, votes[i], "Observed result", sampleSalt, 20)
	}
	if c.Tally(29).Done {
		t.Fatal("case settled before reveal closed")
	}
	result := c.Tally(30)
	if !result.Done || !result.Decisive || result.Ruling != VoteNo || len(result.Majority) != 3 || len(result.NonRevealers) != 1 {
		t.Fatal("tally did not report the majority and non-reveal")
	}
}

func TestPluralityAloneIsInvalid(t *testing.T) {
	c := NewCase(20, 30, 3)
	for i, vote := range []int{VoteYes, VoteYes, VoteNo, VoteInvalid} {
		a := address(string(rune('a' + i)))
		c.Commit(a, CommitHash("case", a, vote, "Observed result", sampleSalt), 19)
		c.Reveal("case", a, vote, "Observed result", sampleSalt, 20)
	}
	if result := c.Tally(30); result.Decisive || result.Ruling != VoteInvalid {
		t.Fatal("a plurality must not resolve a case")
	}
}

func TestCommitmentBindsCaseAndReason(t *testing.T) {
	hash := CommitHash("case", "a", VoteYes, "one:two", sampleSalt)
	if hash == CommitHash("other", "a", VoteYes, "one:two", sampleSalt) ||
		hash == CommitHash("case", "a", VoteYes, "one", "two:"+sampleSalt) {
		t.Fatal("ambiguous commitment")
	}
}
