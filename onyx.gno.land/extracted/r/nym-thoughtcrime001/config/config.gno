// Package config holds the few settings of Thoughtcrime that its owner may
// change: the fees. The code of this realm is immutable (it is NOT private);
// only the values below can change, and only within the hard limits defined
// here. The forum realm reads them on every paid operation. The fee
// recipient is NOT here: it is a constant of the forum realm.
package config

import (
	"chain"
	"chain/runtime/unsafe"

	"gno.land/p/nt/ufmt/v0"
)

// Hard limits, fixed forever by this code.
const (
	MaxFeeThread = int64(5_000_000) // 5 GNOT
	MaxFeeReply  = int64(1_000_000) // 1 GNOT
	MaxTipPct    = int64(5)         // percent of a tip
)

var (
	owner     address
	feeThread = int64(100_000) // 0.1 GNOT
	feeReply  = int64(10_000)  // 0.01 GNOT
	tipFeePct = int64(1)
)

// The deployer becomes the owner.
func init() { owner = unsafe.OriginCaller() }

// Read API (plain functions, called by the forum realm and by clients).
func Owner() address   { return owner }
func FeeThread() int64 { return feeThread }
func FeeReply() int64  { return feeReply }
func TipFeePct() int64 { return tipFeePct }

func assertOwner(cur realm) {
	if !cur.IsCurrent() {
		panic("invalid realm")
	}
	p := cur.Previous()
	if !p.IsUserCall() || p.Address() != owner {
		panic("unauthorized: only the owner may do this")
	}
}

// SetFees changes the fees (ugnot; tipPct in percent). Owner only.
func SetFees(cur realm, thread, reply, tipPct int64) {
	assertOwner(cur)
	if thread < 0 || thread > MaxFeeThread {
		panic(ufmt.Sprintf("thread fee must be between 0 and %d", MaxFeeThread))
	}
	if reply < 0 || reply > MaxFeeReply {
		panic(ufmt.Sprintf("reply fee must be between 0 and %d", MaxFeeReply))
	}
	if tipPct < 0 || tipPct > MaxTipPct {
		panic(ufmt.Sprintf("tip fee must be between 0 and %d percent", MaxTipPct))
	}
	feeThread, feeReply, tipFeePct = thread, reply, tipPct
	chain.Emit("SetFees",
		"thread", ufmt.Sprintf("%d", thread),
		"reply", ufmt.Sprintf("%d", reply),
		"tipPct", ufmt.Sprintf("%d", tipPct))
}

// TransferOwnership hands the settings over to another address. Owner only.
func TransferOwnership(cur realm, to address) {
	assertOwner(cur)
	if !to.IsValid() {
		panic("invalid address")
	}
	prev := owner
	owner = to
	chain.Emit("OwnershipTransfer", "from", prev.String(), "to", to.String())
}
