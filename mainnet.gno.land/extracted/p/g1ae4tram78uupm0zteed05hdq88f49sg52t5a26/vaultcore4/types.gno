package vaultcore4

// Outflow statuses.
const (
	StatusPending = "pending"
	StatusSettled = "settled"
	StatusVoid    = "void"
)

// Outflow kinds.
const (
	OutRequest = "request" // Request/Settle: curve-key authority, delayed by W
	OutSpend   = "spend"   // Spend: authorised by a coalseal one-time signature
)

// Refusal reasons written to the Hall of Thieves.
const (
	ReasonSealed      = "valid key, refused: account sealed"
	ReasonProvisional = "valid key, refused: account sealed (seal not final yet)"
	ReasonTripped     = "valid key, refused: vault tripped"
)

// Config holds the per-instance constants. All heights are block heights.
type Config struct {
	Label      string // shown on every page, e.g. "PRODUCTION"
	W          int64  // settle delay for Request outflows
	MaxPending int    // max concurrent pending outflows per account
}

// account is internal, never returned by pointer.
type account struct {
	addr      address
	balance   int64 // free balance (excludes pending)
	pending   []uint64
	spent     int64 // total paid out by Spend
	deposited int64
	settled   int64
	voided    int
	refused   int // curve-key requests refused for this account
}

type outflow struct {
	id           uint64
	kind         string
	from         address
	to           address
	amount       int64
	reqHeight    int64
	status       string
	reason       string
	closedHeight int64
	leaf         int
}

type thiefRec struct {
	seq     uint64
	caller  address
	height  int64
	to      address
	amount  int64
	verdict string
	msgHex  string
}

// ---- Views: plain values, safe to hand to any caller (no shared pointers). ----

// OutflowView is a value copy of an outflow.
type OutflowView struct {
	ID           uint64
	Kind         string
	From         address
	To           address
	Amount       int64
	ReqHeight    int64
	SettleHeight int64 // earliest settle height (requests)
	Status       string
	Reason       string
	ClosedHeight int64
	Leaf         int
}

// AccountView is a value copy of an account.
type AccountView struct {
	Addr       address
	Exists     bool
	Balance    int64
	PendingSum int64
	Pending    []OutflowView
	Spent      int64
	Deposited  int64
	Settled    int64
	Voided     int
	Refused    int
}

// ThiefView is a value copy of a Hall of Thieves row (a refused curve-key Request).
type ThiefView struct {
	Seq     uint64
	Caller  address
	Height  int64
	To      address
	Amount  int64
	Verdict string
	MsgHex  string
}

// SealInfo is the realm-supplied view of an account's coalseal seal (render only).
type SealInfo struct {
	Bound      bool
	Final      bool
	Kind       string
	BindHeight int64
	FinalAt    int64
	RootShaHex string
	RootKecHex string
	LeavesUsed int
	Epoch      int
}

// Payout is what Settle / Spend tell the realm to send. The realm sends exactly
// Amount ugnot to To iff Pay is true. Pay false + Voided true: funds returned.
type Payout struct {
	ID     uint64
	Pay    bool
	Voided bool
	To     address
	Amount int64
	Reason string
}

// Totals are the aggregate counters.
type Totals struct {
	Balances    int64 // sum of free balances
	Pending     int64 // sum of pending outflows
	Liabilities int64 // Balances + Pending; the realm must hold at least this
	Deposited   int64
	PaidOut     int64
	Accounts    int
	Outflows    int
	Thieves     int
}
