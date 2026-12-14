package settle

import "sort"

// Ledger accumulates debts between participants and nets them into balances.
// The zero value is an empty ledger ready to use.
type Ledger struct {
	net   map[string]int64
	order []string // every ID seen
}

// NewLedger returns an empty ledger.
func NewLedger() *Ledger {
	return &Ledger{net: map[string]int64{}}
}

// Owe records that debtor owes creditor amount, which must be >= 0. A zero
// amount or a self-debt only registers the IDs. On error nothing changes.
func (l *Ledger) Owe(debtor, creditor string, amount int64) error {
	if debtor == "" || creditor == "" {
		return ErrEmptyID
	}
	if amount < 0 {
		return ErrNegative
	}
	if debtor == creditor || amount == 0 {
		l.touch(debtor)
		l.touch(creditor)
		return nil
	}
	// Compute both values first so an error leaves the ledger unchanged.
	nd, err := add(l.net[debtor], -amount)
	if err != nil {
		return err
	}
	nc, err := add(l.net[creditor], amount)
	if err != nil {
		return err
	}
	l.touch(debtor)
	l.touch(creditor)
	l.net[debtor] = nd
	l.net[creditor] = nc
	return nil
}

// Paid records that from paid to amount outside the ledger. It is the same
// as Owe(to, from, amount).
func (l *Ledger) Paid(from, to string, amount int64) error {
	return l.Owe(to, from, amount)
}

// Add adds delta to id's net balance (positive means owed more). The caller
// keeps the total at zero; otherwise Transfers returns ErrUnbalanced. On
// error nothing changes.
func (l *Ledger) Add(id string, delta int64) error {
	if id == "" {
		return ErrEmptyID
	}
	n, err := add(l.net[id], delta)
	if err != nil {
		return err
	}
	l.touch(id)
	l.net[id] = n
	return nil
}

// Balance returns the net balance of id (0 if unknown).
func (l *Ledger) Balance(id string) int64 {
	return l.net[id]
}

// Balances returns every participant's net balance, sorted by ID.
func (l *Ledger) Balances() []Balance {
	ids := make([]string, len(l.order))
	copy(ids, l.order)
	sort.Strings(ids)
	out := make([]Balance, 0, len(ids))
	for _, id := range ids {
		out = append(out, Balance{ID: id, Amount: l.net[id]})
	}
	return out
}

// Transfers returns Minimal's transfers for the current balances.
func (l *Ledger) Transfers() ([]Transfer, error) {
	return Minimal(l.Balances())
}

// touch registers id, creating the map on first use so the zero value works.
func (l *Ledger) touch(id string) {
	if l.net == nil {
		l.net = map[string]int64{}
	}
	if _, ok := l.net[id]; !ok {
		l.net[id] = 0
		l.order = append(l.order, id)
	}
}
