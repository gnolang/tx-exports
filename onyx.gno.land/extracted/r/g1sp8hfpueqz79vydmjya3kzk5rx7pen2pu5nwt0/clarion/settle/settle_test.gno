package settle

import (
	"chain"
	"testing"

	oracle "gno.land/r/g1sp8hfpueqz79vydmjya3kzk5rx7pen2pu5nwt0/clarion/oracle/v3"
	"gno.land/p/nt/urequire/v0"
)

const usd = 100_000_000

var oracleAddr = chain.PackageAddress("gno.land/r/g1sp8hfpueqz79vydmjya3kzk5rx7pen2pu5nwt0/clarion/oracle/v3")

func feedPrice(cur realm, sym string, price int64) {
	active, _, _, _ := oracle.GetParams()
	for _, who := range []address{"g1att1000000000000000000000000000000001", "g1att2000000000000000000000000000000002", "g1att3000000000000000000000000000000003"} {
		if s, _, _, _, _ := oracle.GetAttester(who.String()); s < active.MinStake {
			amt := active.MinStake - s
			// The -send envelope lands on the realm being called: point the
			// recipient at the oracle, then switch to the attester (a user
			// realm override leaves the recipient where it is).
			testing.SetRealm(testing.NewCodeRealm("gno.land/r/g1sp8hfpueqz79vydmjya3kzk5rx7pen2pu5nwt0/clarion/oracle/v3"))
			testing.IssueCoins(oracleAddr, chain.Coins{chain.NewCoin("ugnot", amt)})
			testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", amt)})
			testing.SetOriginSpend(nil)
			testing.SetRealm(testing.NewUserRealm(who))
			oracle.Stake(cross(cur))
		}
		testing.SetRealm(testing.NewUserRealm(who))
		oracle.Submit(cross(cur), sym, price)
	}
}

func TestResolveIsFinalAndVerifiable(cur realm, t *testing.T) {
	feedPrice(cur, "GNOT/USD", 2*usd)
	closeAt := chainHeight()
	testing.SkipHeights(1)

	user := address("g1market00000000000000000000000000000m0")
	testing.SetRealm(testing.NewUserRealm(user))
	urequire.AbortsContains(t, cur, "has not closed", func() {
		Resolve(cross(cur), "GNOT/USD", 2*usd, closeAt+5)
	})

	testing.SetRealm(testing.NewUserRealm(user))
	yes, price, id := Resolve(cross(cur), "GNOT/USD", 2*usd, closeAt)
	if !yes || price != 2*usd {
		t.Fatalf("2.0 >= 2.0 should be YES, got %v %d", yes, price)
	}
	if !Verify(id) {
		t.Fatal("resolution should verify against oracle history")
	}

	// The price later moves; resolving the same question again returns
	// the stored answer.
	feedPrice(cur, "GNOT/USD", 1*usd)
	testing.SkipHeights(1)
	testing.SetRealm(testing.NewUserRealm(user))
	yes2, _, id2 := Resolve(cross(cur), "GNOT/USD", 2*usd, closeAt)
	if !yes2 || id2 != id {
		t.Fatal("first answer must be final")
	}

	testing.SetRealm(testing.NewUserRealm(user))
	no, _, _ := Resolve(cross(cur), "GNOT/USD", 3*usd, closeAt)
	if no {
		t.Fatal("2.0 >= 3.0 should be NO")
	}
	if rec, _ := GetRecord(id); !contains(rec, "|GNOT/USD|200000000|") || !contains(rec, "|true|") {
		t.Fatalf("bad record: %s", rec)
	}
	r := Render(itoa(id))
	if !contains(r, "re-checked against the oracle") {
		t.Fatalf("proof page should self-verify:\n%s", r)
	}
}

func TestNoPriceNoAnswer(cur realm, t *testing.T) {
	testing.SkipHeights(2)
	testing.SetRealm(testing.NewUserRealm("g1market00000000000000000000000000000m0"))
	urequire.AbortsContains(t, cur, "no fresh quorum price", func() {
		Resolve(cross(cur), "NOPE/USD", usd, 1)
	})
}

func contains(s, sub string) bool {
	for i := 0; i+len(sub) <= len(s); i++ {
		if s[i:i+len(sub)] == sub {
			return true
		}
	}
	return false
}

func itoa(v uint64) string { return pad(v)[len(pad(v))-1:] }

func chainHeight() int64 { return heightNow() }
