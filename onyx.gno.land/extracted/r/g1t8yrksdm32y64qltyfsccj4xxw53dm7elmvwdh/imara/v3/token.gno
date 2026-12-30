package imara

import (
	"chain"
	"chain/runtime"

	"gno.land/r/g1t8yrksdm32y64qltyfsccj4xxw53dm7elmvwdh/imara/imd/v1"
)

// IMD lives in its own realm (imara/imd/v1) so later collateral branches mint
// the same dollar. This realm is the GNOT branch: it mints, burns and moves
// IMD only through that realm's branch calls. Users transfer IMD there.

// imdBackend is the IMD ledger as this branch sees it. Deployed instances use
// remoteIMD; tests swap in a local ledger.
type imdBackend interface {
	Mint(cur realm, to address, amount uint64)
	Burn(cur realm, from address, amount uint64)
	Move(cur realm, from, to address, amount uint64)
	Balance(who address) uint64
	Supply() uint64
}

type remoteIMD struct{}

func (remoteIMD) Mint(cur realm, to address, amount uint64) { imd.Mint(cross(cur), to, amount) }
func (remoteIMD) Burn(cur realm, from address, amount uint64) {
	imd.Burn(cross(cur), from, amount)
}
func (remoteIMD) Move(cur realm, from, to address, amount uint64) {
	imd.Move(cross(cur), from, to, amount)
}
func (remoteIMD) Balance(who address) uint64 { return imd.BalanceOf(who) }
func (remoteIMD) Supply() uint64             { return imd.TotalSupply() }

var (
	ledgerIMD      imdBackend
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
	ledgerIMD = remoteIMD{}
	resetControls([]address{signerAddress(CouncilSigner1), signerAddress(CouncilSigner2), signerAddress(CouncilSigner3)})
	priceSource = ClarionSource{}
	if InstanceKind == "demo" {
		priceSource = DemoFeed{}
	}
	chain.Emit("imara_init", "instance", InstanceKind, "imd", "gno.land/r/g1t8yrksdm32y64qltyfsccj4xxw53dm7elmvwdh/imara/imd/v1")
}

func TotalSupply() uint64          { return ledgerIMD.Supply() }
func BalanceOf(who address) uint64 { return ledgerIMD.Balance(who) }

func requireIMD(who address, amount uint64) {
	if amount > maxAmount || BalanceOf(who) < amount {
		panic(ErrInsufficientIMD)
	}
}

func mint(cur realm, who address, amount uint64) {
	if amount == 0 {
		return
	}
	if amount > maxAmount {
		panic(ErrMath)
	}
	ledgerIMD.Mint(cur, who, amount)
}

func burn(cur realm, who address, amount uint64) {
	if amount == 0 {
		return
	}
	if amount > maxAmount || BalanceOf(who) < amount {
		panic(ErrInsufficientIMD)
	}
	ledgerIMD.Burn(cur, who, amount)
}

func moveIMD(cur realm, from, to address, amount uint64) {
	if amount == 0 {
		return
	}
	if amount > maxAmount || BalanceOf(from) < amount {
		panic(ErrInsufficientIMD)
	}
	ledgerIMD.Move(cur, from, to, amount)
}
