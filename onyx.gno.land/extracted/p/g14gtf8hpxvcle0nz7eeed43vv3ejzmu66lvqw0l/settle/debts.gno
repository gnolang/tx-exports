package settle

// FromDebts nets debts into balances, where each Transfer means From owes To
// Amount. The balances are sorted by ID, include zeros and sum to zero.
// It returns ErrNegative for a negative amount, ErrEmptyID for an empty ID
// and ErrOverflow if a balance leaves the int64 range. Pass the result to
// Minimal to clear a pile of IOUs in the fewest payments.
func FromDebts(debts []Transfer) ([]Balance, error) {
	l := NewLedger()
	for _, d := range debts {
		if err := l.Owe(d.From, d.To, d.Amount); err != nil {
			return nil, err
		}
	}
	return l.Balances(), nil
}
