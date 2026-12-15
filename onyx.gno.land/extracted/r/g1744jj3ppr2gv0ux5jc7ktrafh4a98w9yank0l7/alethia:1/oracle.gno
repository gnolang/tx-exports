// Package alethia implements the Alethia Optimistic Oracle & Bonded Truth Layer.
//
// Anyone can propose a factual claim by posting a ugnot bond. If undisputed during
// the liveness window, the claim settles as canonical on-chain truth and the bond is
// returned. If disputed by a challenger matching the bond, an arbiter panel resolves
// the dispute and awards both bonds to the truthful party.
package alethia

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/g1744jj3ppr2gv0ux5jc7ktrafh4a98w9yank0l7/alethia"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)

var (
	assertions *avl.Tree
	idGen      seqid.ID

	arbiter address
	minBond int64

	totalOpen        int64
	totalDisputed    int64
	totalSettled     int64
	totalBondedUgnot int64
)

func init(cur realm) {
	assertions = avl.NewTree()
	minBond = alethia.DefaultMinBond
	// Bind arbiter to the realm deployer; can be transferred to a DAO/multisig via SetArbiter.
	arbiter = cur.Previous().Address()
}

// SetArbiter transfers dispute-resolution authority to a new arbiter or DAO address.
func SetArbiter(cur realm, newArbiter address) {
	if !newArbiter.IsValid() {
		panic("alethia: invalid arbiter address")
	}
	if cur.Previous().Address() != arbiter {
		panic(alethia.ErrUnauthorized)
	}
	arbiter = newArbiter
	chain.Emit("ArbiterUpdated", "arbiter", newArbiter.String())
}

// SetMinBond updates the minimum ugnot bond required to propose an assertion.
func SetMinBond(cur realm, newMinBond int64) {
	if cur.Previous().Address() != arbiter {
		panic(alethia.ErrUnauthorized)
	}
	if newMinBond <= 0 {
		panic(alethia.ErrInsufficientBond)
	}
	minBond = newMinBond
	chain.Emit("MinBondUpdated", "minBond", strconv.FormatInt(newMinBond, 10))
}

// AssertTruth proposes a factual claim backed by a ugnot bond.
// If livenessBlocks is 0, alethia.DefaultLivenessBlocks is used.
func AssertTruth(cur realm, claim string, livenessBlocks int64) uint64 {
	if err := alethia.ValidateClaim(claim); err != nil {
		panic(err)
	}
	if livenessBlocks == 0 {
		livenessBlocks = alethia.DefaultLivenessBlocks
	}
	if err := alethia.ValidateLiveness(livenessBlocks); err != nil {
		panic(err)
	}

	sent := unsafe.OriginSend()
	bond := sent.AmountOf("ugnot")
	if bond < minBond {
		panic(alethia.ErrInsufficientBond)
	}

	// If arbiter has not been explicitly claimed yet, bind it to the first caller/deployer or keep explicit SetArbiter.
	id := uint64(idGen.Next())
	height := runtime.ChainHeight()
	proposer := cur.Previous().Address()

	a := alethia.Assertion{
		ID:             id,
		Claim:          claim,
		Proposer:       proposer,
		Bond:           bond,
		LivenessBlocks: livenessBlocks,
		CreatedHeight:  height,
		ExpiryHeight:   height + livenessBlocks,
		Status:         alethia.StatusOpen,
	}

	assertions.Set(assertionKey(id), a)
	totalOpen++
	totalBondedUgnot += bond

	chain.Emit(
		"AssertionProposed",
		"id", strconv.FormatUint(id, 10),
		"proposer", proposer.String(),
		"bond", strconv.FormatInt(bond, 10),
		"expiryHeight", strconv.FormatInt(a.ExpiryHeight, 10),
	)

	return id
}

// DisputeAssertion challenges an open assertion during its liveness window
// by posting an equal ugnot bond.
func DisputeAssertion(cur realm, id uint64) {
	a, ok := getAssertionMutable(id)
	if !ok {
		panic(alethia.ErrAssertionNotFound)
	}
	if a.Status != alethia.StatusOpen {
		panic(alethia.ErrNotOpen)
	}
	if runtime.ChainHeight() >= a.ExpiryHeight {
		panic(alethia.ErrLivenessExpired)
	}

	challenger := cur.Previous().Address()
	if challenger == a.Proposer {
		panic("alethia: proposer cannot dispute own assertion")
	}

	sent := unsafe.OriginSend()
	disputeBond := sent.AmountOf("ugnot")
	if disputeBond != a.Bond {
		panic(alethia.ErrBondMismatch)
	}

	a.Disputer = challenger
	a.DisputeBond = disputeBond
	a.Status = alethia.StatusDisputed

	assertions.Set(assertionKey(id), a)
	totalOpen--
	totalDisputed++
	totalBondedUgnot += disputeBond

	chain.Emit(
		"AssertionDisputed",
		"id", strconv.FormatUint(id, 10),
		"disputer", challenger.String(),
		"disputeBond", strconv.FormatInt(disputeBond, 10),
	)
}

