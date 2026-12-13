package tavern

import (
	"chain"
	"chain/runtime"
	"strconv"

	"gno.land/p/nt/avl/v0"
)

// Chips (TAV) have no monetary value: players get them free from the
// faucet and they cannot be redeemed. Balances live inside this realm.

const (
	FaucetAmount   int64 = 1000
	FaucetCooldown int64 = 1000 // blocks (~1 h at ~3.6 s per block)
)

// Player is the per-address state.
type Player struct {
	Balance    int64
	LastFaucet int64 // block height of the last faucet claim, 0 = never

	// Histories are fixed-size rings inside the record, and the open hand a
	// plain field: recording a bet or a hand never allocates new storage
	// (on mainnet every stored byte costs GNOT that is never refunded).
	RoundHist  [MaxPlayerHistory]uint64 // rounds the player bet in
	RoundN     int                      // rounds recorded so far
	HandHist   [BJHistory]uint64        // hands the player played
	HandN      int
	ActiveHand uint64 // open blackjack hand, 0 = none
}

func (p *Player) addRound(id uint64) {
	p.RoundHist[p.RoundN%MaxPlayerHistory] = id
	p.RoundN++
}

func (p *Player) addHand(id uint64) {
	p.HandHist[p.HandN%BJHistory] = id
	p.HandN++
}

// RecentRounds returns the rounds the player bet in, newest first.
func (p *Player) RecentRounds() []uint64 {
	n := p.RoundN
	if n > MaxPlayerHistory {
		n = MaxPlayerHistory
	}
	out := make([]uint64, 0, n)
	for i := 1; i <= n; i++ {
		out = append(out, p.RoundHist[(p.RoundN-i)%MaxPlayerHistory])
	}
	return out
}

// RecentHands returns the player's hands, newest first.
func (p *Player) RecentHands() []uint64 {
	n := p.HandN
	if n > BJHistory {
		n = BJHistory
	}
	out := make([]uint64, 0, n)
	for i := 1; i <= n; i++ {
		out = append(out, p.HandHist[(p.HandN-i)%BJHistory])
	}
	return out
}

var (
	// house is the orchestrator account: it opens and reveals rounds and
	// funds the bank.
	house = address("g10vml6stzfd36aggmqwaz7w5sy3j998f8kmtdje")

	players = avl.NewTree() // address string -> *Player

	// bank holds the house chips. reserved is the sum of the maximum payout
	// of every pending bet; the realm keeps bank >= reserved at all times.
	bank     int64
	reserved int64
)

// Faucet gives FaucetAmount chips to the caller, at most once every
// FaucetCooldown blocks.
func Faucet(cur realm) int64 {
	caller := callerOf(cur)
	p := getOrCreatePlayer(caller)
	h := runtime.ChainHeight()
	if p.LastFaucet != 0 && h < p.LastFaucet+FaucetCooldown {
		panic("faucet cooldown: try again at block " + strconv.FormatInt(p.LastFaucet+FaucetCooldown, 10))
	}
	p.LastFaucet = h
	p.Balance += FaucetAmount
	chain.Emit("Faucet", "player", caller.String(), "amount", strconv.FormatInt(FaucetAmount, 10))
	return p.Balance
}

// FundBank mints amount chips into the house bank. House only.
func FundBank(cur realm, amount int64) int64 {
	assertHouse(cur)
	if amount <= 0 {
		panic("amount must be positive")
	}
	bank += amount
	chain.Emit("FundBank", "amount", strconv.FormatInt(amount, 10))
	return bank
}

func getPlayer(addr address) *Player {
	v := players.Get(addr.String())
	if v == nil {
		return nil
	}
	return v.(*Player)
}

func getOrCreatePlayer(addr address) *Player {
	if p := getPlayer(addr); p != nil {
		return p
	}
	p := &Player{}
	players.Set(addr.String(), p)
	return p
}

func callerOf(cur realm) address {
	if !cur.IsCurrent() {
		panic("invalid realm")
	}
	return cur.Previous().Address()
}

func assertHouse(cur realm) {
	if callerOf(cur) != house {
		panic("house only")
	}
}
