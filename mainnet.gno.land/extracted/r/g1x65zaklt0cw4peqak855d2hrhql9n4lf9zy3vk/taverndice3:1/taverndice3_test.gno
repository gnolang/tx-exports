package taverndice3

import (
	"encoding/hex"
	"strconv"
	"strings"
	"testing"

	"chain"
	"chain/banker"
)

var pkgAddr = chain.PackageAddress("gno.land/r/g1x65zaklt0cw4peqak855d2hrhql9n4lf9zy3vk/taverndice3")

func ugnotBalance(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, "ugnot")
}

// escrowStakes simulates the two stake payments landing at the realm
// address (in a live tx the -send envelope moves them; SetOriginSend only
// sets the envelope the payment check reads).
func escrowStakes(stake int64) {
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 2 * stake}})
}

func TestCommitRevealSettlesBanker(cur realm, t *testing.T) {
	challenger := chain.PackageAddress("gno.land/r/test/challenger1")
	opponent := chain.PackageAddress("gno.land/r/test/opponent1")
	stake := int64(1000)
	feeBefore := FeeJar()
	pkgBefore := ugnotBalance(pkgAddr)
	escrowStakes(stake)

	testing.SetRealm(testing.NewUserRealm(challenger))
	testing.SetOriginSend(chain.Coins{{"ugnot", stake}})
	id := OpenDuel(cross(cur), stake, CommitOf("alpha-secret"))

	testing.SetRealm(testing.NewUserRealm(opponent))
	testing.SetOriginSend(chain.Coins{{"ugnot", stake}})
	AcceptDuel(cross(cur), id, CommitOf("beta-secret"))

	testing.SetRealm(testing.NewUserRealm(challenger))
	Reveal(cross(cur), id, "alpha-secret")
	testing.SetRealm(testing.NewUserRealm(opponent))
	Reveal(cross(cur), id, "beta-secret")

	d := duels[id]
	if d.Status != StatusSettled {
		t.Fatal("duel should be settled after both reveals")
	}
	// Expected winner from the same roll derivation the realm uses.
	c := roll("alpha-secret", "beta-secret", "c")
	o := roll("alpha-secret", "beta-secret", "o")
	if c == o {
		if ugnotBalance(challenger) != stake || ugnotBalance(opponent) != stake {
			t.Fatalf("tie must refund both stakes: c=%d o=%d", ugnotBalance(challenger), ugnotBalance(opponent))
		}
		return
	}
	winner, loser := challenger, opponent
	if o > c {
		winner, loser = opponent, challenger
	}
	fee := 2 * stake / 100
	if got := ugnotBalance(winner); got != 2*stake-fee {
		t.Fatalf("winner balance: got %d want %d", got, 2*stake-fee)
	}
	if got := ugnotBalance(loser); got != 0 {
		t.Fatalf("loser balance: got %d want 0", got)
	}
	if got := ugnotBalance(pkgAddr); got != pkgBefore+fee {
		t.Fatalf("realm balance should retain only the fee: got %d want %d", got, pkgBefore+fee)
	}
	if FeeJar() != feeBefore+fee {
		t.Fatalf("fee jar: got %d want %d", FeeJar(), feeBefore+fee)
	}
	if d.Winner != winner {
		t.Fatalf("recorded winner mismatch")
	}
}

func TestRevealMismatchGate(cur realm, t *testing.T) {
	// The abort itself is covered by filetests/z1_reveal_mismatch_filetest.gno;
	// here we assert the commitment gate and untouched state.
	challenger := chain.PackageAddress("gno.land/r/test/challenger3")
	opponent := chain.PackageAddress("gno.land/r/test/opponent3")
	stake := int64(500)
	escrowStakes(stake)

	testing.SetRealm(testing.NewUserRealm(challenger))
	testing.SetOriginSend(chain.Coins{{"ugnot", stake}})
	id := OpenDuel(cross(cur), stake, CommitOf("real-secret"))

	testing.SetRealm(testing.NewUserRealm(opponent))
	testing.SetOriginSend(chain.Coins{{"ugnot", stake}})
	AcceptDuel(cross(cur), id, CommitOf("other-secret"))

	d := duels[id]
	if CommitOf("wrong-secret") == d.CommitO {
		t.Fatal("wrong secret must not match opponent commitment")
	}
	if CommitOf("other-secret") != d.CommitO {
		t.Fatal("right secret must match opponent commitment")
	}
	if d.RevealedO || d.Status != StatusMatched {
		t.Fatal("duel must remain matched with no reveal recorded")
	}
}

func TestTimeoutRevealerWins(cur realm, t *testing.T) {
	challenger := chain.PackageAddress("gno.land/r/test/challenger4")
	opponent := chain.PackageAddress("gno.land/r/test/opponent4")
	stake := int64(1000)
	escrowStakes(stake)
	feeBefore := FeeJar()
	pkgBefore := ugnotBalance(pkgAddr)

	testing.SetRealm(testing.NewUserRealm(challenger))
	testing.SetOriginSend(chain.Coins{{"ugnot", stake}})
	id := OpenDuel(cross(cur), stake, CommitOf("alpha-secret"))

	testing.SetRealm(testing.NewUserRealm(opponent))
	testing.SetOriginSend(chain.Coins{{"ugnot", stake}})
	AcceptDuel(cross(cur), id, CommitOf("beta-secret"))

	testing.SetRealm(testing.NewUserRealm(challenger))
	Reveal(cross(cur), id, "alpha-secret")

	d := duels[id]
	testing.SetHeight(d.Deadline + 1)
	ClaimTimeout(cross(cur), id)

	fee := 2 * stake / 100
	if d.Status != StatusSettled || d.Winner != challenger {
		t.Fatal("revealer must win on timeout")
	}
	if got := ugnotBalance(challenger); got != 2*stake-fee {
		t.Fatalf("revealer balance: got %d want %d", got, 2*stake-fee)
	}
	if got := ugnotBalance(opponent); got != 0 {
		t.Fatalf("silent opponent balance: got %d want 0", got)
	}
	if FeeJar() != feeBefore+fee {
		t.Fatalf("fee jar: got %d want %d", FeeJar(), feeBefore+fee)
	}
	if got := ugnotBalance(pkgAddr); got != pkgBefore-(2*stake-fee) {
		t.Fatalf("realm balance: got %d want %d", got, pkgBefore-(2*stake-fee))
	}
}

func TestTimeoutNeitherRefunds(cur realm, t *testing.T) {
	challenger := chain.PackageAddress("gno.land/r/test/challenger5")
	opponent := chain.PackageAddress("gno.land/r/test/opponent5")
	stake := int64(700)
	escrowStakes(stake)

	testing.SetRealm(testing.NewUserRealm(challenger))
	testing.SetOriginSend(chain.Coins{{"ugnot", stake}})
	id := OpenDuel(cross(cur), stake, CommitOf("alpha-secret"))

	testing.SetRealm(testing.NewUserRealm(opponent))
	testing.SetOriginSend(chain.Coins{{"ugnot", stake}})
	AcceptDuel(cross(cur), id, CommitOf("beta-secret"))

	d := duels[id]
	testing.SetHeight(d.Deadline + 1)
	ClaimTimeout(cross(cur), id)

	if d.Status != StatusSettled {
		t.Fatal("duel should be settled after timeout refund")
	}
	if got := ugnotBalance(challenger); got != stake {
		t.Fatalf("challenger refund: got %d want %d", got, stake)
	}
	if got := ugnotBalance(opponent); got != stake {
		t.Fatalf("opponent refund: got %d want %d", got, stake)
	}
}

func TestCancelOpenDuelRefunds(cur realm, t *testing.T) {
	challenger := chain.PackageAddress("gno.land/r/test/challenger6")
	stake := int64(300)
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", stake}})

	testing.SetRealm(testing.NewUserRealm(challenger))
	testing.SetOriginSend(chain.Coins{{"ugnot", stake}})
	id := OpenDuel(cross(cur), stake, CommitOf("alpha-secret"))

	CancelOpenDuel(cross(cur), id)
	if duels[id].Status != StatusSettled {
		t.Fatal("cancelled duel should be settled")
	}
	if got := ugnotBalance(challenger); got != stake {
		t.Fatalf("cancel refund: got %d want %d", got, stake)
	}
}

func TestNeitherSecretAloneDeterminesRoll(cur realm, t *testing.T) {
	// Same challenger secret, different opponent secrets must be able to
	// change the challenger's roll — the fairness property.
	base := roll("fixed-c", "opp-0", "c")
	changed := false
	for _, opp := range []string{"opp-1", "opp-2", "opp-3", "opp-4", "opp-5", "opp-6", "opp-7", "opp-8"} {
		if roll("fixed-c", opp, "c") != base {
			changed = true
		}
	}
	if !changed {
		t.Fatal("opponent secret should influence challenger roll")
	}
}

// ---- House table tests ----

func fundBankrollForTest(cur realm, amount int64) {
	if len(owner) == 0 {
		// Test harness runs init without a previous realm; claim
		// ownership the way a deployer would verify it after deploy.
		testing.SetRealm(testing.NewUserRealm(chain.PackageAddress("gno.land/r/test/houseowner")))
		InitOwner(cross(cur))
	}
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", amount}})
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(chain.Coins{{"ugnot", amount}})
	FundBankroll(cross(cur))
}

func openRoundForTest(cur realm, houseSecret string) int {
	testing.SetRealm(testing.NewUserRealm(owner))
	return HouseCommit(cross(cur), CommitOf(houseSecret))
}

func placeHouseBet(cur realm, player address, roundID int, betType int, stake int64, secret string) int {
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", stake}})
	testing.SetRealm(testing.NewUserRealm(player))
	testing.SetOriginSend(chain.Coins{{"ugnot", stake}})
	return HouseBet(cross(cur), roundID, betType, stake, CommitOf(secret))
}

// findPlayerSecret searches deterministic player secrets whose roll
// against the house secret (for the next bet id) satisfies want.
func findPlayerSecret(houseSecret string, roundID int, want func(int) bool) string {
	for i := 0; ; i++ {
		s := "player-secret-" + strconv.Itoa(i)
		if want(houseRoll(houseSecret, s, roundID, nextBetID)) {
			return s
		}
	}
}

func TestHouseWinPaysOutConserves(cur realm, t *testing.T) {
	player := chain.PackageAddress("gno.land/r/test/houseplayer1")
	stake := int64(1000)
	bankrollBefore := bankroll
	pkgBefore := ugnotBalance(pkgAddr)

	fundBankrollForTest(cur, 100000)
	roundID := openRoundForTest(cur, "house-secret-w")
	secret := findPlayerSecret("house-secret-w", roundID, func(r int) bool { return r >= 8 })
	betID := placeHouseBet(cur, player, roundID, int(BetHigh), stake, secret)
	if reserved != 1300 {
		t.Fatalf("reserved after bet: got %d want 1300", reserved)
	}

	r := rounds[roundID]
	testing.SetHeight(r.BetDeadline + 1)
	// House reveals first; the player's reveal settles the bet.
	testing.SetRealm(testing.NewUserRealm(owner))
	HouseReveal(cross(cur), roundID, "house-secret-w")
	testing.SetRealm(testing.NewUserRealm(player))
	PlayerReveal(cross(cur), betID, secret)

	b := bets[betID]
	if !b.Resolved || !b.Won || b.Roll < 8 {
		t.Fatalf("bet should be a resolved win: %+v", b)
	}
	if got := ugnotBalance(player); got != 2300 {
		t.Fatalf("winner balance: got %d want 2300", got)
	}
	if bankroll != bankrollBefore+100000-1300 {
		t.Fatalf("bankroll: got %d want %d", bankroll, bankrollBefore+100000-1300)
	}
	if reserved != 0 {
		t.Fatalf("reserved after settle: got %d want 0", reserved)
	}
	if got := ugnotBalance(pkgAddr); got != pkgBefore+100000+stake-2300 {
		t.Fatalf("realm balance conservation: got %d want %d", got, pkgBefore+100000+stake-2300)
	}
	if !r.Finalized || activeRoundID != 0 {
		t.Fatal("round should finalize once every bet is resolved")
	}
}

func TestHouseLoseKeepsStake(cur realm, t *testing.T) {
	player := chain.PackageAddress("gno.land/r/test/houseplayer2")
	stake := int64(1000)
	bankrollBefore := bankroll
	pkgBefore := ugnotBalance(pkgAddr)

	fundBankrollForTest(cur, 100000)
	roundID := openRoundForTest(cur, "house-secret-l")
	secret := findPlayerSecret("house-secret-l", roundID, func(r int) bool { return r <= 6 })
	betID := placeHouseBet(cur, player, roundID, int(BetHigh), stake, secret)

	r := rounds[roundID]
	testing.SetHeight(r.BetDeadline + 1)
	// Player reveals first; the house reveal settles the bet.
	testing.SetRealm(testing.NewUserRealm(player))
	PlayerReveal(cross(cur), betID, secret)
	testing.SetRealm(testing.NewUserRealm(owner))
	HouseReveal(cross(cur), roundID, "house-secret-l")

	b := bets[betID]
	if !b.Resolved || b.Won || b.Roll > 6 {
		t.Fatalf("bet should be a resolved loss: %+v", b)
	}
	if got := ugnotBalance(player); got != 0 {
		t.Fatalf("loser balance: got %d want 0", got)
	}
	if bankroll != bankrollBefore+100000+stake {
		t.Fatalf("bankroll: got %d want %d", bankroll, bankrollBefore+100000+stake)
	}
	if reserved != 0 {
		t.Fatalf("reserved after settle: got %d want 0", reserved)
	}
	if got := ugnotBalance(pkgAddr); got != pkgBefore+100000+stake {
		t.Fatalf("realm balance conservation: got %d want %d", got, pkgBefore+100000+stake)
	}
	if !r.Finalized {
		t.Fatal("round should finalize after settlement")
	}
}

func TestHouseNonRevealAutoWin(cur realm, t *testing.T) {
	player := chain.PackageAddress("gno.land/r/test/houseplayer3")
	third := chain.PackageAddress("gno.land/r/test/houseplayer3b")
	stake := int64(1000)
	bankrollBefore := bankroll

	fundBankrollForTest(cur, 100000)
	roundID := openRoundForTest(cur, "house-secret-a")
	// Pick a secret pair that would LOSE on the roll: auto-win must
	// pay in full anyway, proving the house cannot abort its way out.
	secret := findPlayerSecret("house-secret-a", roundID, func(r int) bool { return r <= 6 })
	betID := placeHouseBet(cur, player, roundID, int(BetHigh), stake, secret)

	r := rounds[roundID]
	testing.SetHeight(r.BetDeadline + 1)
	testing.SetRealm(testing.NewUserRealm(player))
	PlayerReveal(cross(cur), betID, secret)

	testing.SetHeight(r.RevealDeadline + 1)
	testing.SetRealm(testing.NewUserRealm(third))
	ClaimHouseTimeout(cross(cur), roundID)

	b := bets[betID]
	if !b.Resolved || !b.Won {
		t.Fatalf("revealed bet must auto-win on house non-reveal: %+v", b)
	}
	if got := ugnotBalance(player); got != 2300 {
		t.Fatalf("auto-win payout: got %d want 2300", got)
	}
	if bankroll != bankrollBefore+100000-1300 {
		t.Fatalf("bankroll: got %d want %d", bankroll, bankrollBefore+100000-1300)
	}
	if reserved != 0 {
		t.Fatalf("reserved after auto-win: got %d want 0", reserved)
	}
	if !r.Defaulted || !r.Finalized || activeRoundID != 0 {
		t.Fatal("round should be defaulted and finalized")
	}
}

