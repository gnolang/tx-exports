package taverndice

import (
	"strings"
	"testing"
)

var (
	alice = address("g16cezum2j6j0pu3zfzy8c4s0p5sevfqmywz4w0k")
	bob   = address("g15w6pklrj3c9g4nfu6xav0gdk2fr903g95t60ga")
	carol = address("g16hucg22xp3nvd95sr7qawwfs5hujwpelcx033j")
)

func resetHall() {
	patrons = map[address]*Patron{}
	patronList = nil
	recent = nil
	totalRolls = 0
}

func TestRegister(cur realm, t *testing.T) {
	resetHall()
	testing.SetRealm(testing.NewUserRealm(alice))

	msg := Register(cross(cur), "Alice")
	if !strings.Contains(msg, "Welcome") {
		t.Fatalf("unexpected register message: %q", msg)
	}
	if PatronCount() != 1 {
		t.Fatalf("expected 1 patron, got %d", PatronCount())
	}
	if patrons[alice].Name != "Alice" {
		t.Fatalf("expected name Alice, got %q", patrons[alice].Name)
	}

	// Updating the name must not create a second patron.
	Register(cross(cur), "Alice the Bold")
	if PatronCount() != 1 {
		t.Fatalf("rename created a duplicate patron: %d", PatronCount())
	}
	if patrons[alice].Name != "Alice the Bold" {
		t.Fatalf("rename failed, name is %q", patrons[alice].Name)
	}
}

func TestRollAutoRegisters(cur realm, t *testing.T) {
	resetHall()
	testing.SetRealm(testing.NewUserRealm(bob))

	msg := Roll(cross(cur))
	if !strings.Contains(msg, "rolled") {
		t.Fatalf("unexpected roll message: %q", msg)
	}
	p := patrons[bob]
	if p == nil {
		t.Fatalf("roller was not auto-registered")
	}
	if p.Games != 1 || TotalRolls() != 1 {
		t.Fatalf("expected 1 game / 1 total roll, got %d / %d", p.Games, TotalRolls())
	}
	if p.Score < 3 {
		t.Fatalf("score %d below the minimum possible roll (3)", p.Score)
	}
	if p.Best != p.Score {
		t.Fatalf("best roll %d should equal first score %d", p.Best, p.Score)
	}
	if len(recent) != 1 {
		t.Fatalf("recent feed should hold 1 entry, got %d", len(recent))
	}

	Roll(cross(cur))
	if p.Games != 2 || TotalRolls() != 2 {
		t.Fatalf("second roll not recorded: games %d, total %d", p.Games, TotalRolls())
	}
}

func TestLeaderboardOrder(t *testing.T) {
	resetHall()
	mk := func(a address, name string, score, games int) {
		p := &Patron{Addr: a, Name: name, Score: score, Games: games}
		patrons[a] = p
		patronList = append(patronList, p)
	}
	mk(alice, "Alice", 50, 5)
	mk(bob, "Bob", 120, 9)
	mk(carol, "Carol", 120, 3)

	board := sortedPatrons()
	if board[0].Name != "Carol" || board[1].Name != "Bob" || board[2].Name != "Alice" {
		t.Fatalf("wrong leaderboard order: %s, %s, %s", board[0].Name, board[1].Name, board[2].Name)
	}
}

func TestTitles(t *testing.T) {
	cases := map[int]string{
		0:   "New Face",
		39:  "New Face",
		40:  "Tavern Regular",
		100: "Dice Adept",
		250: "High Roller",
		500: "Tavern Legend",
	}
	for score, want := range cases {
		if got := TitleFor(score); got != want {
			t.Fatalf("TitleFor(%d) = %q, want %q", score, got, want)
		}
	}
}

func TestRollDieRange(t *testing.T) {
	seen := map[int]bool{}
	for seed := int64(0); seed < 600; seed++ {
		for stream := int64(1); stream <= 2; stream++ {
			d := rollDie(seed*31+7, stream)
			if d < 1 || d > 6 {
				t.Fatalf("die out of range: %d", d)
			}
			seen[d] = true
		}
	}
	if len(seen) != 6 {
		t.Fatalf("expected all 6 faces to appear, saw %d", len(seen))
	}
}

func TestRender(cur realm, t *testing.T) {
	resetHall()
	testing.SetRealm(testing.NewUserRealm(alice))
	Register(cross(cur), "Alice")
	Roll(cross(cur))

	hall := Render("")
	if !strings.Contains(hall, "Leaderboard") || !strings.Contains(hall, "Alice") {
		t.Fatalf("hall render missing leaderboard or patron:\n%s", hall)
	}
	card := Render("patron/" + alice.String())
	if !strings.Contains(card, "Alice") || !strings.Contains(card, "Score:") {
		t.Fatalf("patron card malformed:\n%s", card)
	}
	unknown := Render("patron/g1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq")
	if !strings.Contains(unknown, "Unknown patron") {
		t.Fatalf("unknown patron path should explain itself:\n%s", unknown)
	}
	full := Render("leaderboard")
	if !strings.Contains(full, "Alice") {
		t.Fatalf("full leaderboard missing patron:\n%s", full)
	}
}
