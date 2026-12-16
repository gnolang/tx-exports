package imara

import (
	"chain"
	"chain/runtime"
	"strconv"

	"gno.land/r/g1t8yrksdm32y64qltyfsccj4xxw53dm7elmvwdh/imara/oracle/v1"
)

type PriceSource interface {
	Price() (price uint64, ok bool, source string)
}
type ClarionSource struct{}
type DemoFeed struct{}

var (
	priceSource PriceSource
	demoPrice   uint64
	demoHeight  int64
	demoSet     bool
)

func validClarion(price int64, attesters int, available bool) bool {
	return available && attesters >= OracleMinAttesters && price >= int64(OracleMinPrice) && price <= int64(OracleMaxPrice)
}

func (s ClarionSource) Price() (uint64, bool, string) {
	p, count, available := oracle.GetPrice(ClarionSymbol)
	if !validClarion(p, count, available) {
		return 0, false, "Imara oracle: unavailable, insufficient fresh attesters, or price out of range"
	}
	return uint64(p), true, "Imara oracle GNOT/USD; freshness enforced by Imara oracle (900 blocks)"
}

func demoAvailable(price uint64, set bool, at, now int64) bool {
	return set && price >= OracleMinPrice && price <= OracleMaxPrice && now >= at && now-at <= DemoPriceMaxAgeBlocks
}

func (s DemoFeed) Price() (uint64, bool, string) {
	if !demoAvailable(demoPrice, demoSet, demoHeight, runtime.ChainHeight()) {
		return 0, false, "DemoFeed: unset, stale, or price out of range"
	}
	return demoPrice, true, "DEMO DemoFeed; set at height " + strconv.FormatInt(demoHeight, 10)
}

func SetDemoPrice(cur realm, price uint64) {
	noSend(cur)
	if InstanceKind != "demo" {
		panic(ErrDemoOnly)
	}
	if cur.Previous().Address() != deployer {
		panic(ErrNotDeployer)
	}
	if price < OracleMinPrice || price > OracleMaxPrice {
		panic(ErrOracleUnavailable)
	}
	demoPrice, demoHeight, demoSet = price, runtime.ChainHeight(), true
	chain.Emit("demo_price", "price", u(price), "height", strconv.FormatInt(demoHeight, 10))
}

func OraclePrice() (uint64, bool, string) { return priceSource.Price() }
func requirePrice() uint64 {
	p, ok, _ := OraclePrice()
	if !ok {
		panic(ErrOracleUnavailable)
	}
	return p
}
