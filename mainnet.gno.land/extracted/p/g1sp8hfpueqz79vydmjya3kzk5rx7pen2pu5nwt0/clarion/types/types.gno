// Package types holds the data shapes shared across every Clarion realm
// and package, so beacon, oracle, registry and the demo consumers all agree
// on one shape instead of each redefining their own.
// NOTE: `address` and `realm` below are Gno builtin types — no import
// needed. The old `std.Address` type no longer exists as of the gno
// stdlibs "std split" (gnolang/gno#4040); verified against
// gnovm/stdlibs/chain/address.gno on 2026-11-30.
package types

// RequestStatus is the lifecycle state of a randomness request.
type RequestStatus int

const (
	StatusPending RequestStatus = iota
	StatusFulfilled
)

func (s RequestStatus) String() string {
	switch s {
	case StatusPending:
		return "pending"
	case StatusFulfilled:
		return "fulfilled"
	default:
		return "unknown"
	}
}

// RandomnessRequest tracks one call into the beacon, from request through
// settlement. ConsumerPkg records the caller's realm path purely for the
// registry's adoption stats; it is never used for access control, since
// GetRandomness is a public read anyone may call.
type RandomnessRequest struct {
	ID           uint64
	Requester    address
	ConsumerPkg  string
	CommitBlock  int64
	FulfillBlock int64
	Status       RequestStatus
	Result       [32]byte
}

// PriceFeed is the latest aggregated reading for one symbol.
type PriceFeed struct {
	Symbol     string
	Price      int64 // fixed-point, 1e8 scale
	Timestamp  int64
	Submitters int
}

// ConsumerStat is one row of the registry's adoption leaderboard.
type ConsumerStat struct {
	PkgPath     string
	BeaconCalls int64
	OracleCalls int64
	LastSeen    int64 // block height
}
