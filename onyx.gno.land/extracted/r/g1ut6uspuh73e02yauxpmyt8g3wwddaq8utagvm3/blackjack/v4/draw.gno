package blackjack

import (
	"encoding/hex"
	"strings"
	"time"

	"gno.land/p/g1v4v3y2zv9dj4vn7m3ye89gpksll63263fwm28z/drand/v0"
)

// Where the random numbers come from: drand's network "evmnet", run by independent organisations
// together, publishes one every three seconds, with a signature that only they can make together. This contract checks the
// signature by itself. So it does not matter who brings a number, only the right one is accepted.

const (
	// Wait is how far ahead of the chain's clock the number must be on which something depends, in seconds. Nobody may
	// know it when the bet is recorded. The clock of a block is that of the block before it, so it is late by as long as
	// the block took: at most 20.0 seconds in 60,000 blocks of onyx-1 without an upgrade. In the first block after the chain has stood still it is
	// late by as long as that took. See [prove] and [take] for what then holds.
	Wait = int64(40)

	// Fresh is how old the newest number this contract has seen may be when somebody bets, in seconds. So
	// nobody can bet on numbers that have stopped coming.
	Fresh = int64(3_600)

	// Expiry is how long after its number a bet can be settled, in seconds: 30 days. See [Expire].
	Expiry = int64(30 * 24 * 3_600)
)

// proven is when the newest number that this contract has seen was published.
var proven int64

func now() int64 { return time.Now().Unix() }

// nextRound returns the number of a draw that nobody can know yet. If a number has been shown that is newer than
// the chain's clock, then the clock is late, and the wait counts from that number.
func nextRound() int64 {
	t := now()
	if proven > t {
		t = proven
	}
	return int64(drand.RoundAt(t+Wait)) + 1
}

func timeOf(round int64) int64 { return drand.TimeOf(uint64(round)) }

// prove checks that signature is that of the given draw, and returns the draw's random value.
//
// A number that is further ahead of the clock than Wait shows that this block is late, and it is refused: the next block has the right clock. So
// nothing is ever settled in the block that recorded it, and in a late block nobody can bet, collect, and bet again.
func prove(round int64, signature string) [32]byte {
	sig, err := hex.DecodeString(signature)
	if err != nil || signature != strings.ToLower(signature) || round < 1 || !drand.Verify(uint64(round), sig) {
		panic("this is not the public random number of draw " + itoa(round))
	}
	t := timeOf(round)
	if t > now()+Wait {
		panic("this block is late; bring the number again with the next one")
	}
	if t > proven {
		proven = t
	}
	return drand.Randomness(sig)
}

// assertFresh refuses a bet if no recent number is known.
func assertFresh() {
	if now()-proven > Fresh {
		panic("bring a public random number of the last hour with this bet")
	}
}
