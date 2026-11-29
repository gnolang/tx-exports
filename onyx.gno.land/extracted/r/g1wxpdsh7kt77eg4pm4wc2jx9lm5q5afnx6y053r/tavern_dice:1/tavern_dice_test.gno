package tavern_dice

import "testing"

// Two valid bech32 addresses used as test players.
const (
	playerA = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	playerB = address("g1us8428u2a5satrlxzagqqa5m6vmuze025anjlj")
)

func TestDeriveDiceDeterministic(t *testing.T) {
	d1a, d2a, _ := deriveDice(12345, 7, playerA, [32]byte{})
	d1b, d2b, _ := deriveDice(12345, 7, playerA, [32]byte{})
	if d1a != d1b || d2a != d2b {
		t.Fatalf("deriveDice not deterministic: (%d,%d) vs (%d,%d)", d1a, d2a, d1b, d2b)
	}
	if d1a < 1 || d1a > 6 || d2a < 1 || d2a > 6 {
		t.Fatalf("dice out of range: (%d,%d)", d1a, d2a)
	}
	// Different caller at the same height/seq should usually differ.
	// (Not asserted strictly: hash collisions are possible in theory.)
}

func TestDeriveDiceVaries(t *testing.T) {
	seen := make(map[int]bool)
	for seq := int64(1); seq <= 50; seq++ {
		d1, d2, _ := deriveDice(999, seq, playerA, [32]byte{})
		seen[d1+d2] = true
	}
	if len(seen) < 4 {
		t.Fatalf("dice sums do not vary enough across seq: only %d distinct sums", len(seen))
	}
}

func TestDeriveDiceChains(t *testing.T) {
	// Feeding the previous hash back in must change the next roll.
	_, _, next := deriveDice(100, 1, playerA, [32]byte{})
	d1a, d2a, _ := deriveDice(101, 2, playerA, next)
	d1b, d2b, _ := deriveDice(101, 2, playerA, [32]byte{})
	if d1a == d1b && d2a == d2b {
		t.Fatalf("prevHash chaining had no effect on the roll")
	}
}

func TestSettlePayout(t *testing.T) {
	cases := []struct {
		pred int
		sum  int
		bet  int64
		win  bool
		pay  int64
	}{
		{PredUnder, 2, 10000, true, 19000},
		{PredUnder, 6, 10000, true, 19000},
		{PredUnder, 7, 10000, false, 0},
		{PredUnder, 12, 10000, false, 0},
		{PredOver, 8, 10000, true, 19000},
		{PredOver, 12, 10000, true, 19000},
		{PredOver, 7, 10000, false, 0},
		{PredOver, 2, 10000, false, 0},
		{PredSeven, 7, 10000, true, 50000},
		{PredSeven, 6, 10000, false, 0},
		{PredSeven, 8, 10000, false, 0},
		{PredSeven, 7, 3000, true, 15000},
		{PredUnder, 5, 3333, true, 6332}, // 3333*19/10 = 6332 (int division)
	}
	for i, c := range cases {
		win, pay := settlePayout(c.pred, c.sum, c.bet)
		if win != c.win || pay != c.pay {
			t.Fatalf("case %d pred=%d sum=%d bet=%d: got win=%v pay=%d, want win=%v pay=%d",
				i, c.pred, c.sum, c.bet, win, pay, c.win, c.pay)
		}
	}
}

func TestMaxPayout(t *testing.T) {
	if got := maxPayout(PredUnder, 10000); got != 19000 {
		t.Fatalf("maxPayout under: got %d want 19000", got)
	}
	if got := maxPayout(PredOver, 10000); got != 19000 {
		t.Fatalf("maxPayout over: got %d want 19000", got)
	}
	if got := maxPayout(PredSeven, 10000); got != 50000 {
		t.Fatalf("maxPayout seven: got %d want 50000", got)
	}
}

func TestRefreshLeader(t *testing.T) {
	leaders = []Leader{}
	refreshLeader(playerA, PlayerStats{Bets: 2, Wagered: 10000, PaidOut: 5000})  // profit -5000
	refreshLeader(playerB, PlayerStats{Bets: 1, Wagered: 10000, PaidOut: 50000}) // profit +40000
	if len(leaders) != 2 {
		t.Fatalf("leaderboard length: got %d want 2", len(leaders))
	}
	if leaders[0].Player != playerB || leaders[0].Profit != 40000 {
		t.Fatalf("leaderboard top: got %v %d, want playerB 40000", leaders[0].Player, leaders[0].Profit)
	}
	// playerA improves and overtakes.
	refreshLeader(playerA, PlayerStats{Bets: 3, Wagered: 10000, PaidOut: 60000}) // profit +50000
	if leaders[0].Player != playerA || leaders[0].Profit != 50000 {
		t.Fatalf("leaderboard after update: got %v %d, want playerA 50000", leaders[0].Player, leaders[0].Profit)
	}
	if len(leaders) != 2 {
		t.Fatalf("leaderboard must not duplicate a player: len %d", len(leaders))
	}
}
