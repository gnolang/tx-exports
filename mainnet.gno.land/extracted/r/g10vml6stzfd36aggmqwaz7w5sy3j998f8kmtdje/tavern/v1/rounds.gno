package tavern

import (
	"chain"
	"chain/runtime"
	"strconv"

	"gno.land/p/g10vml6stzfd36aggmqwaz7w5sy3j998f8kmtdje/fairness"
)

// Round lifecycle (heights are block heights):
//
//	OpenRound/Advance  ->  the round waits, open, until the first bet
//	->  first bet at h1 sets ClosesAt = h1 + BettingBlocks; bets while height < ClosesAt
//	->  Reveal/Advance while ClosesAt <= height <= ClosesAt + RevealTimeout
//	->  otherwise each player may ClaimTimeout and gets the bet's MaxPayout.
//
// Starting the countdown at the first bet means an idle table costs the
// house nothing: no round closes, so no transaction is needed. It does not
// weaken fairness: the house committed before any bet, whatever the window.
//
// Every player gets an independent number:
//
//	n = fairness.Derive(seed, roundID, player, clientSeed, 38)   // 37 means 00
//
// so no bet (not even one placed by the house) can change another
// player's number. See the fairness package for the full argument.
//
// Storage: on mainnet every stored byte locks GNOT that is never refunded
// (ugnot is a restricted denom), so rounds live in a ring of RoundSlots
// reusable Round objects. Opening round N rewrites slot N % RoundSlots in
// place: after the first RoundSlots rounds the house pays gas only.

const (
	BettingBlocks    int64 = 12  // ~45 s at ~3.6 s per block
	RevealTimeout    int64 = 100 // ~6 min after the close
	MaxBetsPerRound        = 30
	MaxClientSeedLen       = 64
	RoundSlots             = 32 // rounds kept on-chain; older ones are overwritten
	MaxPlayerHistory       = 10
)

type BetStatus int

const (
	BetPending BetStatus = iota
	BetSettled
	BetTimedOut
)

func (s BetStatus) String() string {
	switch s {
	case BetSettled:
		return "settled"
	case BetTimedOut:
		return "timedout"
	}
	return "pending"
}

// Bet and Round keep hashes and wagers as compact strings: Gno persists
// strings far more cheaply than byte arrays or slices of structs, and every
// stored byte locks a storage deposit (100 ugnot per byte).
type Bet struct {
	Player     address
	ClientSeed string
	Wagers     string // canonical form, e.g. "straight:17:10,red:20"
	Stake      int64
	MaxPayout  int64
	Result     int // 0..37 once settled (37 = 00), -1 before
	Payout     int64
	Status     BetStatus
}

type Round struct {
	ID       uint64
	Commit   string // hex of sha256(seed)
	OpenedAt int64
	ClosesAt int64  // 0 until the first bet starts the countdown
	Seed     string // hex, "" until revealed
	Bets     []*Bet
}

// Revealed reports whether the house seed was revealed and bets settled.
func (r *Round) Revealed() bool { return r.Seed != "" }

// Phase returns "open", "closed" (waiting for reveal), "revealed" or
// "expired" (reveal window passed, players can claim timeouts).
func (r *Round) Phase(height int64) string {
	switch {
	case r.Revealed():
		return "revealed"
	case r.ClosesAt == 0 || height < r.ClosesAt:
		return "open"
	case height <= r.ClosesAt+RevealTimeout:
		return "closed"
	}
	return "expired"
}

func (r *Round) betOf(player address) *Bet {
	for _, b := range r.Bets {
		if b.Player == player {
			return b
		}
	}
	return nil
}

var (
	// epoch is the block height at which this realm was deployed. The house
	// derives each round seed from (realm path, epoch, round ID), so a
	// redeployment that restarts round IDs at 1 never reuses a seed that was
	// already revealed.
	epoch = runtime.ChainHeight()

	roundRing    = make([]*Round, RoundSlots) // slot id % RoundSlots, reused in place
	currentRound uint64                       // 0 = no round yet
	lastRevealed uint64

	// Statistics over every settled bet.
	numberCounts = make([]int64, Pockets)
	totalSpins   int64
	totalStaked  int64
	totalPaid    int64
)

