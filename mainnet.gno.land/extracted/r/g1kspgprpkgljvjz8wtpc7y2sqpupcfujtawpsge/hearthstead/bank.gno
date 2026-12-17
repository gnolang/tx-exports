package hearthstead

import (
	"chain"
	"strings"
	"time"
)

// The Hearth Bank.
//
// Villagers put gold in the bank and get shares. The bank lends that gold to
// neighbours for a week at a flat 10% fee; the fee goes back into the bank, so
// every share is worth a little more after each repaid loan. How much you may
// borrow grows with your reputation. A loan that runs past its day costs 2% of
// the loan more each day (up to 30%), keeps you out of the market and the bank,
// and writes your name on the Ledger's page of open debts until it is paid.

const (
	LoanDays      = 7
	LoanFeePct    = int64(10)
	LateFeePct    = int64(2)  // per day late
	LateFeeCapPct = int64(30) // at most
	LoanBase      = int64(20) // anyone may borrow this much
	LoanMax       = int64(500)
	minDeposit    = int64(1)
)

type Loan struct {
	Principal int64
	Fee       int64 // the 10% fee, owed with the principal
	Paid      int64 // repaid so far
	Taken     time.Time
	Due       time.Time
}

var (
	bankCash     int64 // gold in the vault
	bankLent     int64 // principal still out on loans
	bankShares   int64
	bankHolders  = map[address]int64{} // shares per villager
	loans        = map[address]*Loan{}
	loanOrder    []address // borrowers with an open loan, oldest first
	bankFeesEver int64
	loansEver    int64
)

// bankValue is what all shares together are worth: the vault plus money lent out.
func bankValue() int64 { return bankCash + bankLent }

// loanLimit is how much gold v may borrow: 20, plus 1 for every 5 reputation, up to 500.
// noOpenLoan keeps borrowed gold in the borrower's own hands until it is
// repaid, so a throwaway villager cannot borrow and pass the gold on.
func noOpenLoan(v *Villager) {
	if _, ok := loans[v.Addr]; ok {
		panic("repay your bank loan before giving anything away")
	}
}

func loanLimit(v *Villager) int64 {
	l := LoanBase + v.Rep/5
	if l > LoanMax {
		l = LoanMax
	}
	return l
}

func lateDays(l *Loan, now time.Time) int64 {
	if !now.After(l.Due) {
		return 0
	}
	return int64(now.Sub(l.Due)/(24*time.Hour)) + 1
}

// owed is what is left to pay on a loan right now, late fees included.
func owed(l *Loan, now time.Time) int64 {
	pct := lateDays(l, now) * LateFeePct
	if pct > LateFeeCapPct {
		pct = LateFeeCapPct
	}
	return l.Principal + l.Fee + l.Principal*pct/100 - l.Paid
}

// isDebtor reports whether a villager has a loan past its day.
func isDebtor(a address, now time.Time) bool {
	l, ok := loans[a]
	return ok && now.After(l.Due)
}

func mustNotOweLate(v *Villager, now time.Time) {
	if isDebtor(v.Addr, now) {
		panic("your loan is overdue: repay " + i64(owed(loans[v.Addr], now)) + " gold at the bank first")
	}
}

// Deposit puts gold in the Hearth Bank in exchange for shares.
func Deposit(cur realm, amount int64) int64 {
	v := mustVillager(caller())
	now := time.Now()
	rollDay(now)
	mustNotOweLate(v, now)
	if amount < minDeposit {
		panic("deposit at least 1 gold")
	}
	if v.Res[Gold] < amount {
		panic("you only have " + i64(v.Res[Gold]) + " gold")
	}
	sh := amount
	if bankShares > 0 && bankValue() > 0 {
		sh = amount * bankShares / bankValue()
	}
	if sh <= 0 {
		panic("deposit too small to buy a share")
	}
	v.Res[Gold] -= amount
	bankCash += amount
	bankShares += sh
	bankHolders[v.Addr] += sh
	chain.Emit("Deposit", "villager", v.Addr.String(), "gold", i64(amount), "shares", i64(sh))
	return sh
}

// shareGold is what n shares are worth in gold.
func shareGold(n int64) int64 {
	if bankShares == 0 {
		return 0
	}
	return n * bankValue() / bankShares
}

// Withdraw takes gold back out of the bank. Gold that is lent out comes back
// as loans are repaid, so you can only take what is in the vault.
func Withdraw(cur realm, amount int64) {
	v := mustVillager(caller())
	now := time.Now()
	rollDay(now)
	if amount <= 0 {
		panic("amount must be positive")
	}
	mine := bankHolders[v.Addr]
	if shareGold(mine) < amount {
		panic("your shares are worth " + i64(shareGold(mine)) + " gold")
	}
	if bankCash < amount {
		panic("only " + i64(bankCash) + " gold is in the vault right now; the rest is lent out")
	}
	// burn enough shares to cover the gold, rounding up so the bank never loses
	sh := (amount*bankShares + bankValue() - 1) / bankValue()
	if sh > mine {
		sh = mine
	}
	bankHolders[v.Addr] = mine - sh
	if bankHolders[v.Addr] == 0 {
		delete(bankHolders, v.Addr)
	}
	bankShares -= sh
	bankCash -= amount
	v.Res[Gold] += amount
	chain.Emit("Withdraw", "villager", v.Addr.String(), "gold", i64(amount), "shares", i64(sh))
}