// SettleAssertion finalizes an undisputed assertion once its liveness window has elapsed,
// returning the bond to the proposer and recording Outcome = true.
func SettleAssertion(cur realm, id uint64) bool {
	a, ok := getAssertionMutable(id)
	if !ok {
		panic(alethia.ErrAssertionNotFound)
	}
	if a.Status != alethia.StatusOpen {
		panic(alethia.ErrNotOpen)
	}
	height := runtime.ChainHeight()
	if height < a.ExpiryHeight {
		panic(alethia.ErrLivenessActive)
	}

	a.Status = alethia.StatusSettled
	a.Outcome = true
	a.SettledHeight = height

	assertions.Set(assertionKey(id), a)
	totalOpen--
	totalSettled++
	totalBondedUgnot -= a.Bond

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), a.Proposer, chain.NewCoins(chain.NewCoin("ugnot", a.Bond)))

	chain.Emit(
		"AssertionSettled",
		"id", strconv.FormatUint(id, 10),
		"outcome", "true",
		"settledHeight", strconv.FormatInt(height, 10),
	)

	return true
}

// ResolveDispute allows the arbiter to settle a disputed assertion,
// awarding both bonds to the winning party (Proposer if outcome is true, Disputer if false).
func ResolveDispute(cur realm, id uint64, outcome bool) {
	if cur.Previous().Address() != arbiter {
		panic(alethia.ErrUnauthorized)
	}

	a, ok := getAssertionMutable(id)
	if !ok {
		panic(alethia.ErrAssertionNotFound)
	}
	if a.Status != alethia.StatusDisputed {
		panic(alethia.ErrNotDisputed)
	}

	height := runtime.ChainHeight()
	a.Status = alethia.StatusSettled
	a.Outcome = outcome
	a.SettledHeight = height

	totalPayout := a.Bond + a.DisputeBond
	winner := a.Disputer
	if outcome {
		winner = a.Proposer
	}

	assertions.Set(assertionKey(id), a)
	totalDisputed--
	totalSettled++
	totalBondedUgnot -= totalPayout

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), winner, chain.NewCoins(chain.NewCoin("ugnot", totalPayout)))

	outcomeStr := "false"
	if outcome {
		outcomeStr = "true"
	}
	chain.Emit(
		"DisputeResolved",
		"id", strconv.FormatUint(id, 10),
		"outcome", outcomeStr,
		"winner", winner.String(),
		"payout", strconv.FormatInt(totalPayout, 10),
	)
}

// --- Public Read / Composable Query API ---

// GetTruth returns whether an assertion has settled and its boolean outcome.
// Consumer realms can import gno.land/r/g1744jj3ppr2gv0ux5jc7ktrafh4a98w9yank0l7/alethia and query this directly.
func GetTruth(id uint64) (settled bool, outcome bool) {
	a, ok := getAssertionMutable(id)
	if !ok || a.Status != alethia.StatusSettled {
		return false, false
	}
	return true, a.Outcome
}

// GetAssertion returns the full Assertion struct and whether it exists.
func GetAssertion(id uint64) (alethia.Assertion, bool) {
	return getAssertionMutable(id)
}

// TotalAssertions returns the total number of assertions ever proposed.
func TotalAssertions() uint64 {
	return uint64(assertions.Size())
}

// GetStats returns (open, disputed, settled, totalBondedUgnot).
func GetStats() (int64, int64, int64, int64) {
	return totalOpen, totalDisputed, totalSettled, totalBondedUgnot
}

// Arbiter returns the current dispute-resolution arbiter address.
func Arbiter() address {
	return arbiter
}

// MinBond returns the current minimum ugnot bond.
func MinBond() int64 {
	return minBond
}

func getAssertionMutable(id uint64) (alethia.Assertion, bool) {
	val := assertions.Get(assertionKey(id))
	if val == nil {
		return alethia.Assertion{}, false
	}
	return val.(alethia.Assertion), true
}

func assertionKey(id uint64) string {
	return seqid.ID(id).String()
}
