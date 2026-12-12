package invoices

import "strconv"

// Status is stored, never derived here. Expiry is NOT a status: whether an
// open invoice is past its deadline is a question the logic answers by
// comparing Deadline with the chain. Storing derived state means someone has
// to send a transaction just to flip it.
//
// Storage does not police status values: their meaning is the versions'
// business, so a later version can add statuses without a new storage realm.
type Status uint8

const (
	StatusOpen      Status = iota // accepting payments
	StatusPaid                    // Paid == Amount; waiting for the merchant to confirm
	StatusConfirmed               // merchant acknowledged; cleanup window running
	StatusCancelled               // merchant cancelled before any payment; cleanup window running
	StatusSettled                 // expired part-paid; merchant declared it resolved; cleanup window running
)

func (s Status) String() string {
	switch s {
	case StatusOpen:
		return "open"
	case StatusPaid:
		return "paid"
	case StatusConfirmed:
		return "confirmed"
	case StatusCancelled:
		return "cancelled"
	case StatusSettled:
		return "settled"
	}
	return "status-" + strconv.Itoa(int(s))
}

// DeadlineKind says how Deadline is measured. Block height is exact; time is
// the block time, which the chain only moves forward roughly (blocks arrive
// every few seconds), so a time deadline is accurate to about one block.
type DeadlineKind uint8

const (
	DeadlineNone   DeadlineKind = iota // never expires; the merchant can still cancel
	DeadlineHeight                     // Deadline is a block height
	DeadlineTime                       // Deadline is a unix timestamp (seconds)
)

// FeeMode says who bears the fees, after the bank charge codes.
type FeeMode uint8

const (
	FeeBEN FeeMode = iota // merchant: fees are deducted from each payment (default)
	FeeSHA                // shared: payer adds half the fees on top
	FeeOUR                // payer: adds all fees on top; payees receive the full credit
)

// Invoice is the whole on-chain record. Its terms (everything except Paid,
// Status and ClosedAt) are fixed at creation.
//
// Get returns a deep copy (slices and map included), so a caller can never
// change what is stored through it.
type Invoice struct {
	ID       uint64
	Merchant address // creator; the only one who may cancel/confirm/clean up
	Denom    string  // asset, e.g. "ugnot"; amounts are in its smallest unit
	Amount   int64   // total due (credit, before any payer-side fee)
	MinPay   int64   // smallest payment accepted, except the final remainder

	DeadlineKind DeadlineKind
	Deadline     int64 // height or unix seconds, per DeadlineKind; 0 if none

	FeeMode     FeeMode
	ProtocolBps uint16  // copied from Config at creation; later changes don't apply
	Operator    address // optional third party taking a fee (see OperatorFeeCeiling)
	OperatorBps uint16  // its fee, capped by Config.MaxOperatorBps

	PayTo   []address         // who receives the payment...
	PayBps  []uint16          // ...and their shares (add up to 10000)
	Payers  []address         // who may pay; empty means anyone
	Details map[string]string // merchant's notes, emitted with every payment

	Paid     int64 // credit received so far
	Status   Status
	ClosedAt int64 // block height of Confirm/Cancel; 0 otherwise
}

// Config is the realm admin's settings. It lives here so it survives version
// upgrades, only the admin (asked from core) can change it.
type Config struct {
	FeeBps         uint16  // protocol fee in bps (max MaxProtocolBps), copied onto each new invoice
	FeeRecipient   address // where the protocol fee goes; must be set if FeeBps > 0
	MaxOperatorBps uint16  // cap on the per-invoice operator fee (max OperatorFeeCeiling)
	CleanupWindow  int64   // blocks after ClosedAt before Cleanup is allowed
}

// CreateArgs is what a merchant submits, as the public Create received it.
// Lists and maps are still raw strings; parsing them is the version's job.
type CreateArgs struct {
	Denom         string
	Amount        int64
	DeadlineKind  int
	Deadline      int64
	MinPayDivisor int64
	FeeMode       int
	Payers        string // "g1..,g1.." or empty for anyone
	PayTo         string // "g1..:7000,g1..:3000" or empty for the merchant
	Operator      address
	OperatorBps   int
	Details       string // "k=v&k2=v2"
}

const MaxBps = 10000

// MaxProtocolBps is the permanent ceiling on the protocol fee: 500 bps (5%).
// It is part of this realm's code, which can never change, so no admin
// (or stolen admin key) can ever set a higher fee, and storage refuses any
// invoice above it whatever version created it.
const MaxProtocolBps = 500

// OperatorFeeCeiling is the permanent ceiling on any operator fee: 500 bps
// (5%). The admin sets the working cap (Config.MaxOperatorBps) at or below it,
// and storage refuses any invoice above it. Together with MaxProtocolBps,
// fees on an invoice can never exceed 10%.
//
// The operator fee pays a third party named on the invoice (Invoice.Operator)
// that is neither the protocol nor a payee. The protocol fee already pays the
// protocol, so this fee is for anyone else who earns a cut, for example:
//
//   - a licence or royalty holder for what is being sold;
//   - a finder's or referral fee;
//   - a service built on top of the protocol (hosted checkout, better UI,
//     support) that adds its fee to the invoices it creates for merchants.
//
// Unlike the protocol fee, the realm does not force it on anyone: whoever
// creates the invoice decides whether it has an operator. A merchant can
// always call Create directly without one. It is a fee the merchant agrees
// to, and the realm only enforces the cap and the split. Keeping it separate
// from PayTo labels the recipient as a fee taker, so receipts and events
// show it apart from the merchant's own payees.
const OperatorFeeCeiling = 500

// WugnotKey is wrapped GNOT's key in the GRC20 registry (gno.land/r/nt/grc20reg).
// It is allowed out of the box next to native "ugnot".
const WugnotKey = "gno.land/r/gnoland/wugnot.wugnot"