func TestHouseDoubleNonRevealRefunds(cur realm, t *testing.T) {
	player := chain.PackageAddress("gno.land/r/test/houseplayer4")
	stake := int64(1000)
	bankrollBefore := bankroll

	fundBankrollForTest(cur, 100000)
	roundID := openRoundForTest(cur, "house-secret-r")
	betID := placeHouseBet(cur, player, roundID, int(BetSeven), stake, "never-revealed")

	r := rounds[roundID]
	testing.SetHeight(r.RevealDeadline + 1)
	ClaimHouseTimeout(cross(cur), roundID)

	b := bets[betID]
	if !b.Resolved || b.Won || b.Payout != stake {
		t.Fatalf("unrevealed bet must refund on house default: %+v", b)
	}
	if got := ugnotBalance(player); got != stake {
		t.Fatalf("refund balance: got %d want %d", got, stake)
	}
	if bankroll != bankrollBefore+100000 {
		t.Fatalf("bankroll must be untouched by a refund: got %d want %d", bankroll, bankrollBefore+100000)
	}
	if reserved != 0 {
		t.Fatalf("reserved after refund: got %d want 0", reserved)
	}
}

func TestHouseUnrevealedForfeitsAfterHouseReveal(cur realm, t *testing.T) {
	player := chain.PackageAddress("gno.land/r/test/houseplayer5")
	stake := int64(1000)
	bankrollBefore := bankroll

	fundBankrollForTest(cur, 100000)
	roundID := openRoundForTest(cur, "house-secret-f")
	betID := placeHouseBet(cur, player, roundID, int(BetLow), stake, "withheld-secret")

	r := rounds[roundID]
	testing.SetHeight(r.BetDeadline + 1)
	testing.SetRealm(testing.NewUserRealm(owner))
	HouseReveal(cross(cur), roundID, "house-secret-f")
	if r.Finalized {
		t.Fatal("round must not finalize while a bet is unrevealed")
	}

	testing.SetHeight(r.RevealDeadline + 1)
	SettleHouseRound(cross(cur), roundID)

	b := bets[betID]
	if !b.Resolved || b.Won || b.Payout != 0 {
		t.Fatalf("withheld reveal must forfeit: %+v", b)
	}
	if got := ugnotBalance(player); got != 0 {
		t.Fatalf("forfeiting player balance: got %d want 0", got)
	}
	if bankroll != bankrollBefore+100000+stake {
		t.Fatalf("bankroll: got %d want %d", bankroll, bankrollBefore+100000+stake)
	}
	if reserved != 0 || !r.Finalized {
		t.Fatal("round should be finalized with no reservation left")
	}
}

func TestHouseCapBoundaryAndWithdrawRespectsReserved(cur realm, t *testing.T) {
	player := chain.PackageAddress("gno.land/r/test/houseplayer6")
	stake := int64(1000) // Seven liability 4700; cap needs bankroll-reserved >= 18800
	// The harness resets coin balances per test but realm vars persist;
	// reset the accounting baseline so the cap boundary is exact.
	bankroll = 0
	reserved = 0
	pkgBefore := ugnotBalance(pkgAddr)
	ownerBefore := ugnotBalance(owner)

	fundBankrollForTest(cur, 18800)
	roundID := openRoundForTest(cur, "house-secret-c")
	// Boundary: liability*4 == unreserved bankroll must be accepted.
	secret := findPlayerSecret("house-secret-c", roundID, func(r int) bool { return r != 7 })
	betID := placeHouseBet(cur, player, roundID, int(BetSeven), stake, secret)
	if reserved != 4700 {
		t.Fatalf("reserved after Seven bet: got %d want 4700", reserved)
	}

	// Withdraw everything not reserved; the reserved 4700 must stay.
	testing.SetRealm(testing.NewUserRealm(owner))
	WithdrawBankroll(cross(cur), 18800-4700)
	if bankroll != 4700 {
		t.Fatalf("bankroll after withdraw: got %d want 4700", bankroll)
	}
	if got := ugnotBalance(owner); got != ownerBefore+18800-4700 {
		t.Fatalf("owner balance after withdraw: got %d want %d", got, ownerBefore+18800-4700)
	}

	r := rounds[roundID]
	testing.SetHeight(r.BetDeadline + 1)
	testing.SetRealm(testing.NewUserRealm(player))
	PlayerReveal(cross(cur), betID, secret)
	testing.SetRealm(testing.NewUserRealm(owner))
	HouseReveal(cross(cur), roundID, "house-secret-c")

	if bets[betID].Won {
		t.Fatal("test setup: Seven bet must lose with roll != 7")
	}
	if bankroll != 4700+stake {
		t.Fatalf("bankroll after losing settle: got %d want %d", bankroll, 4700+stake)
	}
	if got := ugnotBalance(pkgAddr); got != pkgBefore+18800+stake-(18800-4700) {
		t.Fatalf("realm balance conservation: got %d want %d", got, pkgBefore+18800+stake-(18800-4700))
	}
	if reserved != 0 || !r.Finalized {
		t.Fatal("round should be finalized with no reservation left")
	}
}

func TestHouseRollNeedsBothSecrets(cur realm, t *testing.T) {
	// Fixed house secret, varying player secrets must be able to
	// change the roll; fixed secrets, varying bet ids must too.
	base := houseRoll("fixed-h", "p-0", 1, 1)
	changed := false
	for _, p := range []string{"p-1", "p-2", "p-3", "p-4", "p-5", "p-6", "p-7", "p-8"} {
		if houseRoll("fixed-h", p, 1, 1) != base {
			changed = true
		}
	}
	if !changed {
		t.Fatal("player secret should influence the roll")
	}
	changed = false
	for _, id := range []int{2, 3, 4, 5, 6, 7, 8, 9} {
		if houseRoll("fixed-h", "p-0", 1, id) != base {
			changed = true
		}
	}
	if !changed {
		t.Fatal("bet id should influence the roll")
	}
}

// ---- P2 hardening: reveal flags + empty-secret commitment rejection ----

func TestRevealFlagsPvP(cur realm, t *testing.T) {
	challenger := chain.PackageAddress("gno.land/r/test/challenger-p2")
	opponent := chain.PackageAddress("gno.land/r/test/opponent-p2")
	stake := int64(700)
	escrowStakes(stake)

	testing.SetRealm(testing.NewUserRealm(challenger))
	testing.SetOriginSend(chain.Coins{{"ugnot", stake}})
	id := OpenDuel(cross(cur), stake, CommitOf("p2-alpha"))

	testing.SetRealm(testing.NewUserRealm(opponent))
	testing.SetOriginSend(chain.Coins{{"ugnot", stake}})
	AcceptDuel(cross(cur), id, CommitOf("p2-beta"))

	d := duels[id]
	if d.RevealedC || d.RevealedO {
		t.Fatal("no reveal flags may be set before any reveal")
	}

	testing.SetRealm(testing.NewUserRealm(challenger))
	Reveal(cross(cur), id, "p2-alpha")
	if !d.RevealedC || d.RevealedO {
		t.Fatal("challenger reveal must set only RevealedC")
	}
	if d.Status != StatusMatched {
		t.Fatal("duel must stay matched until both sides reveal")
	}

	testing.SetRealm(testing.NewUserRealm(opponent))
	Reveal(cross(cur), id, "p2-beta")
	if !d.RevealedC || !d.RevealedO {
		t.Fatal("both reveal flags must be set after both reveals")
	}
	if d.Status != StatusSettled {
		t.Fatal("duel must settle when both reveal flags are set")
	}
}

func TestRevealFlagsHousePlayerFirst(cur realm, t *testing.T) {
	player := chain.PackageAddress("gno.land/r/test/houseplayer-p2a")
	stake := int64(1000)

	fundBankrollForTest(cur, 100000)
	roundID := openRoundForTest(cur, "house-secret-p2a")
	betID := placeHouseBet(cur, player, roundID, int(BetHigh), stake, "player-secret-p2a")

	r := rounds[roundID]
	b := bets[betID]
	if r.HouseRevealed || b.PlayerRevealed {
		t.Fatal("no reveal flags may be set before any reveal")
	}
	reservedBefore := reserved

	testing.SetHeight(r.BetDeadline + 1)
	testing.SetRealm(testing.NewUserRealm(player))
	PlayerReveal(cross(cur), betID, "player-secret-p2a")
	if !b.PlayerRevealed || r.HouseRevealed {
		t.Fatal("player reveal must set only PlayerRevealed")
	}
	if b.Resolved {
		t.Fatal("bet must stay unresolved until the house reveals")
	}
	if reserved != reservedBefore {
		t.Fatalf("reserved must not move on player reveal: got %d want %d", reserved, reservedBefore)
	}

	testing.SetRealm(testing.NewUserRealm(owner))
	HouseReveal(cross(cur), roundID, "house-secret-p2a")
	if !r.HouseRevealed {
		t.Fatal("house reveal must set HouseRevealed")
	}
	if !b.Resolved {
		t.Fatal("house reveal must settle revealed bets")
	}
	if reserved != 0 {
		t.Fatalf("reserved after settle: got %d want 0", reserved)
	}
}

func TestRevealFlagsHouseHouseFirst(cur realm, t *testing.T) {
	player := chain.PackageAddress("gno.land/r/test/houseplayer-p2b")
	stake := int64(1000)

	fundBankrollForTest(cur, 100000)
	roundID := openRoundForTest(cur, "house-secret-p2b")
	betID := placeHouseBet(cur, player, roundID, int(BetLow), stake, "player-secret-p2b")

	r := rounds[roundID]
	b := bets[betID]
	testing.SetHeight(r.BetDeadline + 1)
	testing.SetRealm(testing.NewUserRealm(owner))
	HouseReveal(cross(cur), roundID, "house-secret-p2b")
	if !r.HouseRevealed || b.PlayerRevealed {
		t.Fatal("house reveal must set only HouseRevealed")
	}
	if b.Resolved {
		t.Fatal("bet must stay unresolved until the player reveals")
	}

	testing.SetRealm(testing.NewUserRealm(player))
	PlayerReveal(cross(cur), betID, "player-secret-p2b")
	if !b.PlayerRevealed || !b.Resolved {
		t.Fatal("player reveal after house reveal must settle the bet")
	}
	if reserved != 0 {
		t.Fatalf("reserved after settle: got %d want 0", reserved)
	}
}

// ---- P1 hardening: complementary reveal deadlines ----

func TestPvPRevealAtDeadlineSettles(cur realm, t *testing.T) {
	challenger := chain.PackageAddress("gno.land/r/test/challenger-p1")
	opponent := chain.PackageAddress("gno.land/r/test/opponent-p1")
	stake := int64(600)
	escrowStakes(stake)

	testing.SetRealm(testing.NewUserRealm(challenger))
	testing.SetOriginSend(chain.Coins{{"ugnot", stake}})
	id := OpenDuel(cross(cur), stake, CommitOf("p1-alpha"))

	testing.SetRealm(testing.NewUserRealm(opponent))
	testing.SetOriginSend(chain.Coins{{"ugnot", stake}})
	AcceptDuel(cross(cur), id, CommitOf("p1-beta"))

	d := duels[id]
	testing.SetHeight(d.Deadline)
	testing.SetRealm(testing.NewUserRealm(challenger))
	Reveal(cross(cur), id, "p1-alpha")
	testing.SetRealm(testing.NewUserRealm(opponent))
	Reveal(cross(cur), id, "p1-beta")
	if d.Status != StatusSettled {
		t.Fatal("reveals exactly at the deadline must settle the duel")
	}
}

func TestPvPTimeoutAfterDeadlinePaysRevealer(cur realm, t *testing.T) {
	challenger := chain.PackageAddress("gno.land/r/test/challenger-p1b")
	opponent := chain.PackageAddress("gno.land/r/test/opponent-p1b")
	thirdParty := chain.PackageAddress("gno.land/r/test/thirdparty-p1b")
	stake := int64(800)
	escrowStakes(stake)

	testing.SetRealm(testing.NewUserRealm(challenger))
	testing.SetOriginSend(chain.Coins{{"ugnot", stake}})
	id := OpenDuel(cross(cur), stake, CommitOf("p1b-alpha"))

	testing.SetRealm(testing.NewUserRealm(opponent))
	testing.SetOriginSend(chain.Coins{{"ugnot", stake}})
	AcceptDuel(cross(cur), id, CommitOf("p1b-beta"))

	testing.SetRealm(testing.NewUserRealm(challenger))
	Reveal(cross(cur), id, "p1b-alpha")

	d := duels[id]
	testing.SetHeight(d.Deadline + 1)
	// A third party may trigger the timeout; the pot still goes to the
	// duelist who revealed.
	testing.SetRealm(testing.NewUserRealm(thirdParty))
	ClaimTimeout(cross(cur), id)

	fee := 2 * stake / 100
	if got := ugnotBalance(challenger); got != 2*stake-fee {
		t.Fatalf("revealer balance: got %d want %d", got, 2*stake-fee)
	}
	if got := ugnotBalance(opponent); got != 0 {
		t.Fatalf("silent opponent balance: got %d want 0", got)
	}
	if d.Status != StatusSettled || d.Winner != challenger {
		t.Fatal("timeout must settle the duel for the revealer")
	}
}

func TestHouseRevealAtDeadlineSettles(cur realm, t *testing.T) {
	player := chain.PackageAddress("gno.land/r/test/houseplayer-p1a")
	stake := int64(1000)

	fundBankrollForTest(cur, 100000)
	roundID := openRoundForTest(cur, "house-secret-p1a")
	betID := placeHouseBet(cur, player, roundID, int(BetHigh), stake, "player-secret-p1a")

	r := rounds[roundID]
	b := bets[betID]
	testing.SetRealm(testing.NewUserRealm(player))
	PlayerReveal(cross(cur), betID, "player-secret-p1a")

	testing.SetHeight(r.RevealDeadline)
	testing.SetRealm(testing.NewUserRealm(owner))
	HouseReveal(cross(cur), roundID, "house-secret-p1a")
	if !r.HouseRevealed {
		t.Fatal("house reveal exactly at the deadline must succeed")
	}
	if !b.Resolved {
		t.Fatal("house reveal at the deadline must settle revealed bets")
	}
	if reserved != 0 {
		t.Fatalf("reserved after settle: got %d want 0", reserved)
	}
}

