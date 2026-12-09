package tavern_dice

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
	"time"
)

const realmPath = "gno.land/r/tavern-dice"

// Test addresses (valid bech32, hrp "g"). No real funds; test-only.
const (
	aliceStr = "g1zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3jptpnt"
	bobStr   = "g1yg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zauw8mu"
	ownerStr = "g1xvenxvenxvenxvenxvenxvenxvenxven0ze6ww"
)

var realmAddr = chain.PackageAddress(realmPath)

// resetState restores fresh realm state. gno test keeps state between test
// functions in one file, so every test starts from here. The owner is set
// explicitly because init()'s OriginCaller is empty under `gno test`.
func resetState() {
	owner = address(ownerStr)
	houseFunds = 0
	rollNonce = 0
	balances = make(map[address]int64)
	stats = make(map[address]*PlayerStats)
	recentRolls = make([]RollRecord, 0, maxRecent)
	totalGames = 0
	totalWagered = 0
	totalPaidOut = 0
}

// attachSend simulates coins attached to a call: it sets the OriginSend
// envelope and credits the realm's bank balance, mirroring what the chain
// does before entering a crossing function.
func attachSend(amount int64) {
	coins := chain.NewCoins(chain.NewCoin(denom, amount))
	testing.SetOriginSend(coins)
	testing.IssueCoins(realmAddr, coins)
}

func clearSend() {
	testing.SetOriginSend(nil)
	testing.SetOriginSpend(nil)
}

// fundHouse funds the house bankroll as the given user.
func fundHouse(cur realm, amount int64) {
	testing.SetRealm(testing.NewUserRealm(address(ownerStr)))
	attachSend(amount)
	FundHouse(cross(cur))
	clearSend()
}

// depositAs deposits amount ugnot as the given user.
func depositAs(cur realm, user string, amount int64) {
	testing.SetRealm(testing.NewUserRealm(address(user)))
	attachSend(amount)
	Deposit(cross(cur))
	clearSend()
}

// rollAs rolls bet ugnot on guess as the given user.
func rollAs(cur realm, user string, bet int64, guess int) (int, int64) {
	testing.SetRealm(testing.NewUserRealm(address(user)))
	dice, payout := Roll(cross(cur), bet, guess)
	return dice, payout
}

// bankBalance reads a real (simulated) bank balance for an address.
func bankBalance(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, denom)
}

func TestDepositAndWithdraw(cur realm, t *testing.T) {
	resetState()
	depositAs(cur, aliceStr, 10*gnotUnit)
	if got := Balance(address(aliceStr)); got != 10*gnotUnit {
		t.Errorf("balance after deposit: got %d, want %d", got, 10*gnotUnit)
	}
	if got := bankBalance(realmAddr); got != 10*gnotUnit {
		t.Errorf("realm bank after deposit: got %d, want %d", got, 10*gnotUnit)
	}
	// Withdraw half back to the player's own address.
	testing.SetRealm(testing.NewUserRealm(address(aliceStr)))
	Withdraw(cross(cur), 4*gnotUnit)
	if got := Balance(address(aliceStr)); got != 6*gnotUnit {
		t.Errorf("balance after withdraw: got %d, want %d", got, 6*gnotUnit)
	}
	if got := bankBalance(address(aliceStr)); got != 4*gnotUnit {
		t.Errorf("player bank after withdraw: got %d, want %d", got, 4*gnotUnit)
	}
	// Withdraw the rest with amount <= 0 (withdraw-all).
	testing.SetRealm(testing.NewUserRealm(address(aliceStr)))
	Withdraw(cross(cur), 0)
	if got := Balance(address(aliceStr)); got != 0 {
		t.Errorf("balance after withdraw-all: got %d, want 0", got)
	}
	if got := bankBalance(address(aliceStr)); got != 10*gnotUnit {
		t.Errorf("player bank after withdraw-all: got %d, want %d", got, 10*gnotUnit)
	}
}

