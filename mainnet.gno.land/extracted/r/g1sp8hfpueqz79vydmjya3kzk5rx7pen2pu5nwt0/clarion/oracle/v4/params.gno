package oracle

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
)

// Params are the oracle's tunable rules.
type Params struct {
	FreshBlocks  int64 // a sample older than this many blocks no longer counts
	Quorum       int   // fresh attesters needed before any price is published
	MinStake     int64 // ugnot an attester must bond to submit
	SlashBandBps int64 // a sample further than this from its peers is slashable
	SlashBps     int64 // share of stake lost per proven bad sample
	UnbondBlocks int64 // wait between Unbond and Withdraw, so slashing can still reach you
}

// TimelockBlocks is how long a proposed rule change sits in public before
// it can take effect. The admin cannot change the rules instantly.
const TimelockBlocks int64 = 600

var (
	params = Params{
		FreshBlocks:  900, // ~1 hour at Onyx's ~3.9s blocks
		Quorum:       3,
		MinStake:     10_000_000, // 10 GNOT
		SlashBandBps: 1000,       // 10%
		SlashBps:     5000,       // half the stake
		UnbondBlocks: 2000,
	}

	pending   *Params
	pendingAt int64

	admin address
)

func init() {
	// init runs at MsgAddPackage, where OriginCaller is the deployer.
	admin = unsafe.OriginCaller()
}

func current() Params { return params }

// GetParams returns the rules in force and any pending change.
func GetParams() (active Params, proposed Params, hasProposal bool, executableAt int64) {
	if pending == nil {
		return params, Params{}, false, 0
	}
	return params, *pending, true, pendingAt
}

// ProposeParams queues a change, executable by anyone after TimelockBlocks.
func ProposeParams(cur realm, fresh int64, quorum int, minStake, slashBand, slashBps, unbond int64) {
	assertAdmin(cur)
	p := Params{FreshBlocks: fresh, Quorum: quorum, MinStake: minStake, SlashBandBps: slashBand, SlashBps: slashBps, UnbondBlocks: unbond}
	validate(p)
	pending = &p
	pendingAt = runtime.ChainHeight() + TimelockBlocks
}

func validate(p Params) {
	if p.FreshBlocks < 1 || p.FreshBlocks > 100_000 {
		panic("clarion/oracle: FreshBlocks out of range")
	}
	if p.Quorum < 1 || p.Quorum > maxAttesters {
		panic("clarion/oracle: Quorum out of range")
	}
	if p.MinStake < 1 || p.MinStake > maxStake {
		panic("clarion/oracle: MinStake out of range")
	}
	if p.SlashBandBps < 1 || p.SlashBandBps > 10_000 {
		panic("clarion/oracle: SlashBandBps out of range")
	}
	if p.SlashBps < 1 || p.SlashBps > 10_000 {
		panic("clarion/oracle: SlashBps out of range")
	}
	// An attester must stay slashable for the whole window in which their
	// last sample can still be judged.
	if p.UnbondBlocks < 2*p.FreshBlocks+1 {
		panic("clarion/oracle: UnbondBlocks must exceed twice FreshBlocks")
	}
}

// ExecuteParams applies the pending change once the timelock has passed.
func ExecuteParams(cur realm) {
	if !cur.IsCurrent() {
		panic("clarion/oracle: spoofed realm")
	}
	if pending == nil {
		panic("clarion/oracle: no pending change")
	}
	if runtime.ChainHeight() < pendingAt {
		panic("clarion/oracle: timelock has " + strconv.FormatInt(pendingAt-runtime.ChainHeight(), 10) + " blocks left")
	}
	params = *pending
	pending = nil
	pendingAt = 0
}

// CancelParams drops a pending change. Admin only.
func CancelParams(cur realm) {
	assertAdmin(cur)
	pending = nil
	pendingAt = 0
}

func assertAdmin(cur realm) {
	if !cur.IsCurrent() {
		panic("clarion/oracle: spoofed realm")
	}
	if cur.Previous().Address() != admin {
		panic("clarion/oracle: admin only")
	}
}