func TestHouseTimeoutAfterDeadlinePays(cur realm, t *testing.T) {
	revealer := chain.PackageAddress("gno.land/r/test/houseplayer-p1b")
	silent := chain.PackageAddress("gno.land/r/test/houseplayer-p1c")
	stake := int64(1000)
	bankrollBefore := bankroll

	fundBankrollForTest(cur, 100000)
	roundID := openRoundForTest(cur, "house-secret-p1b")
	revealedBet := placeHouseBet(cur, revealer, roundID, int(BetHigh), stake, "player-secret-p1b")
	silentBet := placeHouseBet(cur, silent, roundID, int(BetLow), stake, "player-secret-p1c")

	r := rounds[roundID]
	testing.SetRealm(testing.NewUserRealm(revealer))
	PlayerReveal(cross(cur), revealedBet, "player-secret-p1b")

	// House never reveals; after the deadline the timeout path is the
	// only settlement route.
	testing.SetHeight(r.RevealDeadline + 1)
	testing.SetRealm(testing.NewUserRealm(silent))
	ClaimHouseTimeout(cross(cur), roundID)

	rb := bets[revealedBet]
	sb := bets[silentBet]
	if !rb.Resolved || !rb.Won || rb.Payout != 2300 {
		t.Fatalf("revealed bet must win full payout: %+v", rb)
	}
	if got := ugnotBalance(revealer); got != 2300 {
		t.Fatalf("revealer balance: got %d want 2300", got)
	}
	if !sb.Resolved || sb.Won || sb.Payout != stake {
		t.Fatalf("unrevealed bet must refund its stake: %+v", sb)
	}
	if got := ugnotBalance(silent); got != stake {
		t.Fatalf("silent player balance: got %d want %d", got, stake)
	}
	if bankroll != bankrollBefore+100000-1300 {
		t.Fatalf("bankroll: got %d want %d", bankroll, bankrollBefore+100000-1300)
	}
	if reserved != 0 {
		t.Fatalf("reserved after timeout: got %d want 0", reserved)
	}
	if !r.Defaulted || !r.Finalized {
		t.Fatal("round must be defaulted and finalized after house timeout")
	}
}

func TestPlayerRevealAtDeadline(cur realm, t *testing.T) {
	player := chain.PackageAddress("gno.land/r/test/houseplayer-p1d")
	stake := int64(1000)

	fundBankrollForTest(cur, 100000)
	roundID := openRoundForTest(cur, "house-secret-p1d")
	betID := placeHouseBet(cur, player, roundID, int(BetSeven), stake, "player-secret-p1d")

	r := rounds[roundID]
	b := bets[betID]
	testing.SetHeight(r.RevealDeadline)
	testing.SetRealm(testing.NewUserRealm(player))
	PlayerReveal(cross(cur), betID, "player-secret-p1d")
	if !b.PlayerRevealed {
		t.Fatal("player reveal exactly at the deadline must succeed")
	}
	// Complete the round so no active round leaks into later tests.
	testing.SetRealm(testing.NewUserRealm(owner))
	HouseReveal(cross(cur), roundID, "house-secret-p1d")
	if !b.Resolved || !r.Finalized {
		t.Fatal("round must finalize after both reveals")
	}
}

func TestHouseSettleRoundForfeitsAfterDeadline(cur realm, t *testing.T) {
	revealer := chain.PackageAddress("gno.land/r/test/houseplayer-p1e")
	silent := chain.PackageAddress("gno.land/r/test/houseplayer-p1f")
	stake := int64(1000)
	bankrollBefore := bankroll

	fundBankrollForTest(cur, 100000)
	roundID := openRoundForTest(cur, "house-secret-p1e")
	secret := findPlayerSecret("house-secret-p1e", roundID, func(r int) bool { return r >= 8 })
	revealedBet := placeHouseBet(cur, revealer, roundID, int(BetHigh), stake, secret)
	silentBet := placeHouseBet(cur, silent, roundID, int(BetLow), stake, "player-secret-p1f")

	r := rounds[roundID]
	testing.SetRealm(testing.NewUserRealm(revealer))
	PlayerReveal(cross(cur), revealedBet, secret)

	// House reveals on time (exactly at the deadline); the silent bet
	// forfeits via SettleHouseRound one block later.
	testing.SetHeight(r.RevealDeadline)
	testing.SetRealm(testing.NewUserRealm(owner))
	HouseReveal(cross(cur), roundID, "house-secret-p1e")

	testing.SetHeight(r.RevealDeadline + 1)
	testing.SetRealm(testing.NewUserRealm(revealer))
	SettleHouseRound(cross(cur), roundID)

	sb := bets[silentBet]
	if !sb.Resolved || sb.Won || sb.Payout != 0 {
		t.Fatalf("silent bet must forfeit after house reveal: %+v", sb)
	}
	if got := ugnotBalance(silent); got != 0 {
		t.Fatalf("silent player balance: got %d want 0", got)
	}
	// Bankroll: +100000 funding, -1300 winner profit, +1000 forfeited stake.
	if bankroll != bankrollBefore+100000-1300+stake {
		t.Fatalf("bankroll: got %d want %d", bankroll, bankrollBefore+100000-1300+stake)
	}
	if reserved != 0 {
		t.Fatalf("reserved after forfeit: got %d want 0", reserved)
	}
	if !r.Finalized || r.Defaulted {
		t.Fatal("round must finalize without default after on-time house reveal")
	}
}

// ---- P3 hardening: rejection sampling + injective hash encoding ----

func TestDiceDeterminism(cur realm, t *testing.T) {
	for i := 0; i < 100; i++ {
		a1, a2 := diceStream(encField(encField([]byte("taverndice/roll/v2"), "det-c"), "det-o"))
		b1, b2 := diceStream(encField(encField([]byte("taverndice/roll/v2"), "det-c"), "det-o"))
		if a1 != b1 || a2 != b2 {
			t.Fatalf("diceStream must be deterministic: (%d,%d) vs (%d,%d)", a1, a2, b1, b2)
		}
		if roll("det-c", "det-o", "c") != roll("det-c", "det-o", "c") {
			t.Fatal("roll must be deterministic")
		}
		if houseRoll("det-h", "det-p", 7, 9) != houseRoll("det-h", "det-p", 7, 9) {
			t.Fatal("houseRoll must be deterministic")
		}
	}
}

func TestDiceRange(cur realm, t *testing.T) {
	for i := 0; i < 2000; i++ {
		s := "range-" + strconv.Itoa(i)
		d1, d2 := diceStream(encField([]byte("taverndice/roll/v2"), s))
		if d1 < 1 || d1 > 6 || d2 < 1 || d2 > 6 {
			t.Fatalf("die out of range 1..6: (%d,%d) for %s", d1, d2, s)
		}
		sum := roll(s, "range-opp", "c")
		if sum < 2 || sum > 12 {
			t.Fatalf("roll sum out of range 2..12: %d for %s", sum, s)
		}
		hs := houseRoll("range-h", s, i, i+1)
		if hs < 2 || hs > 12 {
			t.Fatalf("houseRoll sum out of range 2..12: %d for %s", hs, s)
		}
	}
}

func TestDiceDistribution(cur realm, t *testing.T) {
	// 3000 streams = 6000 dice. Expected 1000 per face, sigma ~29;
	// tolerance +-175 is ~6 sigma. Sum 7 expected 500 (sigma ~20,
	// tolerance +-120); sum 2 expected ~83 (sigma ~9, range 30..140).
	// Secrets are fixed strings, so the sample is reproducible.
	var faces [7]int
	var sums [13]int
	for i := 0; i < 3000; i++ {
		s := "dist-" + strconv.Itoa(i)
		d1, d2 := diceStream(encField(encField([]byte("taverndice/roll/v2"), s), "dist-opp"))
		faces[d1]++
		faces[d2]++
		sums[d1+d2]++
	}
	for f := 1; f <= 6; f++ {
		if faces[f] < 825 || faces[f] > 1175 {
			t.Fatalf("face %d count %d outside [825,1175] (expected ~1000)", f, faces[f])
		}
	}
	if sums[7] < 380 || sums[7] > 620 {
		t.Fatalf("sum 7 count %d outside [380,620] (expected ~500)", sums[7])
	}
	if sums[2] < 30 || sums[2] > 140 {
		t.Fatalf("sum 2 count %d outside [30,140] (expected ~83)", sums[2])
	}
	if sums[12] < 30 || sums[12] > 140 {
		t.Fatalf("sum 12 count %d outside [30,140] (expected ~83)", sums[12])
	}
	// Two-dice shape: 7 must be the most frequent sum.
	for s := 2; s <= 12; s++ {
		if s != 7 && sums[s] >= sums[7] {
			t.Fatalf("sum %d count %d must be below sum 7 count %d", s, sums[s], sums[7])
		}
	}
}

func TestEncodingInjective(cur realm, t *testing.T) {
	pair := func(a, b string) string {
		return string(encField(encField([]byte("taverndice/roll/v2"), a), b))
	}
	// The v1 "|" concatenation collided on these; length-prefixing
	// must keep them distinct.
	if pair("a|b", "c") == pair("a", "b|c") {
		t.Fatal("encoding must distinguish (a|b,c) from (a,b|c)")
	}
	if pair("", "x") == pair("x", "") {
		t.Fatal("encoding must distinguish field order")
	}
	if pair("ab", "") == pair("a", "b") {
		t.Fatal("encoding must distinguish field boundaries")
	}
	// Numeric fields are fixed-width: (1,23) and (12,3) differ.
	n1 := string(encU64(encU64([]byte("taverndice/hroll/v2"), 1), 23))
	n2 := string(encU64(encU64([]byte("taverndice/hroll/v2"), 12), 3))
	if n1 == n2 {
		t.Fatal("uint64 fields must not be re-splittable")
	}
	// Domain separation: a commitment is not the raw sha256 of the
	// secret, and distinct secrets keep distinct commitments.
	if CommitOf("domain-check") == CommitOf("domain-check\x00") {
		t.Fatal("commitment must distinguish trailing NUL")
	}
	if CommitOf("") == CommitOf("\x00") {
		t.Fatal("commitment must distinguish empty from NUL secret")
	}
}

// ---- P4 hardening: six-ledger accounting invariant + uncovered paths ----

// ledgerSnapshot captures the six accounting ledgers at one instant.
// The Gno test harness persists realm storage across tests but resets
// coin balances per test, so the conservation identity is checked in
// delta form against a per-test baseline:
//
//	Δbalance == Δescrow + ΔfeeJar + Δbankroll + ΔopenStakes
//
// Reserved liability is checked absolutely (it is pure state).
type ledgerSnapshot struct {
	balance    int64
	escrow     int64
	feeJar     int64
	bankroll   int64
	openStakes int64
}

func ledgerBaseline() ledgerSnapshot {
	var escrow int64
	for _, d := range duels {
		switch d.Status {
		case StatusOpen:
			escrow += d.Stake
		case StatusMatched:
			escrow += 2 * d.Stake
		}
	}
	var openStakes int64
	for _, b := range bets {
		if !b.Resolved {
			openStakes += b.Stake
		}
	}
	return ledgerSnapshot{
		balance:    ugnotBalance(pkgAddr),
		escrow:     escrow,
		feeJar:     FeeJar(),
		bankroll:   Bankroll(),
		openStakes: openStakes,
	}
}

func assertAccountingDelta(t *testing.T, base ledgerSnapshot) {
	now := ledgerBaseline()
	dBal := now.balance - base.balance
	dEscrow := now.escrow - base.escrow
	dFee := now.feeJar - base.feeJar
	dBank := now.bankroll - base.bankroll
	dOpen := now.openStakes - base.openStakes
	if dBal != dEscrow+dFee+dBank+dOpen {
		t.Fatalf("accounting delta broken: Δbalance %d != Δescrow %d + ΔfeeJar %d + Δbankroll %d + ΔopenStakes %d (= %d)",
			dBal, dEscrow, dFee, dBank, dOpen, dEscrow+dFee+dBank+dOpen)
	}
	var wantReserved int64
	for _, b := range bets {
		if !b.Resolved {
			wantReserved += houseProfit(b.BetType, b.Stake)
		}
	}
	if ReservedLiability() != wantReserved {
		t.Fatalf("reserved mismatch: got %d want %d", ReservedLiability(), wantReserved)
	}
	if Bankroll() < ReservedLiability() {
		t.Fatalf("bankroll %d below reserved %d", Bankroll(), ReservedLiability())
	}
}

// assertScenarioClosed verifies no funds are stranded at scenario end:
// escrow and open stakes returned to baseline, so the balance delta is
// exactly fees retained plus bankroll change.
func assertScenarioClosed(t *testing.T, base ledgerSnapshot) {
	now := ledgerBaseline()
	if now.escrow != base.escrow {
		t.Fatalf("escrow not closed: got %d want baseline %d", now.escrow, base.escrow)
	}
	if now.openStakes != base.openStakes {
		t.Fatalf("open stakes not closed: got %d want baseline %d", now.openStakes, base.openStakes)
	}
	assertAccountingDelta(t, base)
}

