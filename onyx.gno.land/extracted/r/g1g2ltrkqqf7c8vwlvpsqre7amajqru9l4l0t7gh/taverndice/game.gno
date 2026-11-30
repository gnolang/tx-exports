package taverndice

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"errors"
	"time"

	"chain/banker"

	"gno.land/p/nt/treasury/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Game constants.
const (
	minStake   int64 = 100     // 100 ugnot minimum wager
	maxStake   int64 = 100_000 // 100000 ugnot maximum wager per roll
	winPoints  int64 = 10      // base points for a win
	drawPoints int64 = 2       // points for a draw
	streak2At  int   = 3       // streak multiplier x2 from 3 wins
	streak3At  int   = 5       // streak multiplier x3 from 5 wins
	denom            = "ugnot" // native coin
)

// Realm state. Top-level variables persist after each transaction.
var (
	players      []*Player
	rounds       []*Round
	totalRounds  int64
	pot          int64 // ugnot the realm owes out of lost wagers
	roundCounter int64
	tr           *treasury.Treasury // lazy-initialized (see getTreasury)
)

// getTreasury builds the coin treasury once, owned by this realm.
// Lazy so unit tests (which never touch coins) do not need a bank.
// The live cur is threaded in because NewBanker needs the current realm.
func getTreasury(cur realm) *treasury.Treasury {
	if tr != nil {
		return tr
	}
	owner := unsafe.CurrentRealm().Address()
	coinsBanker, err := treasury.NewCoinsBankerWithOwner(
		owner,
		banker.NewBanker(banker.BankerTypeRealmSend, cur),
	)
	if err != nil {
		panic(err)
	}
	t, err := treasury.New(
		[]treasury.Banker{coinsBanker},
		unsafe.CurrentRealm().PkgPath(),
	)
	if err != nil {
		panic(err)
	}
	tr = t
	return tr
}

// sendUgnot pays amount ugnot from this realm to `to`.
func sendUgnot(cur realm, to address, amount int64) {
	p := treasury.NewCoinsPayment(
		chain.Coins{{Denom: denom, Amount: amount}}, to)
	if err := getTreasury(cur).Send(0, cur, p); err != nil {
		panic(err)
	}
}

// hashSeed is a small FNV-1a hash. Gno has no secure on-chain randomness;
// this is testnet-grade pseudo-randomness, stated openly in the README.
func hashSeed(seed string) uint64 {
	var h uint64 = 14695981039346656037
	for i := 0; i < len(seed); i++ {
		h ^= uint64(seed[i])
		h *= 1099511628211
	}
	return h
}

// rollDice returns 3 dice (1-6) derived from a seed string.
func rollDice(seed string) [3]int {
	h := hashSeed(seed)
	return [3]int{
		int(h%6) + 1,
		int((h>>8)%6) + 1,
		int((h>>16)%6) + 1,
	}
}

func diceTotal(d [3]int) int { return d[0] + d[1] + d[2] }

// isHappyHour reports whether the current block hour is a happy hour:
// every 4th hour (00, 04, 08, 12, 16, 20 UTC) wins pay double points.
func isHappyHour() bool {
	return time.Now().Hour()%4 == 0
}

// findPlayer returns the record for addr, creating it on first play.
func findPlayer(addr address) *Player {
	for _, p := range players {
		if p.addr == addr {
			return p
		}
	}
	p := &Player{addr: addr}
	players = append(players, p)
	return p
}

// scoreRound applies an outcome to a player record and returns the
// points earned. Pure logic, fully unit-tested.
func scoreRound(p *Player, outcome string, happy bool) int64 {
	switch outcome {
	case "win":
		p.wins++
		p.streak++
		if p.streak > p.bestStreak {
			p.bestStreak = p.streak
		}
		p.mugs++
		pts := winPoints
		if p.streak >= streak3At {
			pts *= 3
		} else if p.streak >= streak2At {
			pts *= 2
		}
		if happy {
			pts *= 2
		}
		p.points += pts
		return pts
	case "lose":
		p.losses++
		p.streak = 0
		return 0
	default: // draw
		p.draws++
		p.points += drawPoints
		return drawPoints
	}
}

// FundPot tops up the wager pot with ugnot attached to this call
// (-send). Anyone may fund it — the pot only ever pays future winners,
// so funding it is a donation to the house. The pot is the realm's own
// accounting of what it owes future winners; the coins stay in the
// realm's account until a win pays them out.
//
// Without seed funding no wager can ever be accepted (pot starts at 0),
// so the deployer funds the pot once after deploy.
func FundPot(cur realm) string {
	runtime.AssertOriginCall()
	var amount int64
	for _, c := range unsafe.OriginSend() {
		if c.Denom == denom {
			amount += c.Amount
		} else {
			panic(errors.New("only ugnot is accepted here"))
		}
	}
	if amount <= 0 {
		panic(errors.New("attach ugnot with -send to fund the pot"))
	}
	pot += amount
	return ufmt.Sprintf("pot funded: +%d ugnot (total pot %d)", amount, pot)
}

