package taverndarts

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
)

// resetState puts the realm back to its fresh-deploy state so each test
// starts from the same place. Realm globals persist across test functions
// in one binary, so tests must not depend on run order.
func resetState() {
	matches = nil
	players = nil
	randState = 0
}

func TestCreateJoinThrow(cur realm, t *testing.T) {
	resetState()
	randState = 42
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	testing.SetRealm(testing.NewUserRealm(alice))
	id, err := CreateMatch(cross(cur))
	if err != nil {
		t.Fatalf("CreateMatch: %v", err)
	}
	if id != 1 {
		t.Fatalf("first match id = %d, want 1", id)
	}
	if MatchCount() != 1 {
		t.Fatalf("MatchCount = %d, want 1", MatchCount())
	}

	testing.SetRealm(testing.NewUserRealm(bob))
	if err := JoinMatch(cross(cur), id); err != nil {
		t.Fatalf("JoinMatch: %v", err)
	}
	m := getMatch(id)
	if m.Status != StatusActive {
		t.Fatalf("match status = %d, want active (%d)", m.Status, StatusActive)
	}

	// Alice throws her three darts; the turn must pass to Bob.
	testing.SetRealm(testing.NewUserRealm(alice))
	for i := 0; i < DartsPerTurn; i++ {
		pts, err := ThrowDart(cross(cur), id, 20)
		if err != nil {
			t.Fatalf("ThrowDart: %v", err)
		}
		if pts < 0 || pts > 20 {
			t.Fatalf("throw scored %d, want 0-20", pts)
		}
	}
	if m.Turn != 1 || m.DartsLeft != DartsPerTurn {
		t.Fatalf("after Alice's turn: turn=%d dartsLeft=%d, want turn=1 dartsLeft=%d", m.Turn, m.DartsLeft, DartsPerTurn)
	}
	if m.Throws != 3 {
		t.Fatalf("Throws = %d, want 3", m.Throws)
	}

	// Bob throws his three darts; the turn must come back to Alice.
	testing.SetRealm(testing.NewUserRealm(bob))
	for i := 0; i < DartsPerTurn; i++ {
		if _, err := ThrowDart(cross(cur), id, 20); err != nil {
			t.Fatalf("ThrowDart: %v", err)
		}
	}
	if m.Turn != 0 || m.DartsLeft != DartsPerTurn {
		t.Fatalf("after Bob's turn: turn=%d dartsLeft=%d, want turn=0 dartsLeft=%d", m.Turn, m.DartsLeft, DartsPerTurn)
	}
	if m.Score1+m.Score2 <= 0 {
		t.Fatalf("no points scored at all, scores %d-%d", m.Score1, m.Score2)
	}
}

func TestThrowWrongTurn(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	testing.SetRealm(testing.NewUserRealm(alice))
	id, err := CreateMatch(cross(cur))
	if err != nil {
		t.Fatalf("CreateMatch: %v", err)
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	if err := JoinMatch(cross(cur), id); err != nil {
		t.Fatalf("JoinMatch: %v", err)
	}

	// It is Alice's turn; Bob throwing must fail.
	testing.SetRealm(testing.NewUserRealm(bob))
	if _, err := ThrowDart(cross(cur), id, 20); err == nil {
		t.Fatal("Bob threw out of turn and got no error")
	}
}

func TestInvalidTarget(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	testing.SetRealm(testing.NewUserRealm(alice))
	id, err := CreateMatch(cross(cur))
	if err != nil {
		t.Fatalf("CreateMatch: %v", err)
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	if err := JoinMatch(cross(cur), id); err != nil {
		t.Fatalf("JoinMatch: %v", err)
	}

	testing.SetRealm(testing.NewUserRealm(alice))
	for _, target := range []int{0, 21, 26, -5} {
		if _, err := ThrowDart(cross(cur), id, target); err == nil {
			t.Fatalf("target %d accepted, want error", target)
		}
	}
	// The bull (25) is a legal target.
	if _, err := ThrowDart(cross(cur), id, BullTarget); err != nil {
		t.Fatalf("bull target refused: %v", err)
	}
}

func TestJoinOwnMatch(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice")

	testing.SetRealm(testing.NewUserRealm(alice))
	id, err := CreateMatch(cross(cur))
	if err != nil {
		t.Fatalf("CreateMatch: %v", err)
	}
	if err := JoinMatch(cross(cur), id); err == nil {
		t.Fatal("creator joined their own match and got no error")
	}
}

func TestMatchFinishes(cur realm, t *testing.T) {
	resetState()
	randState = 7
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	testing.SetRealm(testing.NewUserRealm(alice))
	id, err := CreateMatch(cross(cur))
	if err != nil {
		t.Fatalf("CreateMatch: %v", err)
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	if err := JoinMatch(cross(cur), id); err != nil {
		t.Fatalf("JoinMatch: %v", err)
	}

	m := getMatch(id)
	thrown := 0
	for m.Status != StatusFinished && thrown < 300 {
		var thrower address
		if m.Turn == 0 {
			thrower = alice
		} else {
			thrower = bob
		}
		testing.SetRealm(testing.NewUserRealm(thrower))
		if _, err := ThrowDart(cross(cur), id, 20); err != nil {
			t.Fatalf("ThrowDart: %v", err)
		}
		thrown++
	}
	if m.Status != StatusFinished {
		t.Fatalf("match not finished after %d throws, scores %d-%d", thrown, m.Score1, m.Score2)
	}
	if m.Winner != alice && m.Winner != bob {
		t.Fatalf("winner %s is neither player", m.Winner.String())
	}
	winnerScore := m.Score1
	if m.Winner == bob {
		winnerScore = m.Score2
	}
	if winnerScore < WinScore {
		t.Fatalf("winner score %d, want at least %d", winnerScore, WinScore)
	}
	pa := findPlayer(alice)
	pb := findPlayer(bob)
	if pa.Played != 1 || pb.Played != 1 {
		t.Fatalf("played counts %d/%d, want 1/1", pa.Played, pb.Played)
	}
	if pa.Wins+pb.Wins != 1 {
		t.Fatalf("total wins %d, want 1", pa.Wins+pb.Wins)
	}
}

func TestSetName(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice")

	testing.SetRealm(testing.NewUserRealm(alice))
	if err := SetName(cross(cur), "Alice"); err != nil {
		t.Fatalf("SetName: %v", err)
	}
	if got := displayName(alice); got != "Alice" {
		t.Fatalf("displayName = %q, want Alice", got)
	}
	for _, bad := range []string{"", "this-name-is-way-too-long-for-the-board-123", "Bad!Name", "tab\tname"} {
		if err := SetName(cross(cur), bad); err == nil {
			t.Fatalf("name %q accepted, want error", bad)
		}
	}
}

func TestRender(cur realm, t *testing.T) {
	resetState()
	got := Render("")
	for _, want := range []string{"# Tavern Darts", "No players yet", "None. Call CreateMatch()", "No finished matches yet"} {
		if !strings.Contains(got, want) {
			t.Fatalf("empty render missing %q:\n%s", want, got)
		}
	}

	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))
	if _, err := CreateMatch(cross(cur)); err != nil {
		t.Fatalf("CreateMatch: %v", err)
	}
	if err := SetName(cross(cur), "Alice"); err != nil {
		t.Fatalf("SetName: %v", err)
	}
	got = Render("")
	for _, want := range []string{"Match #1", "Alice", "waiting for a challenger", "Leaderboard"} {
		if !strings.Contains(got, want) {
			t.Fatalf("render after CreateMatch missing %q:\n%s", want, got)
		}
	}
}
