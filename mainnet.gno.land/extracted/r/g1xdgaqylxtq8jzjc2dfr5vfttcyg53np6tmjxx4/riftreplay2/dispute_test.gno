package riftreplay2

import (
	"strings"
	"testing"
)

func TestChallengeAndVoid(t *testing.T) {
	reset()
	challs, voided, admin = map[int64][]string{}, map[int64][]string{}, bob
	d := int64(20261209)
	submit(alice, "A", d, 900, 10, 0, false, rr(d, 900, 10, 0, false), 1)
	if challenge(bob, d, "g1nobody", "x") != ErrNoEntry || challenge(bob, d, alice, " ") != ErrReason {
		t.Fatal("challenge rules")
	}
	if challenge(bob, d, alice, "Check gives 300 s, not 900 s") != nil {
		t.Fatal("anyone can challenge")
	}
	if void(alice, d, alice, "x", d) != ErrNotAdmin || void(bob, d, alice, "x", 20261231) != ErrLate {
		t.Fatal("void rules")
	}
	if void(bob, d, alice, "replay check failed", 20261210) != nil || boards[d][alice] != nil {
		t.Fatal("admin voids within 7 days")
	}
	if r := renderDisputes(d); !strings.Contains(r, "voided by admin: "+alice) || !strings.Contains(r, "challenge: "+bob) {
		t.Fatal("disputes are public")
	}
}
