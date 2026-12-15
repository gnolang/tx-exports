package coalcore3

// Outflow statuses.
const (
	StatusPending = "pending"
	StatusSettled = "settled"
	StatusVoid    = "void"
)

// Outflow kinds.
const (
	OutRequest = "request" // Request/Settle, curve-key authority, delayed by W
	OutLamport = "lamport" // SpendLamport, authorised by a coalqrc Lamport signature
)

// Hall of Thieves entry kinds.
const (
	KindAttempt = "attempt" // Attempt: a signature made with a published key
	KindRequest = "request" // a curve-key Request that the realm refused
)

// Hall of Thieves verdicts. Refused Requests append the reason after "refused: ".
const (
	VerdictValidRefused = "valid key, refused"
	VerdictBadSig       = "bad signature"
	VerdictMalformed    = "malformed input"
	VerdictNotPublished = "not a published account"
	VerdictVerifierErr  = "verifier error"
	VerdictDuplicate    = "already recorded: this message was counted before"

	ReasonSealed  = "valid key, refused: account sealed"
	ReasonTripped = "valid key, refused: vault tripped"
)

// Config holds the per-instance constants. All heights are block heights.
type Config struct {
	Label      string // "PRODUCTION" or "DRILL"
	W          int64  // settle delay for Request outflows
	MaxPending int    // max concurrent pending outflows per account
}

// account is internal, never returned by pointer.
type account struct {
	addr      address
	balance   int64 // free balance (excludes pending)
	pending   []uint64
	spent     int64 // total paid out by Lamport spends
	deposited int64
	settled   int64
	voided    int
	pubHex    string // published (drill) key, compressed secp256k1
	privHex   string // published (drill) private key, for display only
	attempts  int
	refused   int // attempts with a valid published-key signature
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
	kind    string
	caller  address
	height  int64
	target  address
	to      address
	amount  int64
	nonce   int64
	verdict string
	msgHex  string
}

// ---- Views: plain values, safe to hand to any caller (no shared pointers). ----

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
	Published  bool
	PubHex     string
	PrivHex    string
	Attempts   int
	Refused    int
}

type ThiefView struct {
	Seq       uint64
	Kind      string
	Caller    address
	Height    int64
	Target    address
	To        address
	Amount    int64
	Nonce     int64
	Verdict   string
	MsgHex    string
	Duplicate bool // Attempt only: the same valid message was already recorded; nothing new stored
}

// SealInfo is the realm-supplied view of an account's coalqrc seal (render only).
type SealInfo struct {
	Bound      bool
	Final      bool
	Kind       string
	Height     int64
	FinalAt    int64
	RootShaHex string
	RootKecHex string
	LeavesUsed int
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

type Totals struct {
	Balances    int64 // sum of free balances
	Pending     int64 // sum of pending outflows
	Liabilities int64 // Balances + Pending; the realm must hold at least this
	Deposited   int64
	PaidOut     int64
	Accounts    int
	Outflows    int
	Thieves     int
	Published   int
}