func TestAccountingInvariantMixed(cur realm, t *testing.T) {
	base := ledgerBaseline()
	assertAccountingDelta(t, base)

	// House: fund, open round, two bets (one will win by roll, one silent).
	fundBankrollForTest(cur, 100000)
	assertAccountingDelta(t, base)
	roundID := openRoundForTest(cur, "house-secret-p4")
	assertAccountingDelta(t, base)
	winSecret := findPlayerSecret("house-secret-p4", roundID, func(r int) bool { return r >= 8 })
	winBet := placeHouseBet(cur, chain.PackageAddress("gno.land/r/test/p4-winner"), roundID, int(BetHigh), 1000, winSecret)
	assertAccountingDelta(t, base)
	silentBet := placeHouseBet(cur, chain.PackageAddress("gno.land/r/test/p4-silent"), roundID, int(BetLow), 500, "p4-silent-secret")
	assertAccountingDelta(t, base)

	// PvP duel 1: odd stake (fee rounding), settled by reveals.
	challenger := chain.PackageAddress("gno.land/r/test/p4-challenger")
	opponent := chain.PackageAddress("gno.land/r/test/p4-opponent")
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 150}})
	testing.SetRealm(testing.NewUserRealm(challenger))
	testing.SetOriginSend(chain.Coins{{"ugnot", 150}})
	duel1 := OpenDuel(cross(cur), 150, CommitOf("p4-alpha"))
	assertAccountingDelta(t, base)
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 150}})
	testing.SetRealm(testing.NewUserRealm(opponent))
	testing.SetOriginSend(chain.Coins{{"ugnot", 150}})
	AcceptDuel(cross(cur), duel1, CommitOf("p4-beta"))
	assertAccountingDelta(t, base)
	testing.SetRealm(testing.NewUserRealm(challenger))
	Reveal(cross(cur), duel1, "p4-alpha")
	assertAccountingDelta(t, base)
	testing.SetRealm(testing.NewUserRealm(opponent))
	Reveal(cross(cur), duel1, "p4-beta")
	assertAccountingDelta(t, base)

	// PvP duel 2: tie refunds both stakes, fee jar untouched.
	tieC, tieO := findTieSecrets()
	feeBefore := FeeJar()
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 250}})
	testing.SetRealm(testing.NewUserRealm(challenger))
	testing.SetOriginSend(chain.Coins{{"ugnot", 250}})
	duel2 := OpenDuel(cross(cur), 250, CommitOf(tieC))
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 250}})
	testing.SetRealm(testing.NewUserRealm(opponent))
	testing.SetOriginSend(chain.Coins{{"ugnot", 250}})
	AcceptDuel(cross(cur), duel2, CommitOf(tieO))
	testing.SetRealm(testing.NewUserRealm(challenger))
	Reveal(cross(cur), duel2, tieC)
	testing.SetRealm(testing.NewUserRealm(opponent))
	Reveal(cross(cur), duel2, tieO)
	assertAccountingDelta(t, base)
	if FeeJar() != feeBefore {
		t.Fatalf("tie must not add fees: got %d want %d", FeeJar(), feeBefore)
	}

	// PvP duel 3: timeout claimed by a third party.
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 400}})
	testing.SetRealm(testing.NewUserRealm(challenger))
	testing.SetOriginSend(chain.Coins{{"ugnot", 400}})
	duel3 := OpenDuel(cross(cur), 400, CommitOf("p4-gamma"))
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 400}})
	testing.SetRealm(testing.NewUserRealm(opponent))
	testing.SetOriginSend(chain.Coins{{"ugnot", 400}})
	AcceptDuel(cross(cur), duel3, CommitOf("p4-delta"))
	testing.SetRealm(testing.NewUserRealm(challenger))
	Reveal(cross(cur), duel3, "p4-gamma")
	assertAccountingDelta(t, base)
	testing.SetHeight(duels[duel3].Deadline + 1)
	testing.SetRealm(testing.NewUserRealm(chain.PackageAddress("gno.land/r/test/p4-third")))
	ClaimTimeout(cross(cur), duel3)
	assertAccountingDelta(t, base)

	// PvP duel 4: opened then cancelled.
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 300}})
	testing.SetRealm(testing.NewUserRealm(challenger))
	testing.SetOriginSend(chain.Coins{{"ugnot", 300}})
	duel4 := OpenDuel(cross(cur), 300, CommitOf("p4-epsilon"))
	assertAccountingDelta(t, base)
	CancelOpenDuel(cross(cur), duel4)
	assertAccountingDelta(t, base)

	// House round 1: winner reveals, house reveals (winner settles),
	// silent bet forfeits via SettleHouseRound after the deadline.
	r1 := rounds[roundID]
	testing.SetRealm(testing.NewUserRealm(chain.PackageAddress("gno.land/r/test/p4-winner")))
	PlayerReveal(cross(cur), winBet, winSecret)
	assertAccountingDelta(t, base)
	testing.SetRealm(testing.NewUserRealm(owner))
	HouseReveal(cross(cur), roundID, "house-secret-p4")
	assertAccountingDelta(t, base)
	testing.SetHeight(r1.RevealDeadline + 1)
	SettleHouseRound(cross(cur), roundID)
	assertAccountingDelta(t, base)
	if !bets[winBet].Won || bets[silentBet].Payout != 0 {
		t.Fatal("house round 1 must pay the winner and forfeit the silent bet")
	}

	// House round 2: house never reveals; timeout auto-win + refund.
	round2 := openRoundForTest(cur, "house-secret-p4b")
	revealedBet := placeHouseBet(cur, chain.PackageAddress("gno.land/r/test/p4-revealer"), round2, int(BetSeven), 1000, "p4-revealer-secret")
	refundBet := placeHouseBet(cur, chain.PackageAddress("gno.land/r/test/p4-refund"), round2, int(BetLow), 1000, "p4-refund-secret")
	assertAccountingDelta(t, base)
	testing.SetRealm(testing.NewUserRealm(chain.PackageAddress("gno.land/r/test/p4-revealer")))
	PlayerReveal(cross(cur), revealedBet, "p4-revealer-secret")
	assertAccountingDelta(t, base)
	testing.SetHeight(rounds[round2].RevealDeadline + 1)
	ClaimHouseTimeout(cross(cur), round2)
	assertAccountingDelta(t, base)
	if bets[revealedBet].Payout != 5700 || bets[refundBet].Payout != 1000 {
		t.Fatalf("timeout payouts: revealed %d want 5700, refund %d want 1000",
			bets[revealedBet].Payout, bets[refundBet].Payout)
	}

	// Partial bankroll withdrawal keeps the identity.
	testing.SetRealm(testing.NewUserRealm(owner))
	WithdrawBankroll(cross(cur), 10000)
	assertAccountingDelta(t, base)

	// End-of-scenario closure: no escrow or open stake is stranded, and
	// every issued ugnot is accounted for — either still in the realm
	// balance delta or paid out to a scenario participant.
	assertScenarioClosed(t, base)
	issued := int64(100000 + 1500 + 1900 + 2000)
	paidOut := ugnotBalance(chain.PackageAddress("gno.land/r/test/p4-winner")) +
		ugnotBalance(chain.PackageAddress("gno.land/r/test/p4-silent")) +
		ugnotBalance(challenger) + ugnotBalance(opponent) +
		ugnotBalance(chain.PackageAddress("gno.land/r/test/p4-third")) +
		ugnotBalance(chain.PackageAddress("gno.land/r/test/p4-revealer")) +
		ugnotBalance(chain.PackageAddress("gno.land/r/test/p4-refund")) +
		ugnotBalance(owner)
	if got := ugnotBalance(pkgAddr) - base.balance + paidOut; got != issued {
		t.Fatalf("funds lost outside tested transactions: balance delta + paidOut = %d, issued %d", got, issued)
	}
}

func findTieSecrets() (string, string) {
	for i := 0; ; i++ {
		c := "tie-c-" + strconv.Itoa(i)
		o := "tie-o-" + strconv.Itoa(i)
		if roll(c, o, "c") == roll(c, o, "o") {
			return c, o
		}
	}
}

func TestTieRefundsBoth(cur realm, t *testing.T) {
	base := ledgerBaseline()
	challenger := chain.PackageAddress("gno.land/r/test/tie-challenger")
	opponent := chain.PackageAddress("gno.land/r/test/tie-opponent")
	stake := int64(250)
	feeBefore := FeeJar()
	cSecret, oSecret := findTieSecrets()

	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", stake}})
	testing.SetRealm(testing.NewUserRealm(challenger))
	testing.SetOriginSend(chain.Coins{{"ugnot", stake}})
	id := OpenDuel(cross(cur), stake, CommitOf(cSecret))
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", stake}})
	testing.SetRealm(testing.NewUserRealm(opponent))
	testing.SetOriginSend(chain.Coins{{"ugnot", stake}})
	AcceptDuel(cross(cur), id, CommitOf(oSecret))

	testing.SetRealm(testing.NewUserRealm(challenger))
	Reveal(cross(cur), id, cSecret)
	testing.SetRealm(testing.NewUserRealm(opponent))
	Reveal(cross(cur), id, oSecret)

	if got := ugnotBalance(challenger); got != stake {
		t.Fatalf("tie refund challenger: got %d want %d", got, stake)
	}
	if got := ugnotBalance(opponent); got != stake {
		t.Fatalf("tie refund opponent: got %d want %d", got, stake)
	}
	if FeeJar() != feeBefore {
		t.Fatalf("tie must not add fees: got %d want %d", FeeJar(), feeBefore)
	}
	if duels[id].Winner != "" {
		t.Fatal("tie must record no winner")
	}
	assertAccountingDelta(t, base)
	assertScenarioClosed(t, base)
	// Both stakes returned: nothing issued remains in the realm.
	if got := ugnotBalance(pkgAddr) - base.balance; got != 0 {
		t.Fatalf("tie scenario must return all issued coins: balance delta %d", got)
	}
}

func TestFeeOddStakes(cur realm, t *testing.T) {
	base := ledgerBaseline()
	for _, stake := range []int64{1, 49, 150, 999} {
		challenger := chain.PackageAddress("gno.land/r/test/fee-challenger-" + strconv.FormatInt(stake, 10))
		opponent := chain.PackageAddress("gno.land/r/test/fee-opponent-" + strconv.FormatInt(stake, 10))
		cSecret := "fee-c-" + strconv.FormatInt(stake, 10)
		oSecret := "fee-o-" + strconv.FormatInt(stake, 10)
		if roll(cSecret, oSecret, "c") == roll(cSecret, oSecret, "o") {
			oSecret += "-x"
		}
		feeBefore := FeeJar()

		testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", stake}})
		testing.SetRealm(testing.NewUserRealm(challenger))
		testing.SetOriginSend(chain.Coins{{"ugnot", stake}})
		id := OpenDuel(cross(cur), stake, CommitOf(cSecret))
		testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", stake}})
		testing.SetRealm(testing.NewUserRealm(opponent))
		testing.SetOriginSend(chain.Coins{{"ugnot", stake}})
		AcceptDuel(cross(cur), id, CommitOf(oSecret))
		testing.SetRealm(testing.NewUserRealm(challenger))
		Reveal(cross(cur), id, cSecret)
		testing.SetRealm(testing.NewUserRealm(opponent))
		Reveal(cross(cur), id, oSecret)

		fee := 2 * stake / 100
		winnerBal := ugnotBalance(challenger) + ugnotBalance(opponent)
		if winnerBal != 2*stake-fee {
			t.Fatalf("stake %d: winner total %d want %d", stake, winnerBal, 2*stake-fee)
		}
		if FeeJar()-feeBefore != fee {
			t.Fatalf("stake %d: fee jar delta %d want %d", stake, FeeJar()-feeBefore, fee)
		}
		assertAccountingDelta(t, base)
	}
	assertScenarioClosed(t, base)
}

