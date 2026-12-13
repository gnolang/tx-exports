// Realm goaljar implements GoalJar: on-chain savings jars.
//
// Anyone can create a jar with a name, a GNOT target and a deadline
// (block height). Anyone can chip test GNOT in. If the target is met,
// the creator — and only the creator — can release the pot. If the
// deadline passes with the target missed, every contributor can take
// back exactly what they put in.
//
// All state-machine rules live in the pure package
// gno.land/p/g123a7md9ktmj0946s3c3kmkzlvlfrslfdlxet5v/goaljar (unit-tested without a chain). This realm
// is only the thin chain layer: storage, caller authentication, coin
// movement and rendering.
package goaljar

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"

	jar "gno.land/p/g123a7md9ktmj0946s3c3kmkzlvlfrslfdlxet5v/goaljar"
)

// denomUGNOT is the only denomination jars accept and pay out.
const denomUGNOT = "ugnot"

var (
	jars     = make(map[int]*jar.Jar)
	jarCount int
)

// CreateJar creates a new savings jar owned by the caller and
// returns its ID. target is in ugnot (1 GNOT = 1,000,000 ugnot);
// deadline is a block height in the future.
func CreateJar(cur realm, name string, target int64, deadline int64) int {
	creator := callerOf(cur)
	j, err := jar.NewJar(
		jarCount+1,
		name,
		creator.String(),
		target,
		deadline,
		runtime.ChainHeight(),
	)
	if err != nil {
		panic(err)
	}
	jarCount++
	jars[j.ID()] = j
	return j.ID()
}

// ChipIn chips the ugnot sent with this call into jar id. The full
// sent amount is credited to the caller. Aborts (refunding the send)
// if the jar is closed, released, or no ugnot was sent.
func ChipIn(cur realm, id int) {
	contributor := callerOf(cur)
	j := mustJar(id)
	amount := sentUGNOT()
	if amount <= 0 {
		panic("goaljar: chip in by sending ugnot with the call")
	}
	if err := j.ChipIn(contributor.String(), amount, runtime.ChainHeight()); err != nil {
		panic(err)
	}
}

// Release pays the whole pot of jar id to its creator. Aborts unless
// the caller is the creator and the goal has been reached. Returns
// the amount paid out, in ugnot.
func Release(cur realm, id int) int64 {
	caller := callerOf(cur)
	j := mustJar(id)
	pot, err := j.Release(caller.String(), runtime.ChainHeight())
	if err != nil {
		panic(err)
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), caller, chain.NewCoins(chain.NewCoin(denomUGNOT, pot)))
	return pot
}

// Refund pays the caller back exactly their own total contribution
// to jar id. Aborts unless the deadline has passed with the goal
// missed and the caller still has an un-refunded contribution.
// Returns the amount paid back, in ugnot.
func Refund(cur realm, id int) int64 {
	caller := callerOf(cur)
	j := mustJar(id)
	amount, err := j.Refund(caller.String(), runtime.ChainHeight())
	if err != nil {
		panic(err)
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), caller, chain.NewCoins(chain.NewCoin(denomUGNOT, amount)))
	return amount
}

// JarCount returns how many jars have ever been created.
func JarCount(_ realm) int {
	return jarCount
}

// callerOf returns the address that directly called this realm and
// requires the call to come straight from a user (maketx call), not
// from another realm or an ephemeral run. Coin envelopes only
// describe coins that actually landed here for direct user calls,
// which is what keeps ChipIn/Release/Refund safe.
func callerOf(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("goaljar: only direct user calls are accepted")
	}
	return prev.Address()
}

// sentUGNOT totals the ugnot attached to the current call envelope.
func sentUGNOT() int64 {
	var total int64
	for _, c := range unsafe.OriginSend() {
		if c.Denom == denomUGNOT {
			total += c.Amount
		}
	}
	return total
}

// mustJar loads jar id or aborts.
func mustJar(id int) *jar.Jar {
	j, ok := jars[id]
	if !ok {
		panic("goaljar: jar not found")
	}
	return j
}
