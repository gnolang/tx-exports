package liberties

import (
	"strings"
	"testing"

	engine "gno.land/p/g13hu9mm49cs0l33gpe7czx02l2s49azydyyfupz/liberties"
	"gno.land/p/nt/urequire/v0"
)

const (
	alice = address("g1alice0000000000000000000000000000000000")
	bob   = address("g1bob000000000000000000000000000000000000")
)

func TestOpenAndAcceptFlow(cur realm, t *testing.T) {
	testing.SetOriginCaller(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := OpenChallenge(cross(cur), 9)
	if id == "" {
		t.Fatal("expected a non-empty game id")
	}

	m := mustMatch(id)
	if m.Game.Status != engine.StatusOpen {
		t.Fatalf("expected open game, got %v", m.Game.Status)
	}
	if m.Game.Black != string(alice) {
		t.Fatalf("expected black to be alice, got %s", m.Game.Black)
	}

	testing.SetOriginCaller(bob)
	testing.SetRealm(testing.NewUserRealm(bob))
	AcceptChallenge(cross(cur), id)
	if m.Game.Status != engine.StatusActive {
		t.Fatalf("expected active after accept, got %v", m.Game.Status)
	}
	if m.Game.White != string(bob) {
		t.Fatalf("expected white to be bob, got %s", m.Game.White)
	}
}

func TestMoveAndPassReachLeaderboard(cur realm, t *testing.T) {
	testing.SetOriginCaller(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := ChallengePlayer(cross(cur), bob, 9)

	testing.SetOriginCaller(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	Move(cross(cur), id, 0, 0)

	testing.SetOriginCaller(bob)
	testing.SetRealm(testing.NewUserRealm(bob))
	Pass(cross(cur), id)

	testing.SetOriginCaller(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	Pass(cross(cur), id)

	m := mustMatch(id)
	if m.Game.Status != engine.StatusFinished {
		t.Fatalf("expected finished game, got %v", m.Game.Status)
	}

	// Alice (black) owns the whole board under area scoring with a lone
	// stone and no opposition: she should win, gain rating, and show up
	// above Bob on the leaderboard.
	aliceStat := players.Get(string(alice)).(*PlayerStat)
	bobStat := players.Get(string(bob)).(*PlayerStat)
	if aliceStat.Rating <= engine.StartingRating {
		t.Fatalf("expected alice's rating to increase, got %d", aliceStat.Rating)
	}
	if bobStat.Rating >= engine.StartingRating {
		t.Fatalf("expected bob's rating to decrease, got %d", bobStat.Rating)
	}
	if aliceStat.Wins != 1 || bobStat.Losses != 1 {
		t.Fatalf("expected a win/loss to be recorded, got alice.Wins=%d bob.Losses=%d", aliceStat.Wins, bobStat.Losses)
	}

	board := renderLeaderboard()
	aliceIdx := strings.Index(board, short(string(alice)))
	bobIdx := strings.Index(board, short(string(bob)))
	if aliceIdx == -1 || bobIdx == -1 {
		t.Fatalf("expected both players on the leaderboard:\n%s", board)
	}
	if aliceIdx > bobIdx {
		t.Fatalf("expected alice (higher rating) to be listed above bob")
	}
}

func TestChallengeSelfRejected(cur realm, t *testing.T) {
	testing.SetOriginCaller(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	urequire.AbortsContains(t, cur, "cannot challenge yourself", func() {
		ChallengePlayer(cross(cur), alice, 9)
	})
}

func TestRenderHomeAndGamePages(cur realm, t *testing.T) {
	testing.SetOriginCaller(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := OpenChallenge(cross(cur), 9)

	home := Render("")
	if !strings.Contains(home, id) {
		t.Fatalf("expected home page to list open game %s", id)
	}

	page := Render("game/" + id)
	if !strings.Contains(page, "Liberties board") {
		t.Fatalf("expected game page to embed the SVG board, got:\n%s", page)
	}

	notFound := Render("game/does-not-exist")
	if !strings.Contains(notFound, "not found") && !strings.Contains(notFound, "Not found") {
		t.Fatalf("expected a not-found message, got:\n%s", notFound)
	}
}