func TestRejectedPathsLeaveStateUntouched(cur realm, t *testing.T) {
	base := ledgerBaseline()
	challenger := chain.PackageAddress("gno.land/r/test/rej-challenger")
	opponent := chain.PackageAddress("gno.land/r/test/rej-opponent")
	outsider := chain.PackageAddress("gno.land/r/test/rej-outsider")
	stake := int64(500)

	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", stake}})
	testing.SetRealm(testing.NewUserRealm(challenger))
	testing.SetOriginSend(chain.Coins{{"ugnot", stake}})
	id := OpenDuel(cross(cur), stake, CommitOf("rej-alpha"))

	// Full pre/post snapshot: six ledgers, every party's balance, and
	// the duel's state. A rejected call must move none of them.
	type pvpSnapshot struct {
		ledgers       ledgerSnapshot
		reserved      int64
		challengerBal int64
		opponentBal   int64
		outsiderBal   int64
		status        Status
		revealedC     bool
		revealedO     bool
		winner        address
	}
	snapshot := func() pvpSnapshot {
		d := duels[id]
		return pvpSnapshot{
			ledgers:       ledgerBaseline(),
			reserved:      ReservedLiability(),
			challengerBal: ugnotBalance(challenger),
			opponentBal:   ugnotBalance(opponent),
			outsiderBal:   ugnotBalance(outsider),
			status:        d.Status,
			revealedC:     d.RevealedC,
			revealedO:     d.RevealedO,
			winner:        d.Winner,
		}
	}
	mustPanic := func(name string, f func()) {
		before := snapshot()
		if r := revive(f); r == nil {
			t.Fatalf("%s must panic", name)
		}
		after := snapshot()
		if before != after {
			t.Fatalf("%s changed state despite panic: %+v -> %+v", name, before, after)
		}
		assertAccountingDelta(t, base)
	}

	// Self-duel must be refused.
	testing.SetRealm(testing.NewUserRealm(challenger))
	testing.SetOriginSend(chain.Coins{{"ugnot", stake}})
	mustPanic("self-duel", func() { AcceptDuel(cross(cur), id, CommitOf("rej-self")) })

	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", stake}})
	testing.SetRealm(testing.NewUserRealm(opponent))
	testing.SetOriginSend(chain.Coins{{"ugnot", stake}})
	AcceptDuel(cross(cur), id, CommitOf("rej-beta"))
	assertAccountingDelta(t, base)

	// Accept on a matched duel, cancel after match, reveal by outsider,
	// reveal with wrong secret: all refused, nothing moves.
	testing.SetRealm(testing.NewUserRealm(outsider))
	testing.SetOriginSend(chain.Coins{{"ugnot", stake}})
	mustPanic("accept matched duel", func() { AcceptDuel(cross(cur), id, CommitOf("rej-late")) })
	testing.SetRealm(testing.NewUserRealm(challenger))
	mustPanic("cancel matched duel", func() { CancelOpenDuel(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(outsider))
	mustPanic("reveal by non-duelist", func() { Reveal(cross(cur), id, "rej-alpha") })
	testing.SetRealm(testing.NewUserRealm(challenger))
	mustPanic("reveal wrong secret", func() { Reveal(cross(cur), id, "rej-wrong") })
	if duels[id].RevealedC {
		t.Fatal("failed reveal must not set the reveal flag")
	}

	// Settle properly, then double-settle attempts must be refused.
	Reveal(cross(cur), id, "rej-alpha")
	testing.SetRealm(testing.NewUserRealm(opponent))
	Reveal(cross(cur), id, "rej-beta")
	assertAccountingDelta(t, base)
	mustPanic("reveal after settle", func() { Reveal(cross(cur), id, "rej-beta") })
	mustPanic("timeout after settle", func() { ClaimTimeout(cross(cur), id) })
	mustPanic("cancel after settle", func() { CancelOpenDuel(cross(cur), id) })
	assertScenarioClosed(t, base)
}

func TestHouseRejectedPathsLeaveLedgersUntouched(cur realm, t *testing.T) {
	base := ledgerBaseline()
	player := chain.PackageAddress("gno.land/r/test/rej-houseplayer")

	fundBankrollForTest(cur, 100000)
	roundID := openRoundForTest(cur, "house-secret-rej")
	betID := placeHouseBet(cur, player, roundID, int(BetHigh), 1000, "rej-player-secret")
	assertAccountingDelta(t, base)

	// Full pre/post snapshot: six ledgers, both parties' balances, and
	// the wager/round state. A rejected call must move none of them.
	type houseSnapshot struct {
		ledgers        ledgerSnapshot
		reserved       int64
		playerBal      int64
		ownerBal       int64
		playerRevealed bool
		resolved       bool
		won            bool
		payout         int64
		roll           int
		houseRevealed  bool
		finalized      bool
		defaulted      bool
	}
	snapshot := func() houseSnapshot {
		b := bets[betID]
		r := rounds[roundID]
		return houseSnapshot{
			ledgers:        ledgerBaseline(),
			reserved:       ReservedLiability(),
			playerBal:      ugnotBalance(player),
			ownerBal:       ugnotBalance(owner),
			playerRevealed: b.PlayerRevealed,
			resolved:       b.Resolved,
			won:            b.Won,
			payout:         b.Payout,
			roll:           b.Roll,
			houseRevealed:  r.HouseRevealed,
			finalized:      r.Finalized,
			defaulted:      r.Defaulted,
		}
	}
	mustPanic := func(name string, f func()) {
		before := snapshot()
		if r := revive(f); r == nil {
			t.Fatalf("%s must panic", name)
		}
		after := snapshot()
		if before != after {
			t.Fatalf("%s changed state despite panic: %+v -> %+v", name, before, after)
		}
		assertAccountingDelta(t, base)
	}

	r := rounds[roundID]
	b := bets[betID]

	// Wrong-secret reveals on both sides.
	testing.SetRealm(testing.NewUserRealm(player))
	mustPanic("player reveal wrong secret", func() { PlayerReveal(cross(cur), betID, "rej-wrong") })
	if b.PlayerRevealed {
		t.Fatal("failed player reveal must not set PlayerRevealed")
	}
	testing.SetHeight(r.BetDeadline + 1)
	testing.SetRealm(testing.NewUserRealm(owner))
	mustPanic("house reveal wrong secret", func() { HouseReveal(cross(cur), roundID, "rej-wrong") })
	if r.HouseRevealed {
		t.Fatal("failed house reveal must not set HouseRevealed")
	}

	// Over-cap bet: Seven liability 470000*... stake 100000 Seven needs
	// 470000 profit reserved, far above a quarter of the bankroll.
	testing.SetHeight(r.BetDeadline - 1)
	testing.SetRealm(testing.NewUserRealm(player))
	testing.SetOriginSend(chain.Coins{{"ugnot", 100000}})
	mustPanic("bet over bankroll cap", func() {
		HouseBet(cross(cur), roundID, int(BetSeven), 100000, CommitOf("rej-whale"))
	})

	// Withdrawal beyond unreserved bankroll.
	testing.SetRealm(testing.NewUserRealm(owner))
	mustPanic("withdraw beyond unreserved", func() {
		WithdrawBankroll(cross(cur), Bankroll()-ReservedLiability()+1)
	})

	// Legit reveals settle the bet; a second reveal must be refused.
	testing.SetHeight(r.BetDeadline + 1)
	testing.SetRealm(testing.NewUserRealm(player))
	PlayerReveal(cross(cur), betID, "rej-player-secret")
	assertAccountingDelta(t, base)
	mustPanic("double player reveal", func() { PlayerReveal(cross(cur), betID, "rej-player-secret") })
	testing.SetRealm(testing.NewUserRealm(owner))
	HouseReveal(cross(cur), roundID, "house-secret-rej")
	assertAccountingDelta(t, base)
	mustPanic("double house reveal", func() { HouseReveal(cross(cur), roundID, "house-secret-rej") })
	if !b.Resolved || !r.Finalized {
		t.Fatal("round must finalize after both reveals")
	}
	assertAccountingDelta(t, base)
	assertScenarioClosed(t, base)
}

func TestHouseDiceDistribution(cur realm, t *testing.T) {
	// Same sample size and statistical bounds as TestDiceDistribution:
	// 3000 streams = 6000 dice, expected 1000 per face (sigma ~29,
	// tolerance +-175 ~ 6 sigma); sum 7 expected 500 (sigma ~20,
	// tolerance +-120); sums 2 and 12 expected ~83 (range 30..140).
	// The house secret is fixed while player secrets and bet ids vary,
	// mirroring real rounds where one house secret serves many bets.
	var faces [7]int
	var sums [13]int
	for i := 0; i < 3000; i++ {
		playerSecret := "hdist-" + strconv.Itoa(i)
		prefix := []byte("taverndice/hroll/v2")
		prefix = encField(prefix, "hdist-house")
		prefix = encField(prefix, playerSecret)
		prefix = encU64(prefix, uint64(7))
		prefix = encU64(prefix, uint64(i+1))
		d1, d2 := diceStream(prefix)
		if d1 < 1 || d1 > 6 || d2 < 1 || d2 > 6 {
			t.Fatalf("house die out of range 1..6: (%d,%d) at sample %d", d1, d2, i)
		}
		if got := houseRoll("hdist-house", playerSecret, 7, i+1); got != d1+d2 {
			t.Fatalf("houseRoll must equal its diceStream sum: got %d want %d at sample %d", got, d1+d2, i)
		}
		faces[d1]++
		faces[d2]++
		sums[d1+d2]++
	}
	for f := 1; f <= 6; f++ {
		if faces[f] < 825 || faces[f] > 1175 {
			t.Fatalf("house face %d count %d outside [825,1175] (expected ~1000)", f, faces[f])
		}
	}
	if sums[7] < 380 || sums[7] > 620 {
		t.Fatalf("house sum 7 count %d outside [380,620] (expected ~500)", sums[7])
	}
	if sums[2] < 30 || sums[2] > 140 {
		t.Fatalf("house sum 2 count %d outside [30,140] (expected ~83)", sums[2])
	}
	if sums[12] < 30 || sums[12] > 140 {
		t.Fatalf("house sum 12 count %d outside [30,140] (expected ~83)", sums[12])
	}
	for s := 2; s <= 12; s++ {
		if s != 7 && sums[s] >= sums[7] {
			t.Fatalf("house sum %d count %d must be below sum 7 count %d", s, sums[s], sums[7])
		}
	}
	// The three bet bands must track their 2d6 probabilities:
	// Low (2-6) 15/36, Seven 6/36, High (8-12) 15/36 of 3000 rolls.
	low := sums[2] + sums[3] + sums[4] + sums[5] + sums[6]
	high := sums[8] + sums[9] + sums[10] + sums[11] + sums[12]
	if low < 1075 || low > 1425 {
		t.Fatalf("house Low band count %d outside [1075,1425] (expected ~1250)", low)
	}
	if high < 1075 || high > 1425 {
		t.Fatalf("house High band count %d outside [1075,1425] (expected ~1250)", high)
	}
}

func openDuelForTest(cur realm, who address, stake int64, secret string) int {
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginSend(chain.Coins{{"ugnot", stake}})
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", stake}})
	return OpenDuel(cross(cur), stake, CommitOf(secret))
}

func acceptDuelForTest(cur realm, who address, id int, stake int64, secret string) {
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginSend(chain.Coins{{"ugnot", stake}})
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", stake}})
	AcceptDuel(cross(cur), id, CommitOf(secret))
}

func listIDs(s string) []int {
	if s == "" {
		return nil
	}
	var ids []int
	for _, line := range strings.Split(s, "\n") {
		f := strings.Fields(line)
		id, err := strconv.Atoi(f[1])
		if err != nil {
			panic("unparseable ListDuels line: " + line)
		}
		ids = append(ids, id)
	}
	return ids
}

func listAllIDs(status int) []int {
	var all []int
	for offset := 0; ; offset += 50 {
		page := listIDs(ListDuels(status, offset, 50))
		if len(page) == 0 {
			return all
		}
		all = append(all, page...)
	}
}

func containsID(ids []int, want int) bool {
	for _, id := range ids {
		if id == want {
			return true
		}
	}
	return false
}

func lineFor(s string, id int) string {
	for _, line := range strings.Split(s, "\n") {
		if strings.HasPrefix(line, "duel "+strconv.Itoa(id)+" ") {
			return line
		}
	}
	return ""
}

func TestDuelCount(cur realm, t *testing.T) {
	before := DuelCount()
	if before != len(duels) {
		t.Fatalf("DuelCount %d must equal stored duels %d", before, len(duels))
	}
	who := chain.PackageAddress("gno.land/r/test/count-challenger")
	for i := 0; i < 3; i++ {
		openDuelForTest(cur, who, 100, "count-secret-"+strconv.Itoa(i))
	}
	if DuelCount() != before+3 {
		t.Fatalf("DuelCount after 3 opens: got %d want %d", DuelCount(), before+3)
	}
	if DuelCount() != len(duels) {
		t.Fatalf("DuelCount %d must equal stored duels %d", DuelCount(), len(duels))
	}
}

func TestListDuelsAscending(cur realm, t *testing.T) {
	who := chain.PackageAddress("gno.land/r/test/asc-challenger")
	var mine []int
	for i := 0; i < 3; i++ {
		mine = append(mine, openDuelForTest(cur, who, 100, "asc-secret-"+strconv.Itoa(i)))
	}
	all := listAllIDs(-1)
	for i := 1; i < len(all); i++ {
		if all[i] <= all[i-1] {
			t.Fatalf("ids must strictly ascend: %d after %d", all[i], all[i-1])
		}
	}
	tail := all[len(all)-3:]
	for i := 0; i < 3; i++ {
		if tail[i] != mine[i] {
			t.Fatalf("newest duels must enumerate last in creation order: got %v want %v", tail, mine)
		}
	}
}

func TestListDuelsStatusFilter(cur realm, t *testing.T) {
	challenger := chain.PackageAddress("gno.land/r/test/filter-challenger")
	opponent := chain.PackageAddress("gno.land/r/test/filter-opponent")
	openID := openDuelForTest(cur, challenger, 100, "filter-open")
	settledID := openDuelForTest(cur, challenger, 100, "filter-settled")
	matchedID := openDuelForTest(cur, challenger, 100, "filter-matched-c")
	acceptDuelForTest(cur, opponent, matchedID, 100, "filter-matched-o")
	testing.SetRealm(testing.NewUserRealm(challenger))
	CancelOpenDuel(cross(cur), settledID)

	open := listAllIDs(0)
	matched := listAllIDs(1)
	settled := listAllIDs(2)
	all := listAllIDs(-1)
	if !containsID(open, openID) || containsID(open, matchedID) || containsID(open, settledID) {
		t.Fatal("open filter must contain only the open duel of this test")
	}
	if !containsID(matched, matchedID) || containsID(matched, openID) || containsID(matched, settledID) {
		t.Fatal("matched filter must contain only the matched duel of this test")
	}
	if !containsID(settled, settledID) || containsID(settled, openID) || containsID(settled, matchedID) {
		t.Fatal("settled filter must contain only the settled duel of this test")
	}
	if !containsID(all, openID) || !containsID(all, matchedID) || !containsID(all, settledID) {
		t.Fatal("status -1 must contain every duel")
	}
	if got := ListDuels(7, 0, 50); got != "" {
		t.Fatalf("unknown status must match nothing, got %q", got)
	}
}

func TestListDuelsPagination(cur realm, t *testing.T) {
	who := chain.PackageAddress("gno.land/r/test/page-challenger")
	for i := 0; i < 5; i++ {
		openDuelForTest(cur, who, 100, "page-secret-"+strconv.Itoa(i))
	}
	full := listAllIDs(0)
	var paged []int
	for offset := 0; ; offset += 2 {
		page := listIDs(ListDuels(0, offset, 2))
		if len(page) == 0 {
			break
		}
		paged = append(paged, page...)
	}
	if len(paged) != len(full) {
		t.Fatalf("paged total %d != full total %d (duplication or omission)", len(paged), len(full))
	}
	for i := range full {
		if paged[i] != full[i] {
			t.Fatalf("page order diverges at %d: got %d want %d", i, paged[i], full[i])
		}
	}
	mid := listIDs(ListDuels(0, 1, 2))
	if len(mid) != 2 || mid[0] != full[1] || mid[1] != full[2] {
		t.Fatalf("offset must count filtered results: got %v want [%d %d]", mid, full[1], full[2])
	}
}

func TestListDuelsLimitClamp(cur realm, t *testing.T) {
	who := chain.PackageAddress("gno.land/r/test/clamp-challenger")
	base := len(listAllIDs(0))
	for i := 0; i < 55; i++ {
		openDuelForTest(cur, who, 100, "clamp-secret-"+strconv.Itoa(i))
	}
	if got := len(listIDs(ListDuels(0, base, 100))); got != 50 {
		t.Fatalf("limit 100 must clamp to 50, got %d", got)
	}
	if got := len(listIDs(ListDuels(0, base, 0))); got != 20 {
		t.Fatalf("limit 0 must default to 20, got %d", got)
	}
	if got := len(listIDs(ListDuels(0, base, -3))); got != 20 {
		t.Fatalf("negative limit must default to 20, got %d", got)
	}
	if got := len(listIDs(ListDuels(0, base, 7))); got != 7 {
		t.Fatalf("limit 7 must return 7, got %d", got)
	}
}

func TestOpenDuelDeadlineNotActive(cur realm, t *testing.T) {
	challenger := chain.PackageAddress("gno.land/r/test/deadline-challenger")
	opponent := chain.PackageAddress("gno.land/r/test/deadline-opponent")
	openID := openDuelForTest(cur, challenger, 100, "deadline-open")
	matchedID := openDuelForTest(cur, challenger, 100, "deadline-matched-c")
	acceptDuelForTest(cur, opponent, matchedID, 100, "deadline-matched-o")

	openLine := lineFor(ListDuels(0, 0, 50), openID)
	if openLine == "" {
		// The open duel may sit past the first page; page through.
		for offset := 0; openLine == ""; offset += 50 {
			page := ListDuels(0, offset, 50)
			if page == "" {
				t.Fatal("open duel not listed")
			}
			openLine = lineFor(page, openID)
		}
	}
	if !strings.Contains(openLine, "deadline -") {
		t.Fatalf("open duel must not show an active reveal deadline: %q", openLine)
	}
	// v2: the open duel's governing height is its accept deadline, and
	// it must be shown so clients can count down the accept window.
	wantAccept := "acceptdeadline " + strconv.FormatInt(duels[openID].AcceptDeadline, 10)
	if !strings.Contains(openLine, wantAccept) {
		t.Fatalf("open duel must show its accept deadline %q: %q", wantAccept, openLine)
	}
	if duels[openID].Deadline != 0 {
		t.Fatalf("open duel must carry no reveal deadline yet, got %d", duels[openID].Deadline)
	}
	want := "deadline " + strconv.FormatInt(duels[matchedID].Deadline, 10)
	if got := lineFor(ListDuels(1, 0, 50), matchedID); !strings.Contains(got, want) {
		t.Fatalf("matched duel must show its reveal deadline %q: %q", want, got)
	}
	if got := GetDuel(openID); !strings.Contains(got, "deadline -") {
		t.Fatalf("GetDuel(open) must not show an active reveal deadline: %q", got)
	}
	if got := GetDuel(openID); !strings.Contains(got, wantAccept) {
		t.Fatalf("GetDuel(open) must show its accept deadline %q: %q", wantAccept, got)
	}
	if got := GetDuel(matchedID); !strings.Contains(got, "acceptdeadline -") {
		t.Fatalf("GetDuel(matched) must not show an accept deadline: %q", got)
	}
	if got := GetDuel(matchedID); !strings.Contains(got, want) {
		t.Fatalf("GetDuel(matched) must show its reveal deadline %q: %q", want, got)
	}
}

func TestGetDuelExtendedOutput(cur realm, t *testing.T) {
	challenger := chain.PackageAddress("gno.land/r/test/getduel-challenger")
	opponent := chain.PackageAddress("gno.land/r/test/getduel-opponent")
	id := openDuelForTest(cur, challenger, 250, "getduel-c")
	acceptDuelForTest(cur, opponent, id, 250, "getduel-o")
	testing.SetRealm(testing.NewUserRealm(challenger))
	Reveal(cross(cur), id, "getduel-c")

	out := GetDuel(id)
	oldPrefix := "duel " + strconv.Itoa(id) + " stake 250ugnot status 1 winner "
	if !strings.HasPrefix(out, oldPrefix) {
		t.Fatalf("GetDuel must preserve legacy fields: %q", out)
	}
	for _, want := range []string{
		"challenger " + challenger.String(),
		"opponent " + opponent.String(),
		"deadline " + strconv.FormatInt(duels[id].Deadline, 10),
		"revealedc 1 revealedo 0",
	} {
		if !strings.Contains(out, want) {
			t.Fatalf("GetDuel missing %q: %q", want, out)
		}
	}
}

func TestGettersReadOnly(cur realm, t *testing.T) {
	challenger := chain.PackageAddress("gno.land/r/test/readonly-challenger")
	opponent := chain.PackageAddress("gno.land/r/test/readonly-opponent")
	id := openDuelForTest(cur, challenger, 100, "readonly-c")
	acceptDuelForTest(cur, opponent, id, 100, "readonly-o")

	before := ledgerBaseline()
	reservedBefore := ReservedLiability()
	countBefore := DuelCount()
	duelsBefore := map[int]Duel{}
	for k, d := range duels {
		duelsBefore[k] = *d
	}
	balancesBefore := map[address]int64{
		challenger: ugnotBalance(challenger),
		opponent:   ugnotBalance(opponent),
		owner:      ugnotBalance(owner),
	}

	_ = DuelCount()
	_ = ListDuels(-1, 0, 50)
	_ = ListDuels(0, 3, 7)
	_ = ListDuels(1, 0, 0)
	_ = ListDuels(2, 0, 100)
	_ = GetDuel(id)
	_ = DuelCommitment(id, 0)
	_ = DuelCommitment(id, 1)
	_ = CommitOf("readonly-probe")
	_ = FeeJar()
	_ = Bankroll()
	_ = ReservedLiability()

	if after := ledgerBaseline(); after != before {
		t.Fatalf("getters changed ledgers: %+v -> %+v", before, after)
	}
	if ReservedLiability() != reservedBefore || DuelCount() != countBefore {
		t.Fatal("getters changed reserved liability or duel count")
	}
	if len(duels) != len(duelsBefore) {
		t.Fatal("getters changed duel storage size")
	}
	for k, d := range duels {
		if *d != duelsBefore[k] {
			t.Fatalf("getters changed duel %d: %+v -> %+v", k, duelsBefore[k], *d)
		}
	}
	for addr, bal := range balancesBefore {
		if ugnotBalance(addr) != bal {
			t.Fatalf("getters moved coins for %s", addr.String())
		}
	}
}

// ---- v2: accept window + expiry refund ----

func TestAcceptWindowSetAtOpen(cur realm, t *testing.T) {
	challenger := chain.PackageAddress("gno.land/r/test/v2-window-challenger")
	openHeight := duels[nextID-1].AcceptDeadline + 1000 // a height safely past every earlier duel
	testing.SetHeight(openHeight)
	id := openDuelForTest(cur, challenger, 100, "v2-window")
	d := duels[id]
	if d.AcceptDeadline != openHeight+acceptWindow {
		t.Fatalf("accept deadline: got %d want %d (open height + %d)", d.AcceptDeadline, openHeight+acceptWindow, acceptWindow)
	}
	if acceptWindow != 90 {
		t.Fatalf("accept window must be 90 blocks, got %d", acceptWindow)
	}
	if d.Deadline != 0 {
		t.Fatalf("reveal deadline must be unset while open, got %d", d.Deadline)
	}
	// Close the duel so no escrow leaks into later scenarios.
	testing.SetRealm(testing.NewUserRealm(challenger))
	CancelOpenDuel(cross(cur), id)
}

func TestAcceptAtAcceptDeadlineSucceeds(cur realm, t *testing.T) {
	challenger := chain.PackageAddress("gno.land/r/test/v2-atdeadline-challenger")
	opponent := chain.PackageAddress("gno.land/r/test/v2-atdeadline-opponent")
	stake := int64(400)
	id := openDuelForTest(cur, challenger, stake, "v2-atdeadline-c")

	d := duels[id]
	testing.SetHeight(d.AcceptDeadline)
	acceptDuelForTest(cur, opponent, id, stake, "v2-atdeadline-o")
	if d.Status != StatusMatched {
		t.Fatal("accept exactly at the accept deadline must match the duel")
	}
	if d.Deadline != d.AcceptDeadline+revealWindow {
		t.Fatalf("reveal deadline: got %d want accept height + %d", d.Deadline, revealWindow)
	}
	// Close the duel so no escrow leaks into later scenarios.
	testing.SetRealm(testing.NewUserRealm(challenger))
	Reveal(cross(cur), id, "v2-atdeadline-c")
	testing.SetRealm(testing.NewUserRealm(opponent))
	Reveal(cross(cur), id, "v2-atdeadline-o")
	if d.Status != StatusSettled {
		t.Fatal("duel accepted at the deadline must still settle by reveals")
	}
}

func TestAcceptAfterExpiryRejected(cur realm, t *testing.T) {
	base := ledgerBaseline()
	challenger := chain.PackageAddress("gno.land/r/test/v2-lateaccept-challenger")
	opponent := chain.PackageAddress("gno.land/r/test/v2-lateaccept-opponent")
	stake := int64(400)
	id := openDuelForTest(cur, challenger, stake, "v2-lateaccept-c")

	d := duels[id]
	testing.SetHeight(d.AcceptDeadline + 1)
	testing.SetRealm(testing.NewUserRealm(opponent))
	testing.SetOriginSend(chain.Coins{{"ugnot", stake}})
	if r := revive(func() { AcceptDuel(cross(cur), id, CommitOf("v2-lateaccept-o")) }); r == nil {
		t.Fatal("accept after the accept window must panic")
	}
	if d.Status != StatusOpen || len(d.Opponent) != 0 || d.CommitO != "" {
		t.Fatal("rejected late accept must leave the duel untouched and open")
	}
	if got := ugnotBalance(opponent); got != 0 {
		t.Fatalf("rejected late accept must not move opponent coins: got %d", got)
	}
	assertAccountingDelta(t, base)
	// The expired duel is refundable now; close it via the expiry path.
	RefundExpiredDuel(cross(cur), id)
	assertScenarioClosed(t, base)
}

func TestRefundExpiredDuelThirdParty(cur realm, t *testing.T) {
	base := ledgerBaseline()
	challenger := chain.PackageAddress("gno.land/r/test/v2-expiry-challenger")
	thirdParty := chain.PackageAddress("gno.land/r/test/v2-expiry-third")
	stake := int64(650)
	feeBefore := FeeJar()
	id := openDuelForTest(cur, challenger, stake, "v2-expiry")

	d := duels[id]
	// Before expiry the refund must be refused, at the deadline too:
	// the window includes the deadline block itself.
	testing.SetHeight(d.AcceptDeadline)
	if r := revive(func() { RefundExpiredDuel(cross(cur), id) }); r == nil {
		t.Fatal("expiry refund at the accept deadline must panic")
	}
	if d.Status != StatusOpen {
		t.Fatal("refused expiry refund must leave the duel open")
	}
	assertAccountingDelta(t, base)

	testing.SetHeight(d.AcceptDeadline + 1)
	testing.SetRealm(testing.NewUserRealm(thirdParty))
	RefundExpiredDuel(cross(cur), id)

	if d.Status != StatusSettled {
		t.Fatal("expired duel must settle on refund")
	}
	if got := ugnotBalance(challenger); got != stake {
		t.Fatalf("expiry refund must return the full stake to the challenger: got %d want %d", got, stake)
	}
	if got := ugnotBalance(thirdParty); got != 0 {
		t.Fatalf("third-party caller must receive nothing: got %d", got)
	}
	if FeeJar() != feeBefore {
		t.Fatalf("expiry refund must not take a fee: got %d want %d", FeeJar(), feeBefore)
	}
	if d.Winner != "" {
		t.Fatal("expiry refund must record no winner")
	}
	assertAccountingDelta(t, base)
	assertScenarioClosed(t, base)
	// A second refund attempt must be refused.
	if r := revive(func() { RefundExpiredDuel(cross(cur), id) }); r == nil {
		t.Fatal("double expiry refund must panic")
	}
	assertScenarioClosed(t, base)
}

func TestMatchedDuelNotExpiryRefundable(cur realm, t *testing.T) {
	base := ledgerBaseline()
	challenger := chain.PackageAddress("gno.land/r/test/v2-matched-challenger")
	opponent := chain.PackageAddress("gno.land/r/test/v2-matched-opponent")
	stake := int64(500)
	id := openDuelForTest(cur, challenger, stake, "v2-matched-c")
	acceptDuelForTest(cur, opponent, id, stake, "v2-matched-o")

	d := duels[id]
	// Past the accept deadline, a matched duel is governed only by
	// the reveal/timeout rules — the expiry refund must refuse.
	testing.SetHeight(d.AcceptDeadline + 1)
	if r := revive(func() { RefundExpiredDuel(cross(cur), id) }); r == nil {
		t.Fatal("expiry refund on a matched duel must panic")
	}
	if d.Status != StatusMatched {
		t.Fatal("refused expiry refund must leave the duel matched")
	}
	assertAccountingDelta(t, base)

	// Resolve via the ordinary reveal path (still inside the reveal
	// window: AcceptDeadline+1 <= Deadline).
	testing.SetRealm(testing.NewUserRealm(challenger))
	Reveal(cross(cur), id, "v2-matched-c")
	testing.SetRealm(testing.NewUserRealm(opponent))
	Reveal(cross(cur), id, "v2-matched-o")
	if d.Status != StatusSettled {
		t.Fatal("matched duel must settle by reveals after refused expiry refund")
	}
	assertScenarioClosed(t, base)
}

func TestCancelStillWorksBeforeExpiry(cur realm, t *testing.T) {
	// v1 behavior preserved: the challenger may cancel an open duel
	// at any time before it is accepted, expiry or not.
	challenger := chain.PackageAddress("gno.land/r/test/v2-cancel-challenger")
	stake := int64(300)
	id := openDuelForTest(cur, challenger, stake, "v2-cancel")
	testing.SetRealm(testing.NewUserRealm(challenger))
	CancelOpenDuel(cross(cur), id)
	if duels[id].Status != StatusSettled {
		t.Fatal("cancel before expiry must settle the duel")
	}
	if got := ugnotBalance(challenger); got != stake {
		t.Fatalf("cancel refund: got %d want %d", got, stake)
	}
}

// ---- v2: stored-commitment getters ----

func TestDuelCommitmentGetter(cur realm, t *testing.T) {
	challenger := chain.PackageAddress("gno.land/r/test/v2-commit-challenger")
	opponent := chain.PackageAddress("gno.land/r/test/v2-commit-opponent")
	id := openDuelForTest(cur, challenger, 100, "v2-commit-c")

	if got := DuelCommitment(id, 0); got != CommitOf("v2-commit-c") {
		t.Fatalf("challenger commitment: got %q want CommitOf(secret)", got)
	}
	if got := DuelCommitment(id, 1); got != "" {
		t.Fatalf("opponent commitment before accept must be empty, got %q", got)
	}
	// The pre-reveal check a client performs: right secret verifies,
	// wrong secret does not.
	if CommitOf("v2-commit-c") != DuelCommitment(id, 0) {
		t.Fatal("right challenger secret must verify against stored commitment")
	}
	if CommitOf("v2-commit-wrong") == DuelCommitment(id, 0) {
		t.Fatal("wrong challenger secret must not verify")
	}

	acceptDuelForTest(cur, opponent, id, 100, "v2-commit-o")
	if got := DuelCommitment(id, 1); got != CommitOf("v2-commit-o") {
		t.Fatalf("opponent commitment: got %q want CommitOf(secret)", got)
	}
	if CommitOf("v2-commit-o") != DuelCommitment(id, 1) {
		t.Fatal("right opponent secret must verify against stored commitment")
	}
	if CommitOf("v2-commit-c") == DuelCommitment(id, 1) {
		t.Fatal("challenger secret must not verify as opponent")
	}
	// Panic cases (unknown side, unknown duel) are covered by
	// filetests/z20_duel_commitment_unknown_filetest.gno: revive()
	// only recovers panics from cross-realm calls, and the getters
	// are plain functions.

	// Close the duel.
	testing.SetRealm(testing.NewUserRealm(challenger))
	Reveal(cross(cur), id, "v2-commit-c")
	testing.SetRealm(testing.NewUserRealm(opponent))
	Reveal(cross(cur), id, "v2-commit-o")
	if duels[id].Status != StatusSettled {
		t.Fatal("duel must settle after both reveals")
	}
}

func TestHouseCommitmentGetters(cur realm, t *testing.T) {
	player := chain.PackageAddress("gno.land/r/test/v2-housecommit-player")
	fundBankrollForTest(cur, 100000)
	roundID := openRoundForTest(cur, "v2-house-secret")
	betID := placeHouseBet(cur, player, roundID, int(BetHigh), 1000, "v2-player-secret")

	if got := HouseCommitment(roundID); got != CommitOf("v2-house-secret") {
		t.Fatalf("house commitment: got %q want CommitOf(secret)", got)
	}
	if CommitOf("v2-house-wrong") == HouseCommitment(roundID) {
		t.Fatal("wrong house secret must not verify")
	}
	if got := BetCommitment(betID); got != CommitOf("v2-player-secret") {
		t.Fatalf("bet commitment: got %q want CommitOf(secret)", got)
	}
	if CommitOf("v2-player-wrong") == BetCommitment(betID) {
		t.Fatal("wrong player secret must not verify")
	}
	// Panic cases (unknown bet, unknown round) are covered by
	// filetests/z21_house_commitment_unknown_filetest.gno: revive()
	// only recovers panics from cross-realm calls, and the getters
	// are plain functions.

	// Close the round.
	r := rounds[roundID]
	testing.SetHeight(r.BetDeadline + 1)
	testing.SetRealm(testing.NewUserRealm(player))
	PlayerReveal(cross(cur), betID, "v2-player-secret")
	testing.SetRealm(testing.NewUserRealm(owner))
	HouseReveal(cross(cur), roundID, "v2-house-secret")
	if !r.Finalized {
		t.Fatal("round must finalize after both reveals")
	}
}

// ---- v3: settled-result getters ----

// resultFields parses a space-separated "key value" result line into
// a map. The leading "duel <id>" / "bet <id>" pair is included.
func resultFields(line string) map[string]string {
	f := strings.Fields(line)
	out := map[string]string{}
	for i := 0; i+1 < len(f); i += 2 {
		out[f[i]] = f[i+1]
	}
	return out
}

// parseDice parses an "<a>+<b>" dice field together with its sum
// field and checks the sum.
func parseDice(t *testing.T, dice, sum string) (int, int) {
	parts := strings.Split(dice, "+")
	if len(parts) != 2 {
		t.Fatalf("dice field %q must have form a+b", dice)
	}
	a, errA := strconv.Atoi(parts[0])
	b, errB := strconv.Atoi(parts[1])
	s, errS := strconv.Atoi(sum)
	if errA != nil || errB != nil || errS != nil {
		t.Fatalf("dice field %q / sum %q must be numeric", dice, sum)
	}
	if a < 1 || a > 6 || b < 1 || b > 6 {
		t.Fatalf("dice out of range 1..6 in %q", dice)
	}
	if a+b != s {
		t.Fatalf("dice field %q: %d+%d != sum %d", dice, a, b, s)
	}
	return a, b
}

// decodeSecret hex-decodes a result-line secret field.
func decodeSecret(t *testing.T, s string) string {
	raw, err := hex.DecodeString(s)
	if err != nil {
		t.Fatalf("secret field %q must be hex: %v", s, err)
	}
	return string(raw)
}

func TestRollDiceMatchesRoll(cur realm, t *testing.T) {
	// The v3 per-die helpers must agree with the settlement sums
	// everywhere, or result lines would show dice settle() never used.
	for i := 0; i < 200; i++ {
		c := "dice-c-" + strconv.Itoa(i)
		o := "dice-o-" + strconv.Itoa(i)
		for _, who := range []string{"c", "o"} {
			d1, d2 := rollDice(c, o, who)
			if d1+d2 != roll(c, o, who) {
				t.Fatalf("rollDice(%q,%q,%q) sum %d != roll %d", c, o, who, d1+d2, roll(c, o, who))
			}
		}
		h1, h2 := houseRollDice("dice-h", c, i, i+1)
		if h1+h2 != houseRoll("dice-h", c, i, i+1) {
			t.Fatalf("houseRollDice sum %d != houseRoll %d", h1+h2, houseRoll("dice-h", c, i, i+1))
		}
	}
}

func settleDuelForTest(cur realm, challenger, opponent address, stake int64, cSecret, oSecret string) int {
	id := openDuelForTest(cur, challenger, stake, cSecret)
	acceptDuelForTest(cur, opponent, id, stake, oSecret)
	testing.SetRealm(testing.NewUserRealm(challenger))
	Reveal(cross(cur), id, cSecret)
	testing.SetRealm(testing.NewUserRealm(opponent))
	Reveal(cross(cur), id, oSecret)
	return id
}

func TestDuelResultSettledByReveals(cur realm, t *testing.T) {
	challenger := chain.PackageAddress("gno.land/r/test/v3-result-challenger")
	opponent := chain.PackageAddress("gno.land/r/test/v3-result-opponent")
	cSecret := "v3-result-c"
	oSecret := "v3-result-o"
	if roll(cSecret, oSecret, "c") == roll(cSecret, oSecret, "o") {
		oSecret += "-x" // keep this test on the decisive path; ties have their own test
	}
	id := settleDuelForTest(cur, challenger, opponent, 1000, cSecret, oSecret)
	d := duels[id]
	if d.Status != StatusSettled || len(d.Winner) == 0 {
		t.Fatal("test setup: duel must settle with a winner")
	}

	line := DuelResult(id)
	f := resultFields(line)
	if f["duel"] != strconv.Itoa(id) {
		t.Fatalf("result line must name the duel: %q", line)
	}
	if f["result"] != "settled" {
		t.Fatalf("both-reveal win must report result settled: %q", line)
	}
	c1, c2 := parseDice(t, f["dicec"], f["sumc"])
	o1, o2 := parseDice(t, f["diceo"], f["sumo"])
	ec1, ec2 := rollDice(cSecret, oSecret, "c")
	eo1, eo2 := rollDice(cSecret, oSecret, "o")
	if c1 != ec1 || c2 != ec2 || o1 != eo1 || o2 != eo2 {
		t.Fatalf("result dice (%d+%d vs %d+%d) must match rollDice recomputation (%d+%d vs %d+%d)",
			c1, c2, o1, o2, ec1, ec2, eo1, eo2)
	}
	if c1+c2 != roll(cSecret, oSecret, "c") || o1+o2 != roll(cSecret, oSecret, "o") {
		t.Fatal("result sums must match the roll() sums settle used")
	}
	// Secrets round-trip and verify against the commitment fields in
	// the same line (and the stored commitments): the line is
	// self-verifying for any client in one call.
	if got := decodeSecret(t, f["secretc"]); got != cSecret {
		t.Fatalf("secretc must decode to the challenger secret, got %q", got)
	}
	if got := decodeSecret(t, f["secreto"]); got != oSecret {
		t.Fatalf("secreto must decode to the opponent secret, got %q", got)
	}
	if f["commitc"] != DuelCommitment(id, 0) || f["commito"] != DuelCommitment(id, 1) {
		t.Fatalf("commitment fields must match the stored commitments: %q", line)
	}
	if CommitOf(decodeSecret(t, f["secretc"])) != f["commitc"] {
		t.Fatal("decoded challenger secret must verify against commitc")
	}
	if CommitOf(decodeSecret(t, f["secreto"])) != f["commito"] {
		t.Fatal("decoded opponent secret must verify against commito")
	}
	if f["winner"] != d.Winner.String() {
		t.Fatalf("winner field: got %q want %q", f["winner"], d.Winner.String())
	}
	// The named winner must be the side with the higher sum.
	if c1+c2 > o1+o2 && f["winner"] != challenger.String() {
		t.Fatal("higher challenger sum must name the challenger as winner")
	}
	if o1+o2 > c1+c2 && f["winner"] != opponent.String() {
		t.Fatal("higher opponent sum must name the opponent as winner")
	}
}

func TestDuelResultTie(cur realm, t *testing.T) {
	challenger := chain.PackageAddress("gno.land/r/test/v3-tie-challenger")
	opponent := chain.PackageAddress("gno.land/r/test/v3-tie-opponent")
	cSecret, oSecret := findTieSecrets()
	id := settleDuelForTest(cur, challenger, opponent, 500, cSecret, oSecret)

	line := DuelResult(id)
	f := resultFields(line)
	if f["result"] != "tie" {
		t.Fatalf("equal rolls must report result tie: %q", line)
	}
	c1, c2 := parseDice(t, f["dicec"], f["sumc"])
	o1, o2 := parseDice(t, f["diceo"], f["sumo"])
	if c1+c2 != o1+o2 {
		t.Fatalf("tie result must show equal sums: %q", line)
	}
	if f["winner"] != "-" {
		t.Fatalf("tie result must report no winner: %q", line)
	}
	if decodeSecret(t, f["secretc"]) != cSecret || decodeSecret(t, f["secreto"]) != oSecret {
		t.Fatalf("tie result must carry both secrets: %q", line)
	}
	if CommitOf(decodeSecret(t, f["secretc"])) != f["commitc"] ||
		CommitOf(decodeSecret(t, f["secreto"])) != f["commito"] {
		t.Fatalf("tie result secrets must verify against its commitments: %q", line)
	}
}

func TestDuelResultSubStatusMatrix(cur realm, t *testing.T) {
	challenger := chain.PackageAddress("gno.land/r/test/v3-unavail-challenger")
	opponent := chain.PackageAddress("gno.land/r/test/v3-unavail-opponent")
	stake := int64(400)
	assertNoLeak := func(line, secret string) {
		if strings.Contains(line, secret) || strings.Contains(line, hexSecret(secret)) {
			t.Fatalf("result line leaks a secret: %q", line)
		}
	}
	assertNoDice := func(f map[string]string, line string) {
		if f["dicec"] != "-" || f["sumc"] != "-" || f["diceo"] != "-" || f["sumo"] != "-" {
			t.Fatalf("state without a roll must report - dice: %q", line)
		}
	}

	// Open duel: pending, no dice, no secrets; the challenger
	// commitment is public, the opponent has not committed yet.
	openID := openDuelForTest(cur, challenger, stake, "v3-unavail-open")
	line := DuelResult(openID)
	f := resultFields(line)
	if f["result"] != "pending" || f["winner"] != "-" {
		t.Fatalf("open duel must report pending with no winner: %q", line)
	}
	assertNoDice(f, line)
	if f["secretc"] != "-" || f["secreto"] != "-" {
		t.Fatalf("open duel must expose no secrets: %q", line)
	}
	if f["commitc"] != CommitOf("v3-unavail-open") || f["commito"] != "-" {
		t.Fatalf("open duel must carry commitc and - commito: %q", line)
	}
	assertNoLeak(line, "v3-unavail-open")

	// Cancelled duel: terminal pre-match refund, no dice rolled.
	testing.SetRealm(testing.NewUserRealm(challenger))
	CancelOpenDuel(cross(cur), openID)
	line = DuelResult(openID)
	f = resultFields(line)
	if f["result"] != "cancelled" || f["winner"] != "-" {
		t.Fatalf("cancelled duel must report cancelled with no winner: %q", line)
	}
	assertNoDice(f, line)
	if f["secretc"] != "-" || f["secreto"] != "-" || f["commito"] != "-" {
		t.Fatalf("cancelled duel must expose no secrets: %q", line)
	}

	// Expired duel refunded: same stored shape as a cancel (the
	// settlement height is not recorded), so it reports cancelled —
	// the pre-match refund state clients label
	// "Cancelled/expired — refunded".
	expiredID := openDuelForTest(cur, challenger, stake, "v3-unavail-expired")
	testing.SetHeight(duels[expiredID].AcceptDeadline + 1)
	RefundExpiredDuel(cross(cur), expiredID)
	line = DuelResult(expiredID)
	f = resultFields(line)
	if f["result"] != "cancelled" || f["winner"] != "-" {
		t.Fatalf("expired duel must report cancelled with no winner: %q", line)
	}
	assertNoDice(f, line)

	// Matched duel, nobody revealed: pending, both commitments shown.
	matchedID := openDuelForTest(cur, challenger, stake, "v3-unavail-c")
	acceptDuelForTest(cur, opponent, matchedID, stake, "v3-unavail-o")
	line = DuelResult(matchedID)
	f = resultFields(line)
	if f["result"] != "pending" {
		t.Fatalf("matched duel must report pending: %q", line)
	}
	assertNoDice(f, line)
	if f["commitc"] != CommitOf("v3-unavail-c") || f["commito"] != CommitOf("v3-unavail-o") {
		t.Fatalf("matched duel must carry both commitments: %q", line)
	}

	// One side revealed: still pending, and the revealed secret
	// must not be echoed while the duel is live.
	testing.SetRealm(testing.NewUserRealm(challenger))
	Reveal(cross(cur), matchedID, "v3-unavail-c")
	line = DuelResult(matchedID)
	f = resultFields(line)
	if f["result"] != "pending" || f["secretc"] != "-" || f["secreto"] != "-" {
		t.Fatalf("one-reveal live duel must report pending with no secrets: %q", line)
	}
	assertNoLeak(line, "v3-unavail-c")
	assertNoLeak(line, "v3-unavail-o")

	// Timeout with only the challenger revealed: timeout-c. The
	// revealer takes the pot without any dice; their secret (already
	// public in its reveal tx, duel now terminal) is reported and
	// verifies against commitc, the opponent's stays "-".
	testing.SetHeight(duels[matchedID].Deadline + 1)
	ClaimTimeout(cross(cur), matchedID)
	if duels[matchedID].Winner != challenger {
		t.Fatal("test setup: lone revealer must win the timeout pot")
	}
	line = DuelResult(matchedID)
	f = resultFields(line)
	if f["result"] != "timeout-c" || f["winner"] != challenger.String() {
		t.Fatalf("challenger-only timeout must report timeout-c: %q", line)
	}
	assertNoDice(f, line)
	if decodeSecret(t, f["secretc"]) != "v3-unavail-c" {
		t.Fatalf("timeout-c must report the revealed challenger secret: %q", line)
	}
	if CommitOf(decodeSecret(t, f["secretc"])) != f["commitc"] {
		t.Fatal("timeout-c secret must verify against commitc")
	}
	if f["secreto"] != "-" {
		t.Fatalf("timeout-c must not invent an opponent secret: %q", line)
	}
	assertNoLeak(line, "v3-unavail-o")

	// Timeout with only the opponent revealed: timeout-o.
	oppID := openDuelForTest(cur, challenger, stake, "v3-unavail-oc")
	acceptDuelForTest(cur, opponent, oppID, stake, "v3-unavail-oo")
	testing.SetRealm(testing.NewUserRealm(opponent))
	Reveal(cross(cur), oppID, "v3-unavail-oo")
	testing.SetHeight(duels[oppID].Deadline + 1)
	ClaimTimeout(cross(cur), oppID)
	if duels[oppID].Winner != opponent {
		t.Fatal("test setup: lone opponent revealer must win the timeout pot")
	}
	line = DuelResult(oppID)
	f = resultFields(line)
	if f["result"] != "timeout-o" || f["winner"] != opponent.String() {
		t.Fatalf("opponent-only timeout must report timeout-o: %q", line)
	}
	assertNoDice(f, line)
	if f["secretc"] != "-" || decodeSecret(t, f["secreto"]) != "v3-unavail-oo" {
		t.Fatalf("timeout-o must report only the opponent secret: %q", line)
	}
	if CommitOf(decodeSecret(t, f["secreto"])) != f["commito"] {
		t.Fatal("timeout-o secret must verify against commito")
	}
	assertNoLeak(line, "v3-unavail-oc")

	// Timeout with neither reveal: matched but refunded —
	// timeout-none, distinct from a tie and from cancelled.
	neitherID := openDuelForTest(cur, challenger, stake, "v3-unavail-nc")
	acceptDuelForTest(cur, opponent, neitherID, stake, "v3-unavail-no")
	testing.SetHeight(duels[neitherID].Deadline + 1)
	ClaimTimeout(cross(cur), neitherID)
	line = DuelResult(neitherID)
	f = resultFields(line)
	if f["result"] != "timeout-none" || f["winner"] != "-" {
		t.Fatalf("neither-reveal timeout must report timeout-none: %q", line)
	}
	assertNoDice(f, line)
	if f["secretc"] != "-" || f["secreto"] != "-" {
		t.Fatalf("timeout-none must expose no secrets: %q", line)
	}
}

func TestBetResultWinAndLose(cur realm, t *testing.T) {
	player := chain.PackageAddress("gno.land/r/test/v3-betresult-player")
	stake := int64(1000)

	// Winning bet: High with a roll >= 8.
	fundBankrollForTest(cur, 100000)
	roundID := openRoundForTest(cur, "v3-house-win")
	secret := findPlayerSecret("v3-house-win", roundID, func(r int) bool { return r >= 8 })
	betID := placeHouseBet(cur, player, roundID, int(BetHigh), stake, secret)

	r := rounds[roundID]
	testing.SetHeight(r.BetDeadline + 1)
	testing.SetRealm(testing.NewUserRealm(player))
	PlayerReveal(cross(cur), betID, secret)
	testing.SetRealm(testing.NewUserRealm(owner))
	HouseReveal(cross(cur), roundID, "v3-house-win")

	b := bets[betID]
	if !b.Resolved || !b.Won {
		t.Fatal("test setup: bet must be a resolved win")
	}
	line := BetResult(betID)
	f := resultFields(line)
	if f["bet"] != strconv.Itoa(betID) || f["round"] != strconv.Itoa(roundID) {
		t.Fatalf("result line must name bet and round: %q", line)
	}
	if f["result"] != "win" {
		t.Fatalf("roll-settled win must report result win: %q", line)
	}
	if f["type"] != strconv.Itoa(int(BetHigh)) || f["stake"] != "1000ugnot" {
		t.Fatalf("result line must carry type and stake: %q", line)
	}
	d1, d2 := parseDice(t, f["dice"], f["sum"])
	e1, e2 := houseRollDice("v3-house-win", secret, roundID, betID)
	if d1 != e1 || d2 != e2 {
		t.Fatalf("result dice %d+%d must match houseRollDice recomputation %d+%d", d1, d2, e1, e2)
	}
	if d1+d2 != b.Roll || d1+d2 != houseRoll("v3-house-win", secret, roundID, betID) {
		t.Fatal("result sum must match the roll settleBet used")
	}
	if f["payout"] != "2300ugnot" {
		t.Fatalf("win result must report the full payout: %q", line)
	}
	if decodeSecret(t, f["secreth"]) != "v3-house-win" {
		t.Fatalf("secreth must decode to the house secret: %q", line)
	}
	if decodeSecret(t, f["secretp"]) != secret {
		t.Fatalf("secretp must decode to the player secret: %q", line)
	}
	if f["commith"] != HouseCommitment(roundID) || f["commitp"] != BetCommitment(betID) {
		t.Fatalf("commitment fields must match the stored commitments: %q", line)
	}
	if CommitOf(decodeSecret(t, f["secreth"])) != f["commith"] {
		t.Fatal("decoded house secret must verify against commith")
	}
	if CommitOf(decodeSecret(t, f["secretp"])) != f["commitp"] {
		t.Fatal("decoded player secret must verify against commitp")
	}
	if !betWins(BetHigh, d1+d2) {
		t.Fatal("reported win must satisfy betWins on the reported roll")
	}

	// Losing bet: High with a roll <= 6.
	round2 := openRoundForTest(cur, "v3-house-lose")
	secret2 := findPlayerSecret("v3-house-lose", round2, func(r int) bool { return r <= 6 })
	bet2 := placeHouseBet(cur, player, round2, int(BetHigh), stake, secret2)
	r2 := rounds[round2]
	testing.SetHeight(r2.BetDeadline + 1)
	testing.SetRealm(testing.NewUserRealm(owner))
	HouseReveal(cross(cur), round2, "v3-house-lose")
	testing.SetRealm(testing.NewUserRealm(player))
	PlayerReveal(cross(cur), bet2, secret2)

	b2 := bets[bet2]
	if !b2.Resolved || b2.Won {
		t.Fatal("test setup: bet must be a resolved loss")
	}
	line2 := BetResult(bet2)
	f2 := resultFields(line2)
	if f2["result"] != "lose" {
		t.Fatalf("roll-settled loss must report result lose: %q", line2)
	}
	d1, d2 = parseDice(t, f2["dice"], f2["sum"])
	e1, e2 = houseRollDice("v3-house-lose", secret2, round2, bet2)
	if d1 != e1 || d2 != e2 || d1+d2 != b2.Roll {
		t.Fatalf("lose result dice must match recomputation: %q", line2)
	}
	if f2["payout"] != "0ugnot" {
		t.Fatalf("lose result must report zero payout: %q", line2)
	}
	if decodeSecret(t, f2["secreth"]) != "v3-house-lose" || decodeSecret(t, f2["secretp"]) != secret2 {
		t.Fatalf("lose result must carry both secrets: %q", line2)
	}
	if CommitOf(decodeSecret(t, f2["secreth"])) != f2["commith"] ||
		CommitOf(decodeSecret(t, f2["secretp"])) != f2["commitp"] {
		t.Fatalf("lose result secrets must verify against its commitments: %q", line2)
	}
	if betWins(BetHigh, d1+d2) {
		t.Fatal("reported loss must fail betWins on the reported roll")
	}
}

func TestBetResultHouseTimeout(cur realm, t *testing.T) {
	revealer := chain.PackageAddress("gno.land/r/test/v3-timeout-revealer")
	silent := chain.PackageAddress("gno.land/r/test/v3-timeout-silent")
	stake := int64(1000)

	fundBankrollForTest(cur, 100000)
	roundID := openRoundForTest(cur, "v3-house-timeout")
	// A secret pair that would LOSE on the roll: the timeout win must
	// still report house-timeout-win with no dice — no roll decided it.
	secret := findPlayerSecret("v3-house-timeout", roundID, func(r int) bool { return r <= 6 })
	revealedBet := placeHouseBet(cur, revealer, roundID, int(BetHigh), stake, secret)
	silentBet := placeHouseBet(cur, silent, roundID, int(BetLow), stake, "v3-timeout-silent-secret")

	r := rounds[roundID]
	testing.SetHeight(r.BetDeadline + 1)
	testing.SetRealm(testing.NewUserRealm(revealer))
	PlayerReveal(cross(cur), revealedBet, secret)
	testing.SetHeight(r.RevealDeadline + 1)
	ClaimHouseTimeout(cross(cur), roundID)

	line := BetResult(revealedBet)
	f := resultFields(line)
	if f["result"] != "house-timeout-win" || f["payout"] != "2300ugnot" {
		t.Fatalf("timeout auto-win must report house-timeout-win at full payout: %q", line)
	}
	if f["dice"] != "-" || f["sum"] != "-" {
		t.Fatalf("timeout auto-win rolled no dice: dice must be -: %q", line)
	}
	if f["secreth"] != "-" {
		t.Fatalf("house never revealed: secreth must be -: %q", line)
	}
	if decodeSecret(t, f["secretp"]) != secret {
		t.Fatalf("revealed player secret must be reported: %q", line)
	}
	if CommitOf(decodeSecret(t, f["secretp"])) != f["commitp"] {
		t.Fatal("timeout-win player secret must verify against commitp")
	}
	if f["commith"] != HouseCommitment(roundID) {
		t.Fatalf("house commitment must still be reported: %q", line)
	}

	line2 := BetResult(silentBet)
	f2 := resultFields(line2)
	if f2["result"] != "refund" || f2["payout"] != "1000ugnot" {
		t.Fatalf("unrevealed bet on house default must report refund of stake: %q", line2)
	}
	if f2["dice"] != "-" || f2["sum"] != "-" || f2["secreth"] != "-" || f2["secretp"] != "-" {
		t.Fatalf("refund result must expose no dice and no secrets: %q", line2)
	}
}

func TestBetResultForfeit(cur realm, t *testing.T) {
	player := chain.PackageAddress("gno.land/r/test/v3-forfeit-player")
	stake := int64(1000)

	fundBankrollForTest(cur, 100000)
	roundID := openRoundForTest(cur, "v3-house-forfeit")
	betID := placeHouseBet(cur, player, roundID, int(BetLow), stake, "v3-forfeit-secret")

	r := rounds[roundID]
	testing.SetHeight(r.BetDeadline + 1)
	testing.SetRealm(testing.NewUserRealm(owner))
	HouseReveal(cross(cur), roundID, "v3-house-forfeit")
	testing.SetHeight(r.RevealDeadline + 1)
	SettleHouseRound(cross(cur), roundID)

	line := BetResult(betID)
	f := resultFields(line)
	if f["result"] != "forfeit" || f["payout"] != "0ugnot" {
		t.Fatalf("withheld reveal after house reveal must report forfeit: %q", line)
	}
	if f["dice"] != "-" || f["sum"] != "-" {
		t.Fatalf("forfeit rolled no dice: dice must be -: %q", line)
	}
	if decodeSecret(t, f["secreth"]) != "v3-house-forfeit" {
		t.Fatalf("revealed house secret must be reported: %q", line)
	}
	if CommitOf(decodeSecret(t, f["secreth"])) != f["commith"] {
		t.Fatal("forfeit house secret must verify against commith")
	}
	if f["secretp"] != "-" {
		t.Fatalf("player never revealed: secretp must be -: %q", line)
	}
	if strings.Contains(line, "v3-forfeit-secret") || strings.Contains(line, hexSecret("v3-forfeit-secret")) {
		t.Fatalf("forfeit result must not expose the unrevealed player secret: %q", line)
	}
}

func TestBetResultPendingBeforeResolved(cur realm, t *testing.T) {
	player := chain.PackageAddress("gno.land/r/test/v3-betunavail-player")
	stake := int64(1000)
	assertPending := func(betID int, stage string) string {
		line := BetResult(betID)
		f := resultFields(line)
		if f["result"] != "pending" {
			t.Fatalf("%s: unresolved bet must report pending: %q", stage, line)
		}
		if f["dice"] != "-" || f["sum"] != "-" || f["secreth"] != "-" || f["secretp"] != "-" {
			t.Fatalf("%s: pending bet must expose no dice and no secrets: %q", stage, line)
		}
		if f["commith"] == "" || f["commith"] == "-" || f["commitp"] == "" || f["commitp"] == "-" {
			t.Fatalf("%s: pending bet must still carry both commitments: %q", stage, line)
		}
		return line
	}

	fundBankrollForTest(cur, 100000)
	roundID := openRoundForTest(cur, "v3-house-unavail")
	betID := placeHouseBet(cur, player, roundID, int(BetHigh), stake, "v3-player-unavail")

	assertPending(betID, "fresh bet")

	// Player revealed, house has not: bet unresolved — result stays
	// pending and the revealed player secret is not echoed.
	r := rounds[roundID]
	testing.SetHeight(r.BetDeadline + 1)
	testing.SetRealm(testing.NewUserRealm(player))
	PlayerReveal(cross(cur), betID, "v3-player-unavail")
	got := assertPending(betID, "player-revealed bet")
	if strings.Contains(got, "v3-player-unavail") || strings.Contains(got, hexSecret("v3-player-unavail")) {
		t.Fatalf("pending bet result leaks the player secret: %q", got)
	}
	if strings.Contains(got, "v3-house-unavail") || strings.Contains(got, hexSecret("v3-house-unavail")) {
		t.Fatalf("pending bet result leaks the house secret: %q", got)
	}

	// House reveal resolves the bet; the result appears.
	testing.SetRealm(testing.NewUserRealm(owner))
	HouseReveal(cross(cur), roundID, "v3-house-unavail")
	if f := resultFields(BetResult(betID)); f["result"] == "pending" {
		t.Fatal("resolved bet must report a terminal result")
	}

	// House revealed first, player silent: still unresolved, still
	// pending, house secret not echoed early.
	round2 := openRoundForTest(cur, "v3-house-unavail2")
	bet2 := placeHouseBet(cur, player, round2, int(BetLow), stake, "v3-player-unavail2")
	r2 := rounds[round2]
	testing.SetHeight(r2.BetDeadline + 1)
	testing.SetRealm(testing.NewUserRealm(owner))
	HouseReveal(cross(cur), round2, "v3-house-unavail2")
	got = assertPending(bet2, "house-revealed unresolved bet")
	if strings.Contains(got, "v3-house-unavail2") || strings.Contains(got, hexSecret("v3-house-unavail2")) {
		t.Fatalf("pending bet result leaks the house secret: %q", got)
	}
	// Close the round via the player's reveal.
	testing.SetRealm(testing.NewUserRealm(player))
	PlayerReveal(cross(cur), bet2, "v3-player-unavail2")
	if f := resultFields(BetResult(bet2)); f["result"] == "pending" {
		t.Fatal("bet resolved by player reveal must report a terminal result")
	}
}

func TestResultGettersReadOnly(cur realm, t *testing.T) {
	challenger := chain.PackageAddress("gno.land/r/test/v3-readonly-challenger")
	opponent := chain.PackageAddress("gno.land/r/test/v3-readonly-opponent")
	player := chain.PackageAddress("gno.land/r/test/v3-readonly-player")

	settledID := settleDuelForTest(cur, challenger, opponent, 100, "v3-readonly-c", "v3-readonly-o")
	openID := openDuelForTest(cur, challenger, 100, "v3-readonly-open")

	fundBankrollForTest(cur, 100000)
	roundID := openRoundForTest(cur, "v3-readonly-house")
	betID := placeHouseBet(cur, player, roundID, int(BetHigh), 1000, "v3-readonly-player-secret")

	before := ledgerBaseline()
	duelsBefore := map[int]Duel{}
	for k, d := range duels {
		duelsBefore[k] = *d
	}
	betsBefore := map[int]Wager{}
	for k, b := range bets {
		betsBefore[k] = *b
	}
	roundsBefore := map[int]HouseRound{}
	for k, r := range rounds {
		roundsBefore[k] = *r
	}

	_ = DuelResult(settledID)
	_ = DuelResult(openID)
	_ = BetResult(betID)

	if after := ledgerBaseline(); after != before {
		t.Fatalf("result getters changed ledgers: %+v -> %+v", before, after)
	}
	for k, d := range duels {
		if *d != duelsBefore[k] {
			t.Fatalf("result getters changed duel %d", k)
		}
	}
	for k, b := range bets {
		if *b != betsBefore[k] {
			t.Fatalf("result getters changed bet %d", k)
		}
	}
	for k, r := range rounds {
		if *r != roundsBefore[k] {
			t.Fatalf("result getters changed round %d", k)
		}
	}

	// Close the open duel and house round so no escrow leaks.
	testing.SetRealm(testing.NewUserRealm(challenger))
	CancelOpenDuel(cross(cur), openID)
	r := rounds[roundID]
	testing.SetHeight(r.BetDeadline + 1)
	testing.SetRealm(testing.NewUserRealm(player))
	PlayerReveal(cross(cur), betID, "v3-readonly-player-secret")
	testing.SetRealm(testing.NewUserRealm(owner))
	HouseReveal(cross(cur), roundID, "v3-readonly-house")
}
