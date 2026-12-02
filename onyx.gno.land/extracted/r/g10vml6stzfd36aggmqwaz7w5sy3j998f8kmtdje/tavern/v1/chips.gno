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
	LastFaucet int64    // block height of the last faucet claim, 0 = never
	Rounds     []uint64 // last MaxPlayerHistory rounds the player bet in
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
