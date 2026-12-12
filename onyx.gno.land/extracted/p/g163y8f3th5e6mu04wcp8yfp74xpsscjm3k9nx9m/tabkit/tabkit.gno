// Package tabkit is the pure bookkeeping behind Tavern Tab.
//
// A tavern tab is a shared bill: one member pays for a round, the whole crew
// splits it evenly, and at the end of the night everyone settles up with
// whoever covered them. This package holds that arithmetic on its own, with no
// chain state, so the realm can be read as a small state machine and the math
// can be tested exhaustively.
package tabkit

import "strconv"

const ugnotPerGNOT int64 = 1_000_000

// Share is one member's part of a single round.
type Share struct {
	Addr   address
	Amount int64
}

// Round is one expense paid by a member for the whole crew, together with the
// shares it was split into at the moment it was added. Shares are frozen when
// the round is written: someone who joins later does not inherit old rounds.
type Round struct {
	Payer  address
	Amount int64
	Shares []Share
}

// Net is a member's position. Positive means the crew owes them that much
// ugnot; negative means they owe the crew.
type Net struct {
	Addr   address
	Amount int64
}

// Transfer is one settlement payment the ledger suggests.
type Transfer struct {
	From   address
	To     address
	Amount int64
}

// Payment is a settlement that already happened on-chain.
type Payment struct {
	From   address
	To     address
	Amount int64
}

// ApplyPayments folds recorded settlement payments into net positions:
// paying a debt back raises the payer's position and lowers the payee's.

// Split divides amount into n parts as evenly as whole ugnot allows. When the
// amount does not divide cleanly the first amount%n parts carry one extra
// ugnot, so the parts always sum back to amount exactly.
func Split(amount int64, n int) []int64 {
	if n <= 0 {
		panic("tabkit: cannot split among zero people")
	}
	if amount < 0 {
		panic("tabkit: cannot split a negative amount")
	}
	parts := make([]int64, n)
	base := amount / int64(n)
	extra := int(amount % int64(n))
	for i := 0; i < n; i++ {
		parts[i] = base
		if i < extra {
			parts[i]++
		}
	}
	return parts
}

// NetBalances nets every round's shares against what each member paid.
// Members keep the order they are given, and a member with no activity still
// appears with a zero balance.
func NetBalances(members []address, rounds []Round) []Net {
	nets := make([]Net, len(members))
	for i, m := range members {
		nets[i] = Net{Addr: m, Amount: 0}
	}
	for _, r := range rounds {
		for i := range nets {
			if nets[i].Addr == r.Payer {
				nets[i].Amount += r.Amount
				break
			}
		}
		for _, s := range r.Shares {
			for i := range nets {
				if nets[i].Addr == s.Addr {
					nets[i].Amount -= s.Amount
					break
				}
			}
		}
	}
	return nets
}

// Settle turns net positions into a short list of payments. It repeatedly
// matches the largest debtor with the largest creditor, which clears the whole
// ledger in at most len(nets)-1 transfers for balances that sum to zero.
// Ties are broken by the order the members were given, so the result is
// deterministic.
func Settle(nets []Net) []Transfer {
	debtors := make([]int, 0, len(nets))
	creditors := make([]int, 0, len(nets))
	var sum int64
	for i, n := range nets {
		sum += n.Amount
		if n.Amount < 0 {
			debtors = append(debtors, i)
		} else if n.Amount > 0 {
			creditors = append(creditors, i)
		}
	}
	if sum != 0 {
		panic("tabkit: balances do not sum to zero")
	}

	out := make([]Transfer, 0, len(nets)-1)
	// pending balances, copied so the caller's slice is untouched
	left := make([]int64, len(nets))
	for i, n := range nets {
		left[i] = n.Amount
	}

	for {
		d := -1
		for _, i := range debtors {
			if left[i] < 0 && (d == -1 || left[i] < left[d]) {
				d = i
			}
		}
		c := -1
		for _, i := range creditors {
			if left[i] > 0 && (c == -1 || left[i] > left[c]) {
				c = i
			}
		}
		if d == -1 || c == -1 {
			break
		}
		amount := -left[d]
		if left[c] < amount {
			amount = left[c]
		}
		out = append(out, Transfer{From: nets[d].Addr, To: nets[c].Addr, Amount: amount})
		left[d] += amount
		left[c] -= amount
	}
	return out
}

func ApplyPayments(nets []Net, payments []Payment) {
	for _, p := range payments {
		for i := range nets {
			if nets[i].Addr == p.From {
				nets[i].Amount += p.Amount
			}
			if nets[i].Addr == p.To {
				nets[i].Amount -= p.Amount
			}
		}
	}
}

// FormatGNOT renders a ugnot amount as a decimal GNOT string with thousands
// separators, trimming trailing zeros but keeping at least two decimals:
// 12345678 becomes "12.345678", 500000 becomes "0.50", 2000000000 becomes
// "2,000.00".
func FormatGNOT(ugnot int64) string {
	sign := ""
	if ugnot < 0 {
		sign = "-"
		ugnot = -ugnot
	}
	whole := ugnot / ugnotPerGNOT
	frac := ugnot % ugnotPerGNOT

	fs := strconv.FormatInt(frac, 10)
	for len(fs) < 6 {
		fs = "0" + fs
	}
	for len(fs) > 2 && fs[len(fs)-1] == '0' {
		fs = fs[:len(fs)-1]
	}
	return sign + Commas(whole) + "." + fs
}

// Commas formats an integer with thousands separators.
func Commas(v int64) string {
	sign := ""
	if v < 0 {
		sign = "-"
		v = -v
	}
	s := strconv.FormatInt(v, 10)
	if len(s) <= 3 {
		return sign + s
	}
	var b string
	pre := len(s) % 3
	if pre > 0 {
		b = s[:pre]
		s = s[pre:]
	}
	for len(s) > 0 {
		if b != "" {
			b += ","
		}
		b += s[:3]
		s = s[3:]
	}
	return sign + b
}

// ShortAddr shortens an address to g1abcd…wxyz for display. Addresses shorter
// than the cut are returned unchanged.
func ShortAddr(addr address) string {
	s := addr.String()
	if len(s) <= 14 {
		return s
	}
	return s[:6] + "…" + s[len(s)-4:]
}
