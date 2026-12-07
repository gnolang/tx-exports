package clearnet

import (
	"gno.land/p/nt/ufmt/v0"
)

const (
	StatusPendingCreditor = "PENDING_CREDITOR"
	StatusPendingDebtor   = "PENDING_DEBTOR"
	StatusActive          = "ACTIVE"
	StatusCleared         = "CLEARED"
	StatusSettled         = "SETTLED"
	StatusForgiven        = "FORGIVEN"
	StatusCancelled       = "CANCELLED"

	DefaultCircleID = "tavern"
	UgnotPerGnot    = int64(1_000_000)
)

// Circle groups mutually clearing obligations within a community or guild.
type Circle struct {
	ID                  string
	Name                string
	Description         string
	Creator             address
	CreatedHeight       int64
	ActiveIOUCount      int
	ClearedCycles       int64
	TotalLiquiditySaved int64
	TotalSettledGNOT    int64
	TotalForgiven       int64
	IOUIDs              []uint64
}

// Obligation represents a bilateral IOU (Debtor owes Creditor) that can be
// cancelled multilaterally via ClearCircle or paid directly in native ugnot.
type Obligation struct {
	ID              uint64
	CircleID        string
	Debtor          address
	Creditor        address
	OriginalAmount  int64
	RemainingAmount int64
	Memo            string
	Status          string
	ProposedBy      address
	CreatedHeight   int64
	UpdatedHeight   int64
	History         []string
}

// ClearingReceipt is an immutable on-chain proof of a multilateral cycle cancellation.
type ClearingReceipt struct {
	ID                 uint64
	CircleID           string
	Keeper             address
	BlockHeight        int64
	Nodes              []address
	Bottleneck         int64
	LiquiditySaved     int64
	ObligationsTouched []uint64
}

// CircleStats is a read-only snapshot of a clearing circle's metrics.
type CircleStats struct {
	ID                  string
	Name                string
	Description         string
	ActiveIOUs          int
	PendingIOUs         int
	ActiveGrossDebt     int64
	ClearedCycles       int64
	TotalLiquiditySaved int64
	TotalSettledGNOT    int64
	TotalForgiven       int64
}

// AccountSummary is a read-only balance sheet for a single participant.
type AccountSummary struct {
	Address        address
	TotalOwedTo    int64 // active obligations where Address is Creditor
	TotalOwes      int64 // active obligations where Address is Debtor
	NetPosition    int64 // TotalOwedTo - TotalOwes
	LiquiditySaved int64 // cumulative debt erased via multilateral clearing
	ActiveCount    int
	PendingCount   int
}

func (o *Obligation) clone() *Obligation {
	if o == nil {
		return nil
	}
	cp := *o
	cp.History = make([]string, len(o.History))
	copy(cp.History, o.History)
	return &cp
}

func padUint64(n uint64) string {
	return ufmt.Sprintf("%020d", n)
}
