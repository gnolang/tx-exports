package migrationspecimen

import "strconv"

// Escrow vault v1: account balances, an ordered pending-withdrawal queue,
// treasury/fee configuration and a monotonic sequence counter.
// Baseline state is seeded deterministically by init() only.
// The specimen exposes no public mutators: rehearsal and testnet
// inspection are read-only against this state.

type Account struct {
	ID      string
	Balance int64
}

type Pending struct {
	ID      string
	Account string
	Amount  int64
}

var accounts []Account
var pending []Pending
var treasury string
var feeBps int64
var counter int64

func init() {
	accounts = []Account{
		{ID: "alice", Balance: 100000},
		{ID: "bob", Balance: 250000},
		{ID: "carol", Balance: 75000},
	}
	pending = []Pending{
		{ID: "w-001", Account: "alice", Amount: 5000},
		{ID: "w-002", Account: "bob", Amount: 12000},
		{ID: "w-003", Account: "alice", Amount: 3000},
		{ID: "w-004", Account: "carol", Amount: 9000},
	}
	treasury = "g1treasuryvault0000000000000000000000001"
	feeBps = 250
	counter = 5
}

// Snapshot exports the full semantic v1 state as JSON for independent
// before/after invariant evaluation.
func Snapshot() string {
	out := `{"schema_version":1,"accounts":[`
	for i, a := range accounts {
		if i > 0 {
			out += ","
		}
		out += `{"id":"` + a.ID + `","balance":` + strconv.FormatInt(a.Balance, 10) + `}`
	}
	out += `],"pending":[`
	for i, p := range pending {
		if i > 0 {
			out += ","
		}
		out += `{"id":"` + p.ID + `","account":"` + p.Account + `","amount":` + strconv.FormatInt(p.Amount, 10) + `}`
	}
	out += `],"treasury":"` + treasury + `","fee_bps":` + strconv.FormatInt(feeBps, 10) +
		`,"counter":` + strconv.FormatInt(counter, 10) + `}`
	return out
}

// Render is the read-only gnoweb entrypoint. It exposes no mutation.
func Render(path string) string {
	out := "ROOTSHIFT migration specimen (v1)\n"
	out += "accounts=" + strconv.Itoa(len(accounts)) + " pending=" + strconv.Itoa(len(pending))
	out += " treasury=" + treasury + " fee_bps=" + strconv.FormatInt(feeBps, 10)
	out += " counter=" + strconv.FormatInt(counter, 10)
	return out
}