func TestFundHouseAndMaxBet(cur realm, t *testing.T) {
	resetState()
	if got := MaxBet(); got != 0 {
		t.Errorf("MaxBet with empty house: got %d, want 0", got)
	}
	fundHouse(cur, 100*gnotUnit)
	if got := HouseFunds(); got != 100*gnotUnit {
		t.Errorf("house funds: got %d, want %d", got, 100*gnotUnit)
	}
	if got := MaxBet(); got != 2*gnotUnit {
		t.Errorf("MaxBet with 100 GNOT house: got %d, want %d", got, 2*gnotUnit)
	}
	// Only the keeper may withdraw house funds.
	testing.SetRealm(testing.NewUserRealm(address(ownerStr)))
	WithdrawHouse(cross(cur), 30*gnotUnit)
	if got := HouseFunds(); got != 70*gnotUnit {
		t.Errorf("house funds after keeper withdraw: got %d, want %d", got, 70*gnotUnit)
	}
	if got := bankBalance(address(ownerStr)); got != 30*gnotUnit {
		t.Errorf("keeper bank after withdraw: got %d, want %d", got, 30*gnotUnit)
	}
}

func TestWithdrawHouseRejectsNonKeeper(cur realm, t *testing.T) {
	resetState()
	fundHouse(cur, 100*gnotUnit)
	// SetRealm in the test frame (frame-scoped): the revive closure below
	// must only do the cross call, mirroring security_patterns_test.
	testing.SetRealm(testing.NewUserRealm(address(aliceStr)))
	if r := revive(func() { WithdrawHouse(cross(cur), 1*gnotUnit) }); r == nil {
		t.Error("expected panic, got none")
	}
}

// TestFullRound plays one complete round: fund the house, deposit, roll,
// and checks every balance and stat moves consistently with the outcome.
func TestFullRound(cur realm, t *testing.T) {
	resetState()
	fundHouse(cur, 100*gnotUnit)
	depositAs(cur, aliceStr, 10*gnotUnit)

	dice, payout := rollAs(cur, aliceStr, 2*gnotUnit, 3)
	if dice < 1 || dice > 6 {
		t.Fatalf("die out of range: %d", dice)
	}
	st := Stats(address(aliceStr))
	if st.Games != 1 || st.Wagered != 2*gnotUnit {
		t.Errorf("stats after 1 roll: %+v", st)
	}
	if len(RecentRolls()) != 1 {
		t.Fatalf("recent rolls: got %d, want 1", len(RecentRolls()))
	}
	r := RecentRolls()[0]
	if r.Dice != dice || r.Guess != 3 || r.Bet != 2*gnotUnit || r.Payout != payout {
		t.Errorf("recorded roll mismatch: %+v", r)
	}
	if dice == 3 {
		// Win: 5x payout, balance = 10 - 2 + 10 = 18 GNOT.
		if payout != 10*gnotUnit {
			t.Errorf("win payout: got %d, want %d", payout, 10*gnotUnit)
		}
		if got := Balance(address(aliceStr)); got != 18*gnotUnit {
			t.Errorf("balance after win: got %d, want %d", got, 18*gnotUnit)
		}
		if got := HouseFunds(); got != 90*gnotUnit {
			t.Errorf("house after win: got %d, want %d", got, 90*gnotUnit)
		}
		if st.Wins != 1 || st.Won != 10*gnotUnit {
			t.Errorf("win stats: %+v", st)
		}
	} else {
		// Loss: balance = 10 - 2 = 8 GNOT, bet goes to the house.
		if payout != 0 {
			t.Errorf("loss payout: got %d, want 0", payout)
		}
		if got := Balance(address(aliceStr)); got != 8*gnotUnit {
			t.Errorf("balance after loss: got %d, want %d", got, 8*gnotUnit)
		}
		if got := HouseFunds(); got != 102*gnotUnit {
			t.Errorf("house after loss: got %d, want %d", got, 102*gnotUnit)
		}
		if st.Wins != 0 || st.Won != 0 {
			t.Errorf("loss stats: %+v", st)
		}
	}
	if games, wagered, paid := Totals(); games != 1 || wagered != 2*gnotUnit || paid != payout {
		t.Errorf("totals: games=%d wagered=%d paid=%d", games, wagered, paid)
	}
}

