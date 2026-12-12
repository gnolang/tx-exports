package taverntabs

// Pure arithmetic for splitting a tab and settling it.
// Amounts are int64 minor units (cents). No floats anywhere.

// Split evenly among participants. The remainder goes to the first
// participants in order, one unit each, so the parts always sum to amount.
func SplitEven(amount int64, n int) []int64 {
	if n <= 0 || amount < 0 {
		return nil
	}
	parts := make([]int64, n)
	base := amount / int64(n)
	rem := amount % int64(n)
	for i := 0; i < n; i++ {
		parts[i] = base
		if int64(i) < rem {
			parts[i]++
		}
	}
	return parts
}

// Balance is what one member is owed (positive) or owes (negative).
type Balance struct {
	Member string
	Amount int64
}

// Transfer is one payment that settles part of the tab.
type Transfer struct {
	From string
	To   string
	Amount int64
}

// NetBalances turns expenses into per-member balances.
// The payer is credited the full amount, every participant is debited their share.
func NetBalances(expenses []Expense) []Balance {
	order := []string{}
	net := map[string]int64{}
	add := func(a string) {
		if _, ok := net[a]; !ok {
			order = append(order, a)
			net[a] = 0
		}
	}
	for _, e := range expenses {
		payer := e.Payer
		add(payer)
		net[payer] += e.Amount
		parts := SplitEven(e.Amount, len(e.For))
		for i, who := range e.For {
			key := who
			add(key)
			net[key] -= parts[i]
		}
	}
	out := make([]Balance, 0, len(order))
	for _, m := range order {
		out = append(out, Balance{Member: m, Amount: net[m]})
	}
	return out
}

// Settle produces a short list of payments that clears every balance.
// Largest debtor pays largest creditor first, so the number of transfers
// never exceeds members minus one and is usually far smaller.
func Settle(balances []Balance) []Transfer {
	debtors := []Balance{}
	creditors := []Balance{}
	for _, b := range balances {
		if b.Amount < 0 {
			debtors = append(debtors, Balance{Member: b.Member, Amount: -b.Amount})
		} else if b.Amount > 0 {
			creditors = append(creditors, Balance{Member: b.Member, Amount: b.Amount})
		}
	}
	sortDesc(debtors)
	sortDesc(creditors)
	transfers := []Transfer{}
	i, j := 0, 0
	for i < len(debtors) && j < len(creditors) {
		d := &debtors[i]
		c := &creditors[j]
		pay := d.Amount
		if c.Amount < pay {
			pay = c.Amount
		}
		if pay > 0 {
			transfers = append(transfers, Transfer{From: d.Member, To: c.Member, Amount: pay})
		}
		d.Amount -= pay
		c.Amount -= pay
		if d.Amount == 0 {
			i++
		}
		if c.Amount == 0 {
			j++
		}
	}
	return transfers
}

// sortDesc orders balances by amount, largest first, keeping ties in input order.
func sortDesc(bs []Balance) {
	for i := 1; i < len(bs); i++ {
		for j := i; j > 0 && bs[j].Amount > bs[j-1].Amount; j-- {
			bs[j], bs[j-1] = bs[j-1], bs[j]
		}
	}
}
