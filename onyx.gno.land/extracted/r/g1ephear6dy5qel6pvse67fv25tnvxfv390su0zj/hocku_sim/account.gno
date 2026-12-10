package hocku_sim

const (
	idleLedger = "idle"
	goalLedger = "goal"
)

type account struct {
	idleReserve int64
	goalBalance int64
	totalSwept  int64
}

type strategyPosition struct {
	strategyID string
	reference  string
	mode       string
	basis      int64
	version    uint64
}

// AccountView is a read-only value. No references to persistent state escape.
type AccountView struct {
	Owner         address
	IdleReserve   int64
	GoalBalance   int64
	TotalSwept    int64
	DeployedBasis int64
}

var accounts = make(map[address]account)
var positions = make(map[address]strategyPosition)
var cashLiability int64

// GetAccount uses owner solely as a read selector. Unknown accounts are zero.
func GetAccount(owner address) AccountView {
	a := accounts[owner]
	return AccountView{
		Owner: owner, IdleReserve: a.idleReserve, GoalBalance: a.goalBalance,
		TotalSwept: a.totalSwept, DeployedBasis: positions[owner].basis,
	}
}

// replaceAccount is the single writer for the native cash ledgers. Position
// basis and historical earnings are not native cash liabilities.
func replaceAccount(cur realm, owner address, next account) {
	previous := accounts[owner]
	previousCash := addAmount(previous.idleReserve, previous.goalBalance)
	nextCash := addAmount(next.idleReserve, next.goalBalance)
	liability := addAmount(subtractAmount(cashLiability, previousCash, "invalid_cash_liability"), nextCash)
	if liability > nativeCash(cur) {
		panic("insolvent_cash_ledger")
	}
	accounts[owner] = next
	cashLiability = liability
}

// creditIdle consumes native cash already received by the realm.
func creditIdle(cur realm, owner address, amount int64) {
	if amount == 0 { // A valid invoice can allocate 0% to reserve.
		return
	}
	next := accounts[owner]
	next.idleReserve = addAmount(next.idleReserve, amount)
	replaceAccount(cur, owner, next)
}

// creditGoal is for verified realized proceeds. A later sweep must validate
// its position receipt and received balance delta before using this helper.
func creditGoal(cur realm, owner address, amount int64) {
	positiveAmount(amount)
	next := accounts[owner]
	next.goalBalance = addAmount(next.goalBalance, amount)
	next.totalSwept = addAmount(next.totalSwept, amount)
	replaceAccount(cur, owner, next)
}

// withdrawCash authenticates the owner and uses that same address as payee.
// Callers cannot supply either the account to debit or a payout address.
func withdrawCash(cur realm, ledger string, amount int64) {
	owner := directOwner(cur)
	requireNoAttachedFunds()
	positiveAmount(amount)
	next := accounts[owner]
	switch ledger {
	case idleLedger:
		next.idleReserve = subtractAmount(next.idleReserve, amount, "insufficient_idle_balance")
	case goalLedger:
		next.goalBalance = subtractAmount(next.goalBalance, amount, "insufficient_goal_balance")
	default:
		panic("invalid_cash_ledger")
	}
	replaceAccount(cur, owner, next)
	sendNative(cur, owner, amount)
	if cashLiability > nativeCash(cur) {
		panic("insolvent_cash_ledger")
	}
}
