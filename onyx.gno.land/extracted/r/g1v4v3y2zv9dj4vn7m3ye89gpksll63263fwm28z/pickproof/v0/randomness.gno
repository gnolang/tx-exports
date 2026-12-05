package pickproof

import (
	"chain"
	"encoding/hex"
	"strconv"
	"time"

	"gno.land/p/g1v4v3y2zv9dj4vn7m3ye89gpksll63263fwm28z/fairdraw/v0"
	"gno.land/r/g1v4v3y2zv9dj4vn7m3ye89gpksll63263fwm28z/drand/v0"
)

// Draw orders the frozen entries with the delivered, on-chain-verified drand
// randomness. Anyone can call it; it runs once per round.
func Draw(cur realm, id string) {
	r := mustGet(id)
	if r.State != StateAwaitingRandomness {
		panic("round is not waiting for randomness")
	}
	// drand.Get only returns a value after r/drand verified the beacon's BLS
	// signature for the exact round this request was pinned to.
	rnd, ok := drand.Get(r.RequestID)
	if !ok {
		panic("randomness not delivered yet; a relayer must submit drand round " + strconv.FormatUint(r.DrandRound, 10))
	}

	res := fairdraw.Draw(rnd, r.ID, entryStrings(r.Entries), r.Slots)
	r.Randomness = hex.EncodeToString(rnd[:])
	r.Seed = hex.EncodeToString(res.Seed[:])
	r.Order = make([]address, len(res.Ordered))
	for i, s := range res.Ordered {
		r.Order[i] = address(s)
	}
	now := time.Now().Unix()
	r.DrawnAt = now
	transition(r, StateClaiming)
	startClaims(r, now)
	chain.Emit("Drawn", "id", id, "seed", r.Seed)
}

// CancelStuck ends a round whose randomness never arrived within
// RandomnessTimeout of Close. Anyone can call it. Nobody wins and every
// deposit is refunded, so a missing relayer can never lock funds. It never
// falls back to weaker randomness.
func CancelStuck(cur realm, id string) {
	r := mustGet(id)
	if r.State != StateAwaitingRandomness {
		panic("round is not waiting for randomness")
	}
	if _, ok := drand.Get(r.RequestID); ok {
		panic("randomness is available: call Draw")
	}
	now := time.Now().Unix()
	if now <= r.ClosedAt+RandomnessTimeout {
		panic("randomness timeout has not passed")
	}
	r.CancelReason = "randomness was not delivered within 24 hours"
	cancel(r, now)
}