// TestWinningRoll predicts the first die from the same inputs drawDice uses
// (fresh state => nonce 1, same block time, same caller) and proves the
// 5x win path end to end.
func TestWinningRoll(cur realm, t *testing.T) {
	resetState()
	fundHouse(cur, 100*gnotUnit)
	depositAs(cur, aliceStr, 10*gnotUnit)

	now := time.Now().Unix()
	seed := uint64(now)*2654435761 ^ uint64(1)*40503 ^ hashAddr(address(aliceStr))
	want := int(seed%6) + 1

	dice, payout := rollAs(cur, aliceStr, 2*gnotUnit, want)
	if dice != want {
		t.Fatalf("predicted die %d, got %d (block time may have moved)", want, dice)
	}
	if payout != 10*gnotUnit {
		t.Fatalf("win payout: got %d, want %d", payout, 10*gnotUnit)
	}
	if got := Balance(address(aliceStr)); got != 18*gnotUnit {
		t.Errorf("balance after predicted win: got %d, want %d", got, 18*gnotUnit)
	}
}

func TestRollValidation(cur realm, t *testing.T) {
	resetState()
	fundHouse(cur, 100*gnotUnit)
	depositAs(cur, aliceStr, 10*gnotUnit)

	// SetRealm in the test frame; each revive closure only does its cross
	// call (same pattern as security_patterns_test.gno in the gno repo).
	testing.SetRealm(testing.NewUserRealm(address(aliceStr)))
	if r := revive(func() { Roll(cross(cur), 2*gnotUnit, 7) }); r == nil {
		t.Error("guess 7: expected panic, got none")
	}
	if r := revive(func() { Roll(cross(cur), gnotUnit/2, 3) }); r == nil {
		t.Error("bet below minimum: expected panic, got none")
	}
	if r := revive(func() { Roll(cross(cur), 3*gnotUnit, 3) }); r == nil {
		t.Error("bet above MaxBet (2 GNOT): expected panic, got none")
	}
	testing.SetRealm(testing.NewUserRealm(address(bobStr)))
	if r := revive(func() { Roll(cross(cur), 1*gnotUnit, 3) }); r == nil {
		t.Error("bob with no balance: expected panic, got none")
	}
}

func TestDiceRange(cur realm, t *testing.T) {
	resetState()
	seen := make(map[int]bool)
	for i := 0; i < 60; i++ {
		d := drawDice(address(aliceStr))
		if d < 1 || d > 6 {
			t.Fatalf("die out of range: %d", d)
		}
		seen[d] = true
	}
	if len(seen) < 3 {
		t.Errorf("die looks stuck: only %d distinct faces in 60 draws", len(seen))
	}
}

func TestLeaderboard(cur realm, t *testing.T) {
	resetState()
	fundHouse(cur, 1000*gnotUnit)
	depositAs(cur, aliceStr, 50*gnotUnit)
	depositAs(cur, bobStr, 50*gnotUnit)
	for i := 0; i < 6; i++ {
		rollAs(cur, aliceStr, 1*gnotUnit, 1)
		rollAs(cur, bobStr, 1*gnotUnit, 1)
	}
	leaders := Leaderboard()
	if len(leaders) != 2 {
		t.Fatalf("leaderboard rows: got %d, want 2", len(leaders))
	}
	if leaders[0].Won < leaders[1].Won {
		t.Errorf("leaderboard not sorted by winnings: %+v", leaders)
	}
	for _, l := range leaders {
		if l.Net != l.Won-l.Wagered {
			t.Errorf("leaderboard net mismatch: %+v", l)
		}
		if l.Games != 6 || l.Wagered != 6*gnotUnit {
			t.Errorf("leaderboard games/wagered mismatch: %+v", l)
		}
	}
}

func TestRender(cur realm, t *testing.T) {
	resetState()
	fundHouse(cur, 100*gnotUnit)
	out := Render("")
	for _, want := range []string{"Tavern Dice", "House funds", "100.000000 GNOT", "Recent rolls", "Leaderboard"} {
		if !strings.Contains(out, want) {
			t.Errorf("render missing %q:\n%s", want, out)
		}
	}
}
