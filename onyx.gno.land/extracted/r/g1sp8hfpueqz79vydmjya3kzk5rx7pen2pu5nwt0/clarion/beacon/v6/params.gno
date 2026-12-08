package beacon

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
)

// Params are the beacon's tunable rules. They are copied into each request
// when it is opened, so a change never affects a request already running.
type Params struct {
	CommitBlocks int64 // length of the commit phase
	RevealBlocks int64 // length of the reveal phase
	MinRevealers int   // floor on reveals any request needs
	MinBond      int64 // floor on every joiner's bond, in ugnot
}

// TimelockBlocks is how long a proposed parameter change must sit in public
// before it can take effect. Nobody, including the admin, can change the
// rules instantly: everyone gets time to see a change coming.
const TimelockBlocks int64 = 600

var (
	// Onyx averages ~3.9s per block, so 60 blocks is about 4 minutes per phase:
	// enough time for real people to join and reveal.
	params = Params{CommitBlocks: 60, RevealBlocks: 60, MinRevealers: 2, MinBond: 1_000_000}

	pending   *Params
	pendingAt int64 // height at which pending may be executed

	admin address
)

func init() {
	// init runs during package registration (MsgAddPackage), where
	// OriginCaller is the deployer. No AssertOriginCall here: it only
	// matches a MsgCall frame and would panic on every real deploy.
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

// ProposeParams queues a change. It can be executed by anyone once
// TimelockBlocks have passed. Admin only.
func ProposeParams(cur realm, commitBlocks, revealBlocks int64, minRevealers int, minBond int64) {
	assertAdmin(cur)
	if commitBlocks < 1 || revealBlocks < 1 || commitBlocks > 10_000 || revealBlocks > 10_000 {
		panic("clarion/beacon: phase lengths must be between 1 and 10000 blocks")
	}
	// At least 2: with a single revealer, that one participant picks the result.
	if minRevealers < 2 || minRevealers > maxRevealers {
		panic("clarion/beacon: minRevealers must be between 2 and 64")
	}
	if minBond < 1 || minBond > maxStake {
		panic("clarion/beacon: minBond out of range")
	}
	pending = &Params{CommitBlocks: commitBlocks, RevealBlocks: revealBlocks, MinRevealers: minRevealers, MinBond: minBond}
	pendingAt = runtime.ChainHeight() + TimelockBlocks
}

// ExecuteParams applies the pending change once its timelock has passed.
// Anyone may call it.
func ExecuteParams(cur realm) {
	if !cur.IsCurrent() {
		panic("clarion/beacon: spoofed realm")
	}
	if pending == nil {
		panic("clarion/beacon: no pending change")
	}
	if runtime.ChainHeight() < pendingAt {
		panic("clarion/beacon: timelock has " + strconv.FormatInt(pendingAt-runtime.ChainHeight(), 10) + " blocks left")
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
		panic("clarion/beacon: spoofed realm")
	}
	if cur.Previous().Address() != admin {
		panic("clarion/beacon: admin only")
	}
}