// Roll plays one round against the Tavern Keeper.
// Attach ugnot with the call (-send) to wager: win pays 2x the stake
// from the pot, lose sends the stake to the pot. No coins attached =
// a free round. A wager is only accepted when the pot can cover the
// win (pot >= stake); otherwise the transaction fails and no coins move.
//
// Payment safety: AssertOriginCall + the IsUserCall check make sure the
// call comes directly from a user (no intermediate realm can spend or
// observe the envelope first), and the stake is read from
// unsafe.OriginSend(), the actual coin envelope of this transaction.
func Roll(cur realm) string {
	runtime.AssertOriginCall()
	if !unsafe.PreviousRealm().IsUserCall() {
		panic(errors.New("Roll must be called directly by a user"))
	}
	caller := cur.Previous().Address()

	// --- validate the wager BEFORE touching any state ---
	// (in Gno, returning an error does not revert state, so we panic
	// on bad input to make the whole transaction fail cleanly)
	var stake int64
	for _, c := range unsafe.OriginSend() {
		if c.Denom == denom {
			stake += c.Amount
		} else {
			panic(errors.New("only ugnot is accepted here"))
		}
	}
	if stake < 0 {
		panic(errors.New("negative stake"))
	}
	if stake > 0 {
		if stake < minStake {
			panic(ufmt.Sprintf("minimum wager is %d ugnot", minStake))
		}
		if stake > maxStake {
			panic(ufmt.Sprintf("maximum wager is %d ugnot", maxStake))
		}
		if pot < stake {
			panic(ufmt.Sprintf("the pot (%d ugnot) cannot cover this wager yet; try a smaller stake or a free round", pot))
		}
	}

	// --- roll ---
	// Seed mixes caller, block height, block time and a counter. This is
	// testnet-grade pseudo-randomness, NOT secure randomness — no real
	// money is at stake and the README says so openly.
	roundCounter++
	now := time.Now()
	seedBase := ufmt.Sprintf("%s|%d|%d|%d", caller.String(), runtime.ChainHeight(), now.UnixNano(), roundCounter)
	pDice := rollDice(seedBase + "|player")
	kDice := rollDice(seedBase + "|keeper")
	pTotal := diceTotal(pDice)
	kTotal := diceTotal(kDice)

	outcome := "draw"
	if pTotal > kTotal {
		outcome = "win"
	} else if pTotal < kTotal {
		outcome = "lose"
	}

	happy := isHappyHour()
	p := findPlayer(caller)
	pts := scoreRound(p, outcome, happy)

	// --- settle the wager ---
	var payout int64
	if stake > 0 {
		p.wagered += stake
		switch outcome {
		case "win":
			payout = 2 * stake
			pot -= stake // winnings come from the pot; the stake itself is returned
			p.wonBack += payout
			sendUgnot(cur, caller, payout)
		case "lose":
			pot += stake
		default: // draw: stake back, no win, no loss
			payout = stake
			p.wonBack += payout
			sendUgnot(cur, caller, payout)
		}
	}

	totalRounds++
	rounds = append(rounds, &Round{
		player:   caller,
		pDice:    pDice,
		kDice:    kDice,
		pTotal:   pTotal,
		kTotal:   kTotal,
		outcome:  outcome,
		stake:    stake,
		payout:   payout,
		points:   pts,
		happy:    happy,
		playedAt: now,
	})
	if len(rounds) > 10 {
		rounds = rounds[len(rounds)-10:]
	}

	return ufmt.Sprintf(
		"You rolled %d+%d+%d=%d, Keeper rolled %d+%d+%d=%d: %s! (+%d points, streak %d)",
		pDice[0], pDice[1], pDice[2], pTotal,
		kDice[0], kDice[1], kDice[2], kTotal,
		outcome, pts, p.streak,
	)
}

// --- read-only helpers (no realm crossing needed) ---

// Pot returns the ugnot currently in the wager pot.
func Pot() int64 { return pot }

// TotalRounds returns how many rounds have been played.
func TotalRounds() int64 { return totalRounds }

// Leaderboard returns the top n players by points (n capped at 10).
func Leaderboard(n int) []*Player {
	if n > 10 {
		n = 10
	}
	if n < 0 {
		n = 0
	}
	// insertion sort, best first (player count is small)
	sorted := make([]*Player, len(players))
	copy(sorted, players)
	for i := 1; i < len(sorted); i++ {
		for j := i; j > 0 && sorted[j].points > sorted[j-1].points; j-- {
			sorted[j], sorted[j-1] = sorted[j-1], sorted[j]
		}
	}
	if n > len(sorted) {
		n = len(sorted)
	}
	return sorted[:n]
}

// PlayerStats returns one player's record, or nil if never played.
func PlayerStats(addr address) *Player {
	for _, p := range players {
		if p.addr == addr {
			return p
		}
	}
	return nil
}

// RecentRounds returns the last n rounds (n capped at 10).
func RecentRounds(n int) []*Round {
	if n > 10 {
		n = 10
	}
	if n > len(rounds) {
		n = len(rounds)
	}
	if n <= 0 {
		return nil
	}
	return rounds[len(rounds)-n:]
}
