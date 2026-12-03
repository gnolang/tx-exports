package escrow


// Status is the stage an escrow is in.
type Status int

const (
StatusOpen     Status = iota // reward locked, no builder assigned yet
StatusAssigned               // a builder is assigned, work in progress
StatusReleased               // reward paid out to the builder
StatusRefunded               // reward returned to the payer
)

func (s Status) String() string {
switch s {
case StatusOpen:
return "Open"
case StatusAssigned:
return "Assigned"
case StatusReleased:
return "Released"
case StatusRefunded:
return "Refunded"
}
return "Unknown"
}

var (
ErrBadAmount = Error("amount must be greater than zero")
ErrNotPayer  = Error("only the payer can do this")
ErrBadStatus = Error("not allowed in the current status")
)

// Escrow tracks one locked reward. It never moves coins itself;
// the realm that uses it does the sending.
type Escrow struct {
ID     uint64
Payer  address
Payee  address
Denom  string
Amount int64
Status Status
}

// New creates an open escrow for a locked reward.
func New(id uint64, payer address, denom string, amount int64) (*Escrow, error) {
if amount <= 0 {
return nil, ErrBadAmount
}
return &Escrow{
ID:     id,
Payer:  payer,
Denom:  denom,
Amount: amount,
Status: StatusOpen,
}, nil
}

// Assign picks the builder who will be paid. Payer only, while Open.
func (e *Escrow) Assign(caller, payee address) error {
if caller != e.Payer {
return ErrNotPayer
}
if e.Status != StatusOpen {
return ErrBadStatus
}
e.Payee = payee
e.Status = StatusAssigned
return nil
}

// Release approves the work. Payer only, while Assigned.
// It returns the address that should now be paid.
func (e *Escrow) Release(caller address) (address, error) {
if caller != e.Payer {
return "", ErrNotPayer
}
if e.Status != StatusAssigned {
return "", ErrBadStatus
}
e.Status = StatusReleased
return e.Payee, nil
}

// Refund returns the reward to the payer. Payer only, while Open
// (cancel) or Assigned (work rejected).
func (e *Escrow) Refund(caller address) error {
if caller != e.Payer {
return ErrNotPayer
}
if e.Status != StatusOpen && e.Status != StatusAssigned {
return ErrBadStatus
}
e.Status = StatusRefunded
return nil
}

// Error is a simple string-based error type.
type Error string

func (e Error) Error() string { return string(e) }
