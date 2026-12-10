package roundtab

import (
	"strings"
)

// MemberBalance is one row of the settled-up table: what a member paid into
// the tab, what share of it they consumed, and the net result.
// Positive net means the tab owes them; negative means they owe the tab.
type MemberBalance struct {
	Addr address
	Name string
	Paid int64
	Owed int64
	Net  int64
}

// Balances returns one row per member, in join order.
func Balances(tabID int) []MemberBalance {
	t := getTab(tabID)
	rows := make([]MemberBalance, len(t.Members))
	for i, m := range t.Members {
		rows[i] = MemberBalance{Addr: m.Addr, Name: m.Name}
	}
	for _, e := range t.Expenses {
		if isVoided(t, e.ID) {
			continue
		}
		for i := range rows {
			if rows[i].Addr == e.Payer {
				rows[i].Paid += e.Amount
			}
		}
		for j, p := range e.Participants {
			for i := range rows {
				if rows[i].Addr == p {
					rows[i].Owed += e.Shares[j]
				}
			}
		}
	}
	for _, s := range t.Settlements {
		for i := range rows {
			if rows[i].Addr == s.From {
				rows[i].Net += s.Amount
			}
			if rows[i].Addr == s.To {
				rows[i].Net -= s.Amount
			}
		}
	}
	for i := range rows {
		rows[i].Net += rows[i].Paid - rows[i].Owed
	}
	return rows
}

// TotalSpent returns the sum of every expense on the tab, in ugnot.
func TotalSpent(tabID int) int64 {
	t := getTab(tabID)
	var total int64
	for _, e := range t.Expenses {
		if isVoided(t, e.ID) {
			continue
		}
		total += e.Amount
	}
	return total
}

// NetBalance returns the net position of one address on a tab, in ugnot.
func NetBalance(tabID int, addr address) int64 {
	return netFor(getTab(tabID), addr)
}

// netFor is netFor without the tab lookup, for internal callers.
func netFor(t *Tab, addr address) int64 {
	var net int64
	for _, e := range t.Expenses {
		if isVoided(t, e.ID) {
			continue
		}
		if e.Payer == addr {
			net += e.Amount
		}
		for j, p := range e.Participants {
			if p == addr {
				net -= e.Shares[j]
			}
		}
	}
	for _, s := range t.Settlements {
		if s.From == addr {
			net += s.Amount
		}
		if s.To == addr {
			net -= s.Amount
		}
	}
	return net
}

// netBalances returns nets aligned with t.Members.
func netBalances(t *Tab) []int64 {
	nets := make([]int64, len(t.Members))
	for i := range t.Members {
		nets[i] = netFor(t, t.Members[i].Addr)
	}
	return nets
}

// SuggestedSettlements returns the smallest set of payments this greedy
// matching finds to clear every balance: repeatedly pay the largest debt from
// the largest creditor's side. With n-1 non-zero balances the loop finishes in
// at most n-1 transfers, and the list is empty when everyone is even.
func SuggestedSettlements(tabID int) []Settlement {
	t := getTab(tabID)
	nets := netBalances(t)

	var debtors, creditors []balanceEntry
	for i, net := range nets {
		if net < 0 {
			debtors = append(debtors, balanceEntry{t.Members[i].Addr, -net})
		} else if net > 0 {
			creditors = append(creditors, balanceEntry{t.Members[i].Addr, net})
		}
	}
	sortBalances(debtors)
	sortBalances(creditors)

	out := []Settlement{}
	i, j := 0, 0
	for i < len(debtors) && j < len(creditors) {
		pay := debtors[i].amt
		if creditors[j].amt < pay {
			pay = creditors[j].amt
		}
		out = append(out, Settlement{From: debtors[i].addr, To: creditors[j].addr, Amount: pay})
		debtors[i].amt -= pay
		creditors[j].amt -= pay
		if debtors[i].amt == 0 {
			i++
		}
		if creditors[j].amt == 0 {
			j++
		}
	}
	return out
}

