// Package tavern_dice is a 1v1 dice-duel game for the Gno.land testnet.
//
// Two players lock equal stakes of GNOT in the realm. Each rolls one die
// (1-6); the higher roll takes the whole pot (2x the stake). On a tie both
// stakes are refunded. The realm takes no cut: every ugnot that goes in
// comes back out to the players.
//
// A duel expires after expiryBlocks blocks. Anyone can call RefundExpired
// on an expired, unsettled duel, so funds can never lock forever.
//
// Dice rolls are pseudo-random: sha256(block height, duel id, roller,
// nonce) mod 6 + 1. There is no VRF on Gno.land; a block proposer could
// in theory influence the outcome, and the second roller can estimate
// their own roll before sending it (worst case they refuse to roll and
// the duel expires to a refund). This is a testnet tavern game for small
// stakes, not a high-value lottery — see README.md.
package tavern_dice

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"strconv"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	denom = "ugnot"
	// minStake is 0.01 GNOT; maxStake is 1000 GNOT.
	minStake int64 = 10_000
	maxStake int64 = 1_000_000_000
	// expiryBlocks is how long a duel stays playable (open or active)
	// before anyone may refund it. 14_400 blocks at ~5s/block is ~20h.
	expiryBlocks int64 = 14_400
)

const (
	statusOpen      = "open"
	statusActive    = "active"
	statusFinished  = "finished"
	statusCancelled = "cancelled"
	statusExpired   = "expired"
)

// Duel is one dice duel between two players.
type Duel struct {
	ID             int
	Challenger     address
	Opponent       address
	Stake          int64 // ugnot, same for both players
	Status         string
	ChallengerRoll int // 0 = not rolled yet
	OpponentRoll   int // 0 = not rolled yet
	Winner         address
	CreatedHeight  int64
	ExpiresHeight  int64
}

// PlayerStats is the on-chain scoreboard entry for one address.
type PlayerStats struct {
	Duels  int
	Wins   int
	Losses int
	Ties   int
	Volume int64 // lifetime ugnot staked
}

var (
	duels     avl.Tree // duel ID (string) -> *Duel
	stats     avl.Tree // player address (string) -> *PlayerStats
	nextDuel  int
	rollNonce int64
	totalDueled int64 // lifetime ugnot staked across all duels
)

