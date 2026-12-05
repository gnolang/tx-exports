package tavernescrow

import (
	"gno.land/p/nt/avl/v0"
)

// Milestone states. A milestone moves Pending -> Delivered -> Released, and
// may bounce back from Delivered to Pending when the payer asks for rework.
// Refunded is terminal and means the escrowed amount went back to the payer.
const (
	MilestonePending   = 0
	MilestoneDelivered = 1
	MilestoneReleased  = 2
	MilestoneRefunded  = 3
)

// Limits keep every invoice small enough to render and cheap to store.
const (
	maxMilestones     = 10
	maxTitleLen       = 80
	maxMilestoneTitle = 60
	maxNoteLen        = 280
	maxRejections     = 3
	minTermDays       = 1
	maxTermDays       = 365
	reviewWindowSecs  = 7 * 24 * 60 * 60
	denom             = "ugnot"
)

// Milestone is one payable step of an invoice.
type Milestone struct {
	Title       string
	Amount      int64 // in ugnot
	State       int
	DeliveredAt int64
	SettledAt   int64
	Rejections  int
	Note        string // latest delivery note or rejection reason
}

// Entry is one line of an invoice's public history.
type Entry struct {
	At     int64
	Who    address
	Text   string // written by the realm, safe to print as is
	Detail string // text typed by a user, always escaped when rendered
}

// Invoice is a payee's request for payment, split into milestones.
type Invoice struct {
	ID         int
	Payee      address // creates the invoice and receives released funds
	Payer      address // funds the invoice and approves milestones
	Title      string
	Note       string
	Milestones []*Milestone
	Total      int64 // sum of all milestone amounts, in ugnot
	TermDays   int64 // days the payee has to deliver, counted from funding
	CreatedAt  int64
	FundedAt   int64
	Deadline   int64 // zero until funded
	Cancelled  bool
	Log        []*Entry
}

var (
	invoices  = avl.NewTree() // padded id -> *Invoice
	byParty   = avl.NewTree() // address -> []int (invoice ids)
	nextID    = 1
	totalPaid int64 // lifetime ugnot released to payees
	totalBack int64 // lifetime ugnot refunded to payers
)
