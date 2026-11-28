package tabtally

// Plan returns a small set of transfers that settles the whole group.
//
// It repeatedly matches the biggest debtor with the biggest creditor, which
// settles at least one person per transfer, so a group of n people never needs
// more than n-1 transfers. Ties are broken by member order, so the plan is
// deterministic and every client shows the same suggestion.
func (l *Ledger) Plan() []Transfer {
	n := len(l.members)
	net := make([]int64, n)
	copy(net, l.net)
	var out []Transfer
	for {
		di, ci := -1, -1
		for i := 0; i < n; i++ {
			if net[i] < 0 && (di < 0 || net[i] < net[di]) {
				di = i
			}
			if net[i] > 0 && (ci < 0 || net[i] > net[ci]) {
				ci = i
			}
		}
		if di < 0 || ci < 0 {
			return out
		}
		amt := -net[di]
		if net[ci] < amt {
			amt = net[ci]
		}
		out = append(out, Transfer{From: l.members[di], To: l.members[ci], Amount: amt})
		net[di] += amt
		net[ci] -= amt
	}
}