// OpenRound opens the next round with the house commitment (hex of
// sha256(seed)). House only. The previous round must be revealed or expired.
func OpenRound(cur realm, commitHex string) uint64 {
	assertHouse(cur)
	return openRound(commitHex)
}

// Reveal reveals the seed of a closed round and settles all its bets.
// House only.
func Reveal(cur realm, roundID uint64, seedHex string) {
	assertHouse(cur)
	revealRound(roundID, seedHex)
}

// Advance reveals the current round and opens the next one in a single
// transaction: the orchestrator's normal heartbeat. House only.
func Advance(cur realm, seedHex string, nextCommitHex string) uint64 {
	assertHouse(cur)
	revealRound(currentRound, seedHex)
	return openRound(nextCommitHex)
}

// PlaceBet places the caller's bet in the open round. One bet per player
// and round; a bet may hold several wagers, e.g. "straight:17:100,red:50".
// clientSeed is chosen by the player (1..64 printable ASCII characters).
func PlaceBet(cur realm, roundID uint64, clientSeed string, wagers string) {
	caller := callerOf(cur)
	r := mustRound(roundID)
	h := runtime.ChainHeight()
	if roundID != currentRound || r.Phase(h) != "open" {
		panic("round " + strconv.FormatUint(roundID, 10) + " is not open for bets")
	}
	if len(r.Bets) >= MaxBetsPerRound {
		panic("round is full")
	}
	if r.betOf(caller) != nil {
		panic("already bet in this round")
	}
	validateClientSeed(clientSeed)
	ws, stake := ParseWagers(wagers)
	maxPayout := MaxPayout(ws)

	p := getPlayer(caller)
	if p == nil || p.Balance < stake {
		panic("insufficient chips: use Faucet")
	}
	if bank+stake < reserved+maxPayout {
		panic("the bank cannot cover this bet right now")
	}

	if len(r.Bets) == 0 {
		r.ClosesAt = h + BettingBlocks // the first bet starts the countdown
	}
	p.Balance -= stake
	bank += stake
	reserved += maxPayout
	// Reuse a Bet object left in this ring slot by an older round, if any.
	n := len(r.Bets)
	var b *Bet
	if n < cap(r.Bets) {
		b = r.Bets[:n+1][n]
	}
	if b == nil {
		b = &Bet{}
		r.Bets = append(r.Bets, b)
	} else {
		r.Bets = r.Bets[:n+1]
	}
	b.Player = caller
	b.ClientSeed = clientSeed
	b.Wagers = wagersString(ws)
	b.Stake = stake
	b.MaxPayout = maxPayout
	b.Result = -1
	b.Payout = 0
	b.Status = BetPending
	p.addRound(roundID)
	totalStaked += stake
	chain.Emit("BetPlaced",
		"round", strconv.FormatUint(roundID, 10),
		"player", caller.String(),
		"stake", strconv.FormatInt(stake, 10))
}

// ClaimTimeout pays the caller the MaxPayout of their bet when the house
// did not reveal the round within RevealTimeout blocks after the close.
func ClaimTimeout(cur realm, roundID uint64) int64 {
	caller := callerOf(cur)
	r := mustRound(roundID)
	if r.Phase(runtime.ChainHeight()) != "expired" {
		panic("round is not expired")
	}
	b := r.betOf(caller)
	if b == nil || b.Status != BetPending {
		panic("no pending bet in this round")
	}
	b.Status = BetTimedOut
	b.Payout = b.MaxPayout
	bank -= b.MaxPayout
	reserved -= b.MaxPayout
	getOrCreatePlayer(caller).Balance += b.MaxPayout
	totalPaid += b.MaxPayout
	chain.Emit("TimeoutClaimed",
		"round", strconv.FormatUint(roundID, 10),
		"player", caller.String(),
		"payout", strconv.FormatInt(b.MaxPayout, 10))
	return b.MaxPayout
}

