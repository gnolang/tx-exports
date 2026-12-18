package bridge

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
)

const (
	minAmount uint64 = 1000000
	maxAmount uint64 = 100000000000
)

var (
	owner       address
	paused      bool
	nonce       uint64
	totalSupply uint64
	balances    = map[address]uint64{}
)

type Route struct {
	Name       string
	FeeBps     uint64
	EstMinutes int
	Available  bool
}

type PendingDeposit struct {
	User        address
	Gross       uint64
	Amount      uint64
	Fee         uint64
	Route       string
	ExternalRef string
	Confirmed   bool
}

var pending = map[uint64]PendingDeposit{}

func init() {
	owner = unsafe.PreviousRealm().Address()
}

func mustOwner(cur realm) {
	if cur.Previous().Address() != owner {
		panic("only owner")
	}
}

func Pause(cur realm) {
	runtime.AssertOriginCall()
	mustOwner(cur)
	paused = true
}

func Unpause(cur realm) {
	runtime.AssertOriginCall()
	mustOwner(cur)
	paused = false
}

func GetRoutes() []Route {
	return []Route{
		{Name: "official", FeeBps: 50, EstMinutes: 5, Available: true},
		{Name: "direct", FeeBps: 30, EstMinutes: 15, Available: true},
		{Name: "swap", FeeBps: 40, EstMinutes: 2, Available: true},
	}
}

func Quote(amount uint64, routeName string) (output uint64, fee uint64) {
	if amount < minAmount || amount > maxAmount {
		panic("amount out of range")
	}
	var selected Route
	found := false
	for _, r := range GetRoutes() {
		if r.Name == routeName && r.Available {
			selected = r
			found = true
			break
		}
	}
	if !found {
		panic("invalid route")
	}
	fee = amount * selected.FeeBps / 10000
	output = amount - fee
	if output == 0 {
		panic("fee exceeds amount")
	}
	return
}

func RequestDeposit(cur realm, amount uint64, routeName string, externalRef string) uint64 {
	runtime.AssertOriginCall()
	if paused {
		panic("paused")
	}
	if externalRef == "" {
		panic("missing external ref")
	}
	output, fee := Quote(amount, routeName)
	nonce++
	id := nonce
	pending[id] = PendingDeposit{
		User:        cur.Previous().Address(),
		Gross:       amount,
		Amount:      output,
		Fee:         fee,
		Route:       routeName,
		ExternalRef: externalRef,
		Confirmed:   false,
	}
	return id
}

func ConfirmDeposit(cur realm, id uint64) {
	runtime.AssertOriginCall()
	mustOwner(cur)
	if paused {
		panic("paused")
	}
	p, ok := pending[id]
	if !ok {
		panic("unknown deposit")
	}
	if p.Confirmed {
		panic("already confirmed")
	}
	balances[p.User] += p.Amount
	totalSupply += p.Amount
	p.Confirmed = true
	pending[id] = p
}

func Withdraw(cur realm, amount uint64, externalAddress string) {
	runtime.AssertOriginCall()
	if paused {
		panic("paused")
	}
	if amount < minAmount || amount > maxAmount {
		panic("amount out of range")
	}
	if externalAddress == "" {
		panic("missing external address")
	}
	user := cur.Previous().Address()
	if balances[user] < amount {
		panic("insufficient balance")
	}
	balances[user] -= amount
	totalSupply -= amount
}

func Transfer(cur realm, to address, amount uint64) {
	from := cur.Previous().Address()
	if balances[from] < amount {
		panic("insufficient balance")
	}
	balances[from] -= amount
	balances[to] += amount
}

func BalanceOf(addr address) uint64          { return balances[addr] }
func TotalSupply() uint64                    { return totalSupply }
func Owner() address                         { return owner }
func GetPending(id uint64) PendingDeposit    { return pending[id] }
func Name() string                           { return "Haven USD" }
func Symbol() string                         { return "gUSD" }
func Decimals() int                          { return 6 }

func Render(path string) string {
	status := "Active"
	if paused {
		status = "Paused"
	}
	return "# Haven\n\n" +
		"Status: " + status + "\n" +
		"Symbol: gUSD\n" +
		"Decimals: 6\n" +
		"Total supply: " + strconv.Itoa(int(totalSupply)) + "\n" +
		"Owner: " + owner.String() + "\n" +
		"Deposits issued: " + strconv.Itoa(int(nonce)) + "\n" +
		"Fees: official 0.50% / direct 0.30% / swap 0.40%\n" +
		"Min: 1 gUSD. Max: 100000 gUSD.\n"
}
