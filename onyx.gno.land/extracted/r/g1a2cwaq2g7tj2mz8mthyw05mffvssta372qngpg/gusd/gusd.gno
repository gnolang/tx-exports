package gusd

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
)

var (
	name        = "Haven USD"
	symbol      = "gUSD"
	decimals    = 6
	totalSupply uint64
	balances    = map[address]uint64{}
	bridgeRealm address
	owner       address
)

func init() {
	owner = unsafe.PreviousRealm().Address()
}

func SetBridge(cur realm, bridge address) {
	runtime.AssertOriginCall()
	if cur.Previous().Address() != owner {
		panic("only owner")
	}
	if bridgeRealm != address("") && bridge != bridgeRealm {
		panic("bridge already set")
	}
	bridgeRealm = bridge
}

func Mint(cur realm, to address, amount uint64) {
	if cur.Previous().Address() != bridgeRealm {
		panic("only bridge can mint")
	}
	if amount == 0 {
		panic("zero amount")
	}
	balances[to] += amount
	totalSupply += amount
}

func Burn(cur realm, from address, amount uint64) {
	if cur.Previous().Address() != bridgeRealm {
		panic("only bridge can burn")
	}
	if balances[from] < amount {
		panic("insufficient balance")
	}
	balances[from] -= amount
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

func BalanceOf(addr address) uint64 {
	return balances[addr]
}

func TotalSupply() uint64 {
	return totalSupply
}

func Owner() address {
	return owner
}

func Bridge() address {
	return bridgeRealm
}

func Name() string    { return name }
func Symbol() string  { return symbol }
func Decimals() int   { return decimals }

func Render(path string) string {
	return "# Haven USD (gUSD)\n\n" +
		"Symbol: " + symbol + "\n" +
		"Decimals: " + strconv.Itoa(decimals) + "\n" +
		"Total supply: " + strconv.Itoa(int(totalSupply)) + "\n" +
		"Owner: " + owner.String() + "\n" +
		"Bridge: " + bridgeRealm.String() + "\n"
}