func openRound(commitHex string) uint64 {
	commit, err := fairness.ParseHex32(commitHex)
	if err != nil {
		panic("invalid commit: " + err.Error())
	}
	h := runtime.ChainHeight()
	if currentRound != 0 {
		prev := mustRound(currentRound)
		if ph := prev.Phase(h); ph != "revealed" && ph != "expired" {
			panic("round " + strconv.FormatUint(currentRound, 10) + " is still " + ph)
		}
	}
	id := currentRound + 1
	slot := int(id % RoundSlots)
	r := roundRing[slot]
	if r == nil {
		r = &Round{}
		roundRing[slot] = r
	} else {
		settleLeftovers(r, h)
	}
	// Rewrite the reused object field by field: no new object is stored.
	r.ID = id
	r.Commit = fairness.Hex(commit[:])
	r.OpenedAt = h
	r.ClosesAt = 0
	r.Seed = ""
	r.Bets = r.Bets[:0] // keep the Bet objects: the next bets reuse them
	currentRound = id
	chain.Emit("RoundOpened",
		"round", strconv.FormatUint(id, 10),
		"commit", commitHex)
	return id
}

func revealRound(roundID uint64, seedHex string) {
	r := mustRound(roundID)
	switch ph := r.Phase(runtime.ChainHeight()); ph {
	case "closed":
	case "open":
		panic("round is still open")
	default:
		panic("round is " + ph)
	}
	seed, err := fairness.ParseHex32(seedHex)
	if err != nil {
		panic("invalid seed: " + err.Error())
	}
	commit, _ := fairness.ParseHex32(r.Commit)
	if !fairness.VerifyCommit(seed[:], commit) {
		panic("seed does not match the commitment")
	}
	r.Seed = fairness.Hex(seed[:])
	for _, b := range r.Bets {
		n := int(fairness.Derive(seed[:], r.ID, b.Player.String(), b.ClientSeed, Pockets))
		ws, _ := ParseWagers(b.Wagers)
		pay := Payout(ws, n)
		b.Result = n
		b.Payout = pay
		b.Status = BetSettled
		bank -= pay
		reserved -= b.MaxPayout
		getOrCreatePlayer(b.Player).Balance += pay
		numberCounts[n]++
		totalSpins++
		totalPaid += pay
	}
	lastRevealed = roundID
	chain.Emit("RoundRevealed",
		"round", strconv.FormatUint(roundID, 10),
		"seed", seedHex,
		"bets", strconv.Itoa(len(r.Bets)))
}

// settleLeftovers runs before a ring slot is reused. A round RoundSlots
// rounds old was revealed, or expired: then any bet whose player never
// claimed the timeout is paid its MaxPayout now, as the claim would have.
func settleLeftovers(r *Round, h int64) {
	if ph := r.Phase(h); ph != "revealed" && ph != "expired" {
		panic("round slot still in use") // unreachable: older rounds are finished
	}
	for _, b := range r.Bets {
		if b.Status != BetPending {
			continue
		}
		b.Status = BetTimedOut
		b.Payout = b.MaxPayout
		bank -= b.MaxPayout
		reserved -= b.MaxPayout
		getOrCreatePlayer(b.Player).Balance += b.MaxPayout
		totalPaid += b.MaxPayout
		chain.Emit("TimeoutPaid",
			"round", strconv.FormatUint(r.ID, 10),
			"player", b.Player.String(),
			"payout", strconv.FormatInt(b.MaxPayout, 10))
	}
}

// getRound returns round id if it is still in the ring.
func getRound(id uint64) *Round {
	if id == 0 {
		return nil
	}
	r := roundRing[int(id%RoundSlots)]
	if r == nil || r.ID != id {
		return nil
	}
	return r
}

func mustRound(id uint64) *Round {
	r := getRound(id)
	if r == nil {
		panic("unknown round " + strconv.FormatUint(id, 10))
	}
	return r
}

// roundKey zero-pads the ID so that the tree keeps rounds in order.
func roundKey(id uint64) string {
	s := strconv.FormatUint(id, 10)
	for len(s) < 20 {
		s = "0" + s
	}
	return s
}

func validateClientSeed(s string) {
	if len(s) == 0 || len(s) > MaxClientSeedLen {
		panic("client seed must be 1.." + strconv.Itoa(MaxClientSeedLen) + " characters")
	}
	for i := 0; i < len(s); i++ {
		if s[i] < 0x21 || s[i] > 0x7e {
			panic("client seed must be printable ASCII without spaces")
		}
	}
}
