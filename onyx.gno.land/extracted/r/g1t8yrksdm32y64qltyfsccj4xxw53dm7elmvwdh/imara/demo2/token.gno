package demo2

import (
	"chain"
	"chain/runtime"

	"gno.land/p/nt/grc20/v0"
	"gno.land/r/nt/grc20reg/v0"
)

var (
	token          *grc20.Token
	ledger         *grc20.PrivateLedger
	registryKey    string
	realmAddress   address
	deployer       address
	reserveAddress address
	savingsAddress address
	spAddress      address
)

func init(cur realm) {
	realmAddress = cur.Address()
	deployer = cur.Previous().Address()
	reserveAddress = chain.PackageAddress(string(realmAddress) + "/reserve")
	savingsAddress = chain.PackageAddress(string(realmAddress) + "/savings")
	spAddress = chain.PackageAddress(string(realmAddress) + "/sp")
	savingsLaunchHeight = runtime.ChainHeight()
	token, ledger = grc20.NewToken("Imara Dollar", "IMD", IMDDecimals, 0, cur)
	registryKey = grc20reg.Register(cross(cur), token, "")
	priceSource = ClarionSource{}
	if InstanceKind == "demo" {
		priceSource = DemoFeed{}
	}
	chain.Emit("imara_init", "instance", InstanceKind, "registry_key", registryKey)
}

func RegistryKey() string                     { return registryKey }
func TokenID() string                         { return token.ID() }
func TotalSupply() uint64                     { return uint64(token.TotalSupply()) }
func BalanceOf(who address) uint64            { return uint64(token.BalanceOf(who)) }
func Allowance(owner, spender address) uint64 { return uint64(token.Allowance(owner, spender)) }

func requireIMD(who address, amount uint64) {
	if amount > maxAmount || BalanceOf(who) < amount {
		panic(ErrInsufficientIMD)
	}
}

func mint(who address, amount uint64) {
	if amount == 0 {
		return
	}
	if amount > maxAmount || ledger.Mint(who, int64(amount)) != nil {
		panic(ErrMath)
	}
}

func burn(who address, amount uint64) {
	if amount == 0 {
		return
	}
	if amount > maxAmount || ledger.Burn(who, int64(amount)) != nil {
		panic(ErrInsufficientIMD)
	}
}

func moveIMD(from, to address, amount uint64) {
	if amount == 0 {
		return
	}
	if amount > maxAmount || ledger.Transfer(from, to, int64(amount)) != nil {
		panic(ErrInsufficientIMD)
	}
}

func Transfer(cur realm, to address, amount uint64) {
	noSend(cur)
	positive(amount)
	moveIMD(cur.Previous().Address(), to, amount)
}

func Approve(cur realm, spender address, amount uint64) {
	noSend(cur)
	if amount > maxAmount || ledger.Approve(cur.Previous().Address(), spender, int64(amount)) != nil {
		panic(ErrMath)
	}
}

func TransferFrom(cur realm, from, to address, amount uint64) {
	noSend(cur)
	positive(amount)
	if ledger.TransferFrom(from, cur.Previous().Address(), to, int64(amount)) != nil {
		panic(ErrInsufficientIMD)
	}
}
