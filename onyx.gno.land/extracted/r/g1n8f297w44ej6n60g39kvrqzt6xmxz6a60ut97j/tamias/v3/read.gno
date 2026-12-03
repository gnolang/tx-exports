package tamias

import (
	"chain/banker"
	"chain/runtime/unsafe"
)

// realmAddr is this realm's own address. It is read once at deploy time,
// when the current realm is this package; inside a non-crossing function the
// current realm is the caller's, so it cannot be read there.
var realmAddr address

func init() {
	realmAddr = unsafe.CurrentRealm().Address()
}

// Receipt is what a seller checks before serving: the state of the payment
// that agent made with op, who it paid and how much. state is "" when there
// is no such payment. A seller must serve only when state is exactly "PAID",
// payee is itself and amount is its price, and must accept each op once.
// Denied and pending payments also return a payee and amount.
func Receipt(id uint64, agent address, op string) (state string, payee address, amount int64) {
	j := getJob(id)
	if j == nil {
		return "", "", 0
	}
	p := j.payment(agent, op)
	if p == nil {
		return "", "", 0
	}
	return p.State, p.Payee, p.Amount
}

// Remaining is what an agent can still spend under its own limit.
func Remaining(id uint64, agent address) int64 {
	j := getJob(id)
	if j == nil {
		return 0
	}
	a := j.agent(agent)
	if a == nil || j.revoked(a) {
		return 0
	}
	return a.Lim.Left()
}

// Totals returns a job's money: deposited, spent, reserved and refunded.
func Totals(id uint64) (deposited, spent, reserved, refunded int64) {
	j := getJob(id)
	if j == nil {
		return 0, 0, 0, 0
	}
	return j.Deposited, j.Spent, j.Reserved, j.Refunded
}

// Solvency returns the realm's ugnot balance and what it owes all jobs.
// balance >= owed must always hold; anyone can check it.
func Solvency() (balance, owed int64) {
	// GetCoin reads one denom. GetCoins would read every denom the realm
	// holds, and anyone can send it junk denoms to make this page and query
	// arbitrarily expensive (Gno review checklist, case 11).
	balance = banker.NewReadonlyBanker().GetCoin(realmAddr, denom)
	jobs.Iterate("", "", func(_ string, v any) bool {
		owed += v.(*Job).owed()
		return false
	})
	return balance, owed
}

// JobCount is the number of jobs ever opened.
func JobCount() uint64 { return nextID }
