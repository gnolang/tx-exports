// Package config holds the few settings of Thoughtcrime that its owner may
// change: the fees and which logic realm may write to the storage realm.
// The code of this realm is immutable (it is NOT private); only the values
// below can change, and only within the hard limits defined here. The fee
// recipient is NOT here: it is a constant of the logic realm.
package config

import (
	"chain"
	"chain/runtime/unsafe"
	"strings"
	"time"

	"gno.land/p/nt/ufmt/v0"
)

// Hard limits, fixed forever by this code.
const (
	MaxFeeThread = int64(5_000_000) // 5 GNOT
	MaxFeeReply  = int64(1_000_000) // 1 GNOT
	MaxTipPct    = int64(5)         // percent of a tip

	// WriterDelay is how long a new logic realm waits before it may write to
	// storage, so that users can see an upgrade coming (event + Render).
	WriterDelay = int64(72 * 3600) // seconds
)

var (
	owner     address
	feeThread = int64(100_000) // 0.1 GNOT
	feeReply  = int64(10_000)  // 0.01 GNOT
	tipFeePct = int64(1)

	// writer is the package path of the logic realm allowed to write to
	// storage; deploy.sh sets the initial value. pendingWriter replaces it
	// automatically at pendingAt (unix seconds).
	writer        = "gno.land/r/nym-thoughtcrime001/tc/v1"
	pendingWriter string
	pendingAt     int64
)

// The deployer becomes the owner.
func init() { owner = unsafe.OriginCaller() }

// Read API (plain functions, called by the other realms and by clients).
func Owner() address   { return owner }
func FeeThread() int64 { return feeThread }
func FeeReply() int64  { return feeReply }
func TipFeePct() int64 { return tipFeePct }

// Writer returns the logic realm currently allowed to write to storage.
func Writer() string {
	if pendingWriter != "" && time.Now().Unix() >= pendingAt {
		return pendingWriter
	}
	return writer
}

// PendingWriter returns a scheduled writer change ("" if none or already active).
func PendingWriter() (path string, activeAt int64) {
	if pendingWriter == "" || time.Now().Unix() >= pendingAt {
		return "", 0
	}
	return pendingWriter, pendingAt
}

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
	setFees(thread, reply, tipPct)
}

func setFees(thread, reply, tipPct int64) {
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

// SetWriter schedules a new logic realm (full package path, e.g.
// gno.land/r/thoughtcrime/v2); it becomes active after WriterDelay.
// Passing the current writer cancels a pending change. Owner only.
func SetWriter(cur realm, path string) {
	assertOwner(cur)
	setWriter(path, time.Now().Unix())
}

func setWriter(path string, now int64) {
	path = strings.TrimSpace(path)
	if !strings.HasPrefix(path, "gno.land/r/") || strings.ContainsAny(path[len("gno.land/r/"):], " .:?") {
		panic("invalid realm path")
	}
	writer = Writer() // materialize a change that is already active
	pendingWriter, pendingAt = "", 0
	if path == writer {
		chain.Emit("WriterCancel", "writer", writer)
		return
	}
	pendingWriter, pendingAt = path, now+WriterDelay
	chain.Emit("WriterScheduled", "from", writer, "to", path, "at", ufmt.Sprintf("%d", pendingAt))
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