// balanceEntry is one side of a suggested payment, used only for sorting.
type balanceEntry struct {
	addr address
	amt  int64
}

// sortBalances orders by amount descending, then by address ascending, so the
// rendered suggestions are stable from one block to the next.
func sortBalances(bs []balanceEntry) {
	for i := 1; i < len(bs); i++ {
		cur := bs[i]
		j := i - 1
		for j >= 0 && lessBal(cur.addr, cur.amt, bs[j].addr, bs[j].amt) {
			bs[j+1] = bs[j]
			j--
		}
		bs[j+1] = cur
	}
}

// lessBal reports whether (a,amta) sorts before (b,amtb).
func lessBal(a address, amta int64, b address, amtb int64) bool {
	if amta != amtb {
		return amta > amtb
	}
	return a.String() < b.String()
}

// ParseAmount turns a decimal GNOT string such as "12.5" into ugnot.
// Accepted: plain digits, an optional single decimal point, at most six
// decimal places. No sign, no exponent, no thousands separators.
func ParseAmount(s string) (int64, error) {
	s = strings.TrimSpace(s)
	if s == "" {
		return 0, errBadAmount
	}

	wholeText := s
	fracText := ""
	if dot := strings.IndexByte(s, '.'); dot >= 0 {
		wholeText = s[:dot]
		fracText = s[dot+1:]
		if strings.IndexByte(fracText, '.') >= 0 {
			return 0, errBadAmount
		}
	}
	if wholeText == "" {
		wholeText = "0"
	}
	if len(fracText) > 6 {
		return 0, errBadAmount
	}

	whole, ok := parseDigits(wholeText)
	if !ok {
		return 0, errBadAmount
	}
	if whole > MaxAmount/1_000_000 {
		return 0, errAmountTooLarge
	}
	var frac int64
	if fracText != "" {
		f, ok := parseDigits(fracText)
		if !ok {
			return 0, errBadAmount
		}
		scale := int64(1)
		for i := len(fracText); i < 6; i++ {
			scale *= 10
		}
		frac = f * scale
	}
	total := whole*1_000_000 + frac
	if total <= 0 {
		return 0, errBadAmount
	}
	if total > MaxAmount {
		return 0, errAmountTooLarge
	}
	return total, nil
}

// parseDigits parses an unsigned decimal string, failing on anything else or
// on overflow.
func parseDigits(s string) (int64, bool) {
	if s == "" {
		return 0, false
	}
	var v int64
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c < '0' || c > '9' {
			return 0, false
		}
		d := int64(c - '0')
		if v > (1<<62)/10 {
			return 0, false
		}
		v = v*10 + d
	}
	return v, true
}

// FormatAmount renders ugnot as a decimal GNOT string without a unit, trimming
// trailing zeros but keeping at least two decimals: 20000000 -> "20.00",
// 12500000 -> "12.50", 1 -> "0.000001".
func FormatAmount(ugnot int64) string {
	sign := ""
	if ugnot < 0 {
		sign = "-"
		ugnot = -ugnot
	}
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000

	fracText := itoa64(frac)
	for len(fracText) < 6 {
		fracText = "0" + fracText
	}
	for len(fracText) > 2 && fracText[len(fracText)-1] == '0' {
		fracText = fracText[:len(fracText)-1]
	}
	return sign + itoa64(whole) + "." + fracText
}

// itoa64 formats a non-negative int64.
func itoa64(v int64) string {
	if v == 0 {
		return "0"
	}
	var buf [20]byte
	i := len(buf)
	for v > 0 {
		i--
		buf[i] = byte('0' + v%10)
		v /= 10
	}
	return string(buf[i:])
}

// ShortAddr shortens a bech32 address for tables: first 8 and last 6 chars.
func ShortAddr(a address) string {
	s := a.String()
	if len(s) <= 18 {
		return s
	}
	return s[:8] + "…" + s[len(s)-6:]
}
