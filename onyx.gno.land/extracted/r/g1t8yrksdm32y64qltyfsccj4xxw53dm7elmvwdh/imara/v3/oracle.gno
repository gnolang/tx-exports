package imara

import (
	"chain"
	"chain/runtime"
	"strconv"

	"gno.land/r/g1t8yrksdm32y64qltyfsccj4xxw53dm7elmvwdh/imara/oracle/v2"
)

type PriceSource interface {
	Price() (price uint64, ok bool, source string)
	// UnavailableSince is the height from which there has been no price, or 0.
	UnavailableSince() int64
	// Target is the posters' fresh middle value before the speed limit.
	Target() (uint64, bool)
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
	return uint64(p), true, "Imara oracle GNOT/USD; freshness (900 blocks) and the hourly speed limit enforced by the Imara oracle"
}

func (s ClarionSource) UnavailableSince() int64 { return oracle.UnavailableSince() }
func (s DemoFeed) UnavailableSince() int64     { return 0 }
func (s ClarionSource) Target() (uint64, bool) {
	p, ok := oracle.TargetPrice()
	if !ok || p < int64(OracleMinPrice) || p > int64(OracleMaxPrice) {
		return 0, false
	}
	return uint64(p), true
}
func (s DemoFeed) Target() (uint64, bool) {
	p, ok, _ := s.Price()
	return p, ok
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

// The published price follows the posters at a speed limit, so after a fast
// move it can sit far from what the market says. Actions that add risk use
// the lower of the two, so nobody borrows against a stale high price;
// redemptions pay out at the higher, so nobody redeems borrowers' GNOT at a
// stale low price. Liquidations use the published price itself.
func bothPrices() (published, target uint64) {
	published = requirePrice()
	target, ok := priceSource.Target()
	if !ok {
		panic(ErrOracleUnavailable)
	}
	return published, target
}

func riskPrice() uint64 {
	p, t := bothPrices()
	if t < p {
		return t
	}
	return p
}

func redeemPrices() (gate, payout uint64) {
	p, t := bothPrices()
	if t < p {
		return t, p
	}
	return p, t
}
