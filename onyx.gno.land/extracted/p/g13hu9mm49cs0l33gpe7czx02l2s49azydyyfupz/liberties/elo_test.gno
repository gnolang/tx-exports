package liberties

import "testing"

func TestUpdateEloEqualRatingsWin(t *testing.T) {
	newBlack, newWhite := UpdateElo(1000, 1000, 1.0)
	if newBlack <= 1000 {
		t.Fatalf("winner's rating should rise, got %d", newBlack)
	}
	if newWhite >= 1000 {
		t.Fatalf("loser's rating should fall, got %d", newWhite)
	}
	// Equal starting ratings: the winner's gain and loser's loss should
	// be equal in magnitude (symmetric K-factor, zero rating gap).
	gain := newBlack - 1000
	loss := 1000 - newWhite
	if gain != loss {
		t.Fatalf("expected symmetric change, gained %d but lost %d", gain, loss)
	}
}

func TestUpdateEloDrawEqualRatingsUnchanged(t *testing.T) {
	newBlack, newWhite := UpdateElo(1200, 1200, 0.5)
	if newBlack != 1200 || newWhite != 1200 {
		t.Fatalf("expected no change on an equal-rating draw, got %d/%d", newBlack, newWhite)
	}
}

func TestUpdateEloUnderdogGainsMore(t *testing.T) {
	// A big underdog (rated 800) beating a strong favorite (rated 1600)
	// should gain much more than a win between two equally-rated players.
	underdogNew, favoriteNew := UpdateElo(800, 1600, 1.0)
	underdogGain := underdogNew - 800
	favoriteLoss := 1600 - favoriteNew

	equalNew, _ := UpdateElo(1000, 1000, 1.0)
	equalGain := equalNew - 1000

	if underdogGain <= equalGain {
		t.Fatalf("expected underdog upset gain (%d) > equal-rating gain (%d)", underdogGain, equalGain)
	}
	if favoriteLoss <= 0 {
		t.Fatalf("favorite should still lose rating despite the big gap, got loss=%d", favoriteLoss)
	}
}

func TestScoreFor(t *testing.T) {
	if ScoreFor("", alice) != 0.5 {
		t.Fatalf("empty winner should mean draw (0.5)")
	}
	if ScoreFor(alice, alice) != 1.0 {
		t.Fatalf("black winning should score 1.0 for black")
	}
	if ScoreFor(bob, alice) != 0.0 {
		t.Fatalf("white winning should score 0.0 for black")
	}
}
