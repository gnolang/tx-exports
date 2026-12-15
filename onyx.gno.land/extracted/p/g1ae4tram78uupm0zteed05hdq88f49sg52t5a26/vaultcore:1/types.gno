package vaultcore

// Binding kinds.
const (
	KindXpub     = "xpub"     // account-level xpub (pub33 + chain32), public data
	KindAncestor = "ancestor" // coin-level xprv m/44'/118' (k32 + c32), outranks xpub
)

// Outflow statuses.
const (
	StatusPending = "pending"
	StatusSettled = "settled"
	StatusVoid    = "void"
)

// Outflow kinds.
const (
	OutRequest = "request" // Request/Settle, curve-key authority, delayed by W
	OutLamport = "lamport" // SpendLamport, hash-key authority, binding final
)

// Hall of Thieves verdicts.
const (
	VerdictValidRefused = "valid key, refused"
	VerdictBadSig       = "bad signature"
	VerdictMalformed    = "malformed input"
	VerdictNotPublished = "not a published account"
	VerdictVerifierErr  = "verifier error"
)

// Config holds the per-instance constants. All heights are block heights.
type Config struct {
	Instance   string // realm package path; bound into Lamport messages (no cross-instance replay)
	Label      string // "PRODUCTION" or "DRILL"
	W          int64  // settle delay for Request outflows
	N          int64  // minimum commit age before a reveal
	D2         int64  // dispute window: a binding is provisional for D2 blocks
	MaxPending int    // max concurrent pending outflows per account
}

// account is internal, never returned by pointer.
type account struct {
	addr      address
	balance   int64 // free balance (excludes pending)
	pending   []uint64
	binding   *binding
	leaves    uint64 // bitmask of used Lamport leaves under the current root
	spent     int64  // total paid out by Lamport spends
	deposited int64
	settled   int64
	voided    int
	pubHex    string // published (drill) key, compressed secp256k1
	privHex   string // published (drill) private key, for display only
	attempts  int
	refused   int // attempts with a valid published-key signature
}

type binding struct {
	rootHex      string
	kind         string
	commitHex    string
	commitHeight int64
	bindHeight   int64
	claimer      address
	digestHex    string
	acct         uint32 // BIP-32 account (ancestor only)
	index        uint32
	overrides    int // how many earlier bindings this account has had replaced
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

type commitRec struct {
	hHex      string
	committer address
	height    int64
}

type thiefRec struct {
	seq     uint64
	caller  address
	height  int64
	target  address
	to      address
	amount  int64
	nonce   int64
	verdict string
	msgHex  string
}

type rescueRec struct {
	seq          uint64
	height       int64
	addr         address
	kind         string
	rootHex      string
	commitHeight int64
	claimer      address
	replacedRoot string
	replacedKind string
	voided       int
}

// ---- Views: plain values, safe to hand to any caller (no shared pointers). ----

type BindingView struct {
	Bound        bool
	Final        bool
	RootHex      string
	Kind         string
	CommitHex    string
	CommitHeight int64
	BindHeight   int64
	FinalHeight  int64
	Claimer      address
	DigestHex    string
	Account      uint32
	Index        uint32
	Overrides    int
}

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
	Binding    BindingView
	LeavesUsed int
	LeafMask   uint64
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

type CommitView struct {
	Found     bool
	HHex      string
	Committer address
	Height    int64
}

type ThiefView struct {
	Seq     uint64
	Caller  address
	Height  int64
	Target  address
	To      address
	Amount  int64
	Nonce   int64
	Verdict string
	MsgHex  string
}

type RescueView struct {
	Seq          uint64
	Height       int64
	Addr         address
	Kind         string
	RootHex      string
	CommitHeight int64
	Claimer      address
	ReplacedRoot string
	ReplacedKind string
	Voided       int
}

// Payout is what Settle / SpendLamport tell the realm to send. The realm sends
// exactly Amount ugnot to To iff Pay is true. When Pay is false and Voided is
// true, the outflow was voided (funds returned to the account balance).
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
	Bound       int
	Outflows    int
	Commits     int
	Thieves     int
	Rescues     int
	Published   int
}
// Coalmine vault core. Rev 2.