// Borrow takes a one-week loan of gold from the bank, for a 10% fee.
func Borrow(cur realm, amount int64) {
	v := mustVillager(caller())
	now := time.Now()
	rollDay(now)
	if _, ok := loans[v.Addr]; ok {
		panic("repay your loan before taking another")
	}
	if amount <= 0 {
		panic("amount must be positive")
	}
	if lim := loanLimit(v); amount > lim {
		panic("you may borrow up to " + i64(lim) + " gold (reputation raises the limit)")
	}
	if amount > bankCash {
		panic("the bank only has " + i64(bankCash) + " gold to lend")
	}
	l := &Loan{Principal: amount, Fee: (amount*LoanFeePct + 99) / 100, Taken: now, Due: now.Add(LoanDays * 24 * time.Hour)}
	loans[v.Addr] = l
	loanOrder = append(loanOrder, v.Addr)
	bankCash -= amount
	bankLent += amount
	loansEver++
	v.Res[Gold] += amount
	chain.Emit("Borrow", "villager", v.Addr.String(), "gold", i64(amount), "due", l.Due.UTC().Format(time.RFC3339))
}

// Repay pays back part or all of your loan. Fees go into the bank.
func Repay(cur realm, amount int64) int64 {
	v := mustVillager(caller())
	now := time.Now()
	rollDay(now)
	l, ok := loans[v.Addr]
	if !ok {
		panic("you have no loan")
	}
	left := owed(l, now)
	if amount <= 0 || amount > left {
		amount = left
	}
	if v.Res[Gold] < amount {
		panic("you only have " + i64(v.Res[Gold]) + " gold")
	}
	v.Res[Gold] -= amount
	// the principal comes back first, then the fees
	backPrincipal := l.Principal - l.Paid
	if backPrincipal < 0 {
		backPrincipal = 0
	}
	if backPrincipal > amount {
		backPrincipal = amount
	}
	bankLent -= backPrincipal
	bankCash += amount
	bankFeesEver += amount - backPrincipal
	l.Paid += amount
	if amount == left {
		delete(loans, v.Addr)
		for i, a := range loanOrder {
			if a == v.Addr {
				loanOrder = append(loanOrder[:i:i], loanOrder[i+1:]...)
				break
			}
		}
		addRep(v, l.Principal/10) // paying on time and in full builds trust
		chain.Emit("Repaid", "villager", v.Addr.String(), "gold", i64(l.Paid))
		return 0
	}
	chain.Emit("Repay", "villager", v.Addr.String(), "gold", i64(amount))
	return owed(l, now)
}

// renderLoans is the lending half of the bank page: the vault and the open debts.
func renderLoans(now time.Time) string {
	var sb strings.Builder
	sb.WriteString("---\n\n## 🏦 Deposits and loans\n\n")
	sb.WriteString("Put gold in and earn a share of every loan fee. Borrow for " + itoa(LoanDays) + " days for a " + i64(LoanFeePct) + "% fee; late loans cost " + i64(LateFeePct) + "% more each day and are written in the Ledger.\n\n")
	sb.WriteString("| Vault | Lent out | Shares | Fees earned | Loans made |\n|---|---|---|---|---|\n")
	sb.WriteString("| " + i64(bankCash) + " gold | " + i64(bankLent) + " gold | " + i64(bankShares) + " | " + i64(bankFeesEver) + " gold | " + i64(loansEver) + " |\n\n")
	sb.WriteString("You may borrow " + i64(LoanBase) + " gold plus 1 for every 5 reputation, up to " + i64(LoanMax) + ". [Repay your loan](" + action("Repay", "amount", "0") + ")\n\n")
	sb.WriteString("- [Deposit 10 gold](" + action("Deposit", "amount", "10") + ") · [Withdraw 10 gold](" + action("Withdraw", "amount", "10") + ") · [Borrow 20 gold](" + action("Borrow", "amount", "20") + ")\n\n")
	sb.WriteString(renderDebts(now))
	return sb.String()
}

// renderDebts lists the loans that are past their day. The Ledger does not forget.
func renderDebts(now time.Time) string {
	var sb strings.Builder
	n := 0
	for _, a := range loanOrder {
		l := loans[a]
		if l == nil || !now.After(l.Due) {
			continue
		}
		if n == 0 {
			sb.WriteString("### Open debts\n\n")
		}
		n++
		sb.WriteString("- **" + nameOf(a) + "** owes " + i64(owed(l, now)) + " gold, " + i64(lateDays(l, now)) + " days late\n")
	}
	if n > 0 {
		sb.WriteString("\n")
	}
	return sb.String()
}

// bankJSON is the bank state for the game client.
func bankJSON(now time.Time, who address) string {
	s := `{"cash":` + i64(bankCash) + `,"lent":` + i64(bankLent) + `,"shares":` + i64(bankShares) + `,"fees":` + i64(bankFeesEver)
	if v, ok := villagers[who]; ok {
		s += `,"mine":` + i64(bankHolders[who]) + `,"worth":` + i64(shareGold(bankHolders[who])) + `,"limit":` + i64(loanLimit(v))
		if l, ok := loans[who]; ok {
			s += `,"owed":` + i64(owed(l, now)) + `,"due":` + ms(l.Due)
		}
	}
	return s + `}`
}

func resetBank() {
	bankCash, bankLent, bankShares, bankFeesEver, loansEver = 0, 0, 0, 0, 0
	bankHolders = map[address]int64{}
	loans = map[address]*Loan{}
	loanOrder = nil
}
