package resolver

import (
	"chain"
	"chain/runtime"
	"testing"

	"gno.land/p/nt/urequire/v0"
	oracle "gno.land/r/g1sp8hfpueqz79vydmjya3kzk5rx7pen2pu5nwt0/clarion/oracle/v4"
	settle "gno.land/r/g1sp8hfpueqz79vydmjya3kzk5rx7pen2pu5nwt0/clarion/settle/v2"
)

const oraclePath = "gno.land/r/g1sp8hfpueqz79vydmjya3kzk5rx7pen2pu5nwt0/clarion/oracle/v4"

var (
	oracleAddr = chain.PackageAddress(oraclePath)
	creator    = address("g1creator00000000000000000000000000000c0")
)

// feed stakes three attesters (once) and has each report price.
func feed(cur realm, price int64) {
	active, _, _, _ := oracle.GetParams()
	for _, who := range []address{"g1att1000000000000000000000000000000001", "g1att2000000000000000000000000000000002", "g1att3000000000000000000000000000000003"} {
		if s, _, _, _, _ := oracle.GetAttester(who.String()); s < active.MinStake {
			amt := active.MinStake - s
			testing.SetRealm(testing.NewCodeRealm(oraclePath))
			testing.IssueCoins(oracleAddr, chain.Coins{chain.NewCoin("ugnot", amt)})
			testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", amt)})
			testing.SetOriginSpend(nil)
			testing.SetRealm(testing.NewUserRealm(who))
			oracle.Stake(cross(cur))
		}
		testing.SetRealm(testing.NewUserRealm(who))
		oracle.Submit(cross(cur), "GNOT/USD", price)
	}
}

func TestMarketSettlesThroughSettle(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(creator))
	urequire.AbortsContains(t, cur, "must be in the future", func() {
		CreateMarket(cross(cur), "GNOT/USD", 3_000_000, runtime.ChainHeight())
	})

	testing.SetRealm(testing.NewUserRealm(creator))
	closeAt := runtime.ChainHeight() + 2
	id := CreateMarket(cross(cur), "GNOT/USD", 3_000_000, closeAt)

	testing.SkipHeights(2)
	feed(cur, 3_872_019) // published at the close block
	testing.SkipHeights(1)

	testing.SetRealm(testing.NewUserRealm(creator))
	yes, price, sid := Resolve(cross(cur), id)
	if !yes || price != 3_872_019 {
		t.Fatalf("0.0387 >= 0.03 should be YES, got %v %d", yes, price)
	}
	if !settle.Verify(sid) {
		t.Fatal("settle should verify its own resolution")
	}
	r, _ := settle.Get(sid)
	if r.Consumer != "gno.land/r/g1sp8hfpueqz79vydmjya3kzk5rx7pen2pu5nwt0/clarion/demo/resolver/v2" {
		t.Fatalf("settle should credit this realm, got %s", r.Consumer)
	}

	// A later price move cannot change a resolved market.
	feed(cur, 1_000_000)
	testing.SkipHeights(1)
	testing.SetRealm(testing.NewUserRealm(creator))
	if again, _, _ := Resolve(cross(cur), id); !again {
		t.Fatal("resolution must be final")
	}
	if rec, _ := GetMarket(id); rec != "GNOT/USD|3000000|"+i64(closeAt)+"|true|true|3872019|"+i64(int64(sid)) {
		t.Fatalf("unexpected record %s", rec)
	}
}
