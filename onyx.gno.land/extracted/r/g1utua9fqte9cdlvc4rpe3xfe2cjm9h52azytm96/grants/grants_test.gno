package grants_test

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
	grants "gno.land/r/g1utua9fqte9cdlvc4rpe3xfe2cjm9h52azytm96/grants"
)

const g = uint64(1_000_000)

var (
	realmAddr = chain.PackageAddress("gno.land/r/g1utua9fqte9cdlvc4rpe3xfe2cjm9h52azytm96/grants")
	sponsor   = chain.PackageAddress("gno.land/r/test/sponsor")
	payA      = chain.PackageAddress("gno.land/r/test/payA")
	payC      = chain.PackageAddress("gno.land/r/test/payC")
)

func backer(i int) address { return chain.PackageAddress("gno.land/r/test/backer" + strconv.Itoa(i)) }

func send(amount uint64) {
	if amount == 0 {
		testing.SetOriginSend(nil)
		return
	}
	testing.IssueCoins(realmAddr, chain.Coins{{Denom: "ugnot", Amount: int64(amount)}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: int64(amount)}})
}

func balance(a address) uint64 {
	return uint64(banker.NewReadonlyBanker().GetCoins(a).AmountOf("ugnot"))
}

func open(pool uint64, rlm realm) int {
	testing.SetHeight(100)
	send(pool)
	id := grants.OpenRound(cross(rlm), "Test grants", 200)
	send(0)
	grants.Propose(cross(rlm), id, "A", payA)
	grants.Propose(cross(rlm), id, "C", payC)
	return id
}

func back(id, pid int, amt uint64, rlm realm) {
	send(amt)
	grants.Back(cross(rlm), id, pid)
}

// Same vector as the Versura realm's own test: the engine, not this realm, decides the split.
func TestSameEngineSameVector(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(sponsor))
	id := open(84*g, cur)
	for i := 1; i <= 4; i++ {
		testing.SetRealm(testing.NewUserRealm(backer(i)))
		back(id, 1, 1*g, cur)
	}
	for i := 5; i <= 13; i++ {
		testing.SetRealm(testing.NewUserRealm(backer(i)))
		back(id, 2, 1*g, cur)
	}
	_, _, _, mA := grants.ProjectInfo(id, 1)
	_, _, _, mC := grants.ProjectInfo(id, 2)
	uassert.Equal(t, 12*g, mA)
	uassert.Equal(t, 72*g, mC)

	testing.SetRealm(testing.NewUserRealm(backer(1)))
	uassert.AbortsWithMessage(t, cur, "grants: round has not ended", func() { grants.Settle(cross(cur), id) })
	testing.SetHeight(200)
	testing.SetRealm(testing.NewUserRealm(backer(20)))
	uassert.AbortsWithMessage(t, cur, "grants: round is closed", func() { back(id, 1, 1*g, cur) })

	a0, c0, s0 := balance(payA), balance(payC), balance(sponsor)
	testing.SetRealm(testing.NewUserRealm(backer(2)))
	grants.Settle(cross(cur), id)
	status, _, _, _ := grants.RoundInfo(id)
	uassert.Equal(t, "Settled", status)
	uassert.Equal(t, 4*g+12*g, balance(payA)-a0)
	uassert.Equal(t, 9*g+72*g, balance(payC)-c0)
	uassert.Equal(t, uint64(0), balance(sponsor)-s0)
	uassert.AbortsWithMessage(t, cur, "grants: round already settled", func() { grants.Settle(cross(cur), id) })
}

func TestSingleBackerEarnsNothingAndPoolReturns(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(sponsor))
	id := open(10*g, cur)
	testing.SetRealm(testing.NewUserRealm(backer(1)))
	back(id, 1, 5*g, cur)
	testing.SetHeight(200)
	s0, a0 := balance(sponsor), balance(payA)
	testing.SetRealm(testing.NewUserRealm(backer(2)))
	grants.Settle(cross(cur), id)
	uassert.Equal(t, 10*g, balance(sponsor)-s0) // whole pool back to the sponsor
	uassert.Equal(t, 5*g, balance(payA)-a0)     // the backer's own money reaches the project
}

func TestRejectedPaths(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(sponsor))
	id := open(10*g, cur)
	testing.SetRealm(testing.NewUserRealm(backer(1)))
	uassert.AbortsWithMessage(t, cur, "grants: below minimum of 100000 ugnot", func() { back(id, 1, 99_999, cur) })
	uassert.AbortsWithMessage(t, cur, "grants: over the per-backer limit of 5000000 ugnot for one project", func() { back(id, 1, 6*g, cur) })
	testing.SetRealm(testing.NewUserRealm(payA))
	uassert.AbortsWithMessage(t, cur, "grants: a project's payout address cannot back it", func() { back(id, 1, 1*g, cur) })
	testing.SetRealm(testing.NewUserRealm(backer(1)))
	testing.SetOriginSend(chain.Coins{{Denom: "uatom", Amount: int64(g)}})
	uassert.AbortsWithMessage(t, cur, "grants: only ugnot is accepted", func() { grants.Back(cross(cur), id, 1) })
	send(1 * g)
	uassert.AbortsWithMessage(t, cur, "grants: no such project", func() { grants.Back(cross(cur), id, 9) })
	uassert.AbortsWithMessage(t, cur, "grants: no such round", func() { grants.Back(cross(cur), 99, 1) })
	send(0)
	uassert.AbortsWithMessage(t, cur, "grants: send a matching pool in ugnot", func() { grants.OpenRound(cross(cur), "x", 300) })
	uassert.AbortsWithMessage(t, cur, "grants: endHeight must be in the future", func() { send(g); grants.OpenRound(cross(cur), "x", 50) })
}

func TestRenderIsSanitized(cur realm, t *testing.T) {
	testing.SetHeight(100)
	testing.SetRealm(testing.NewUserRealm(sponsor))
	send(g)
	id := grants.OpenRound(cross(cur), "# Pwn\n<script>alert(1)</script> | x", 300)
	send(0)
	grants.Propose(cross(cur), id, "<img src=x onerror=alert(1)> | y", payA)
	out := grants.Render("round/" + strconv.Itoa(id))
	// every "<" must be escaped (\<), so the text renders as literal characters and never as HTML
	for i := 0; i < len(out); i++ {
		if out[i] == '<' && (i == 0 || out[i-1] != '\\') {
			t.Fatalf("unescaped < at %d in %q", i, out)
		}
	}
	uassert.False(t, strings.Contains(out, "\n# Pwn"))
	uassert.True(t, strings.Contains(grants.Render(""), "Community grants"))
	uassert.True(t, strings.Contains(grants.Render("round/9999"), "Not found"))
}