// CreateDuel opens a duel against opponent for the given stake.
// Send exactly `stake` ugnot with the call (gnokey -send).
// Returns the new duel ID.
func CreateDuel(cur realm, opponent address, stake int64) int {
	if !cur.Previous().IsUserCall() {
		panic("only direct user calls accepted")
	}
	caller := cur.Previous().Address()
	if opponent == address("") {
		panic("opponent address required")
	}
	if opponent == caller {
		panic("cannot duel yourself")
	}
	if stake < minStake || stake > maxStake {
		panic("stake out of range (0.01 - 1000 GNOT)")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent.AmountOf(denom) != stake {
		panic("send exactly the stake in ugnot")
	}

	nextDuel++
	id := nextDuel
	height := runtime.ChainHeight()
	duels.Set(strconv.Itoa(id), &Duel{
		ID:            id,
		Challenger:    caller,
		Opponent:      opponent,
		Stake:         stake,
		Status:        statusOpen,
		CreatedHeight: height,
		ExpiresHeight: height + expiryBlocks,
	})
	totalDueled += stake
	addVolume(caller, stake)
	return id
}

// AcceptDuel lets the challenged opponent join the duel.
// Send exactly the duel's stake in ugnot with the call.
func AcceptDuel(cur realm, id int) {
	if !cur.Previous().IsUserCall() {
		panic("only direct user calls accepted")
	}
	d := mustGetDuel(id)
	if d.Status != statusOpen {
		panic("duel is not open")
	}
	if runtime.ChainHeight() > d.ExpiresHeight {
		panic("duel expired; call RefundExpired instead")
	}
	caller := cur.Previous().Address()
	if caller != d.Opponent {
		panic("only the challenged opponent can accept")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent.AmountOf(denom) != d.Stake {
		panic("send exactly the duel stake in ugnot")
	}
	d.Status = statusActive
	totalDueled += d.Stake
	addVolume(caller, d.Stake)
}

// Roll rolls the caller's die (1-6) for an active duel.
// Returns the caller's roll. When both players have rolled, the duel
// settles immediately: higher roll takes the pot, a tie refunds both.
func Roll(cur realm, id int) int {
	if !cur.Previous().IsUserCall() {
		panic("only direct user calls accepted")
	}
	d := mustGetDuel(id)
	if d.Status != statusActive {
		panic("duel is not active")
	}
	if runtime.ChainHeight() > d.ExpiresHeight {
		panic("duel expired; call RefundExpired instead")
	}
	caller := cur.Previous().Address()
	var roll int
	if caller == d.Challenger {
		if d.ChallengerRoll != 0 {
			panic("challenger already rolled")
		}
		roll = rollDice(d.ID, caller)
		d.ChallengerRoll = roll
	} else if caller == d.Opponent {
		if d.OpponentRoll != 0 {
			panic("opponent already rolled")
		}
		roll = rollDice(d.ID, caller)
		d.OpponentRoll = roll
	} else {
		panic("only the two duelists can roll")
	}
	if d.ChallengerRoll != 0 && d.OpponentRoll != 0 {
		settle(cur, d)
	}
	return roll
}

// CancelDuel lets the challenger cancel an open (not yet accepted) duel
// and get the stake back in full.
func CancelDuel(cur realm, id int) {
	if !cur.Previous().IsUserCall() {
		panic("only direct user calls accepted")
	}
	d := mustGetDuel(id)
	if d.Status != statusOpen {
		panic("only an open duel can be cancelled")
	}
	if cur.Previous().Address() != d.Challenger {
		panic("only the challenger can cancel")
	}
	d.Status = statusCancelled
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(cur.Address(), d.Challenger,
		chain.NewCoins(chain.NewCoin(denom, d.Stake)))
}

// RefundExpired refunds the stakes of an expired duel that never settled.
// Anyone may call it; refunds always go to the duelists, never the caller.
func RefundExpired(cur realm, id int) {
	d := mustGetDuel(id)
	if d.Status != statusOpen && d.Status != statusActive {
		panic("duel already settled")
	}
	if runtime.ChainHeight() <= d.ExpiresHeight {
		panic("duel has not expired yet")
	}
	wasActive := d.Status == statusActive
	d.Status = statusExpired
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmAddr := cur.Address()
	banker_.SendCoins(realmAddr, d.Challenger,
		chain.NewCoins(chain.NewCoin(denom, d.Stake)))
	if wasActive {
		banker_.SendCoins(realmAddr, d.Opponent,
			chain.NewCoins(chain.NewCoin(denom, d.Stake)))
	}
}

// settle pays out a duel whose both dice have been rolled.
// Winner takes the whole pot (2x stake); a tie refunds both stakes.
func settle(cur realm, d *Duel) {
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmAddr := cur.Address()
	if d.ChallengerRoll > d.OpponentRoll {
		d.Winner = d.Challenger
		banker_.SendCoins(realmAddr, d.Challenger,
			chain.NewCoins(chain.NewCoin(denom, d.Stake*2)))
		recordWin(d.Challenger, d.Opponent)
	} else if d.OpponentRoll > d.ChallengerRoll {
		d.Winner = d.Opponent
		banker_.SendCoins(realmAddr, d.Opponent,
			chain.NewCoins(chain.NewCoin(denom, d.Stake*2)))
		recordWin(d.Opponent, d.Challenger)
	} else {
		// Tie: refund each stake.
		banker_.SendCoins(realmAddr, d.Challenger,
			chain.NewCoins(chain.NewCoin(denom, d.Stake)))
		banker_.SendCoins(realmAddr, d.Opponent,
			chain.NewCoins(chain.NewCoin(denom, d.Stake)))
		recordTie(d.Challenger, d.Opponent)
	}
	d.Status = statusFinished
}

// rollDice derives a die value (1-6) from the current block height,
// the duel, the roller and a realm-wide nonce so no two rolls share a seed.
func rollDice(duelID int, roller address) int {
	rollNonce++
	seed := ufmt.Sprintf("%d:%d:%s:%d",
		runtime.ChainHeight(), duelID, roller.String(), rollNonce)
	return diceFromSeed(seed)
}

// diceFromSeed is the pure part of rollDice, kept separate so unit tests
// can check range and determinism without chain context.
func diceFromSeed(seed string) int {
	sum := sha256.Sum256([]byte(seed))
	return int(sum[0])%6 + 1
}

// mustGetDuel loads a duel by ID or panics.
func mustGetDuel(id int) *Duel {
	d := duels.Get(strconv.Itoa(id))
	if d == nil {
		panic("unknown duel ID")
	}
	return d.(*Duel)
}

// getStats loads (or creates) the scoreboard entry for a player.
func getStats(p address) *PlayerStats {
	key := p.String()
	s := stats.Get(key)
	if s == nil {
		s = &PlayerStats{}
		stats.Set(key, s)
	}
	return s.(*PlayerStats)
}

func addVolume(p address, stake int64) {
	getStats(p).Volume += stake
}

func recordWin(winner, loser address) {
	w := getStats(winner)
	w.Duels++
	w.Wins++
	l := getStats(loser)
	l.Duels++
	l.Losses++
}

func recordTie(a, b address) {
	sa := getStats(a)
	sa.Duels++
	sa.Ties++
	sb := getStats(b)
	sb.Duels++
	sb.Ties++
}
