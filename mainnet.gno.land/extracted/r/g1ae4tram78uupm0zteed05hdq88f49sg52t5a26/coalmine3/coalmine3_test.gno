package coalmine3

import (
	"strings"
	"testing"

	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalcore3"
	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/qrc"
	"gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalcanary3"
	"gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalqrc"
)

// Tests run in source order and share realm state. TestGas* functions do a
// single realm call each (plus negligible setup).

var (
	gasReqID   int64
	thiefReqID int64
	signer     *lsigner
	spendProof qrc.Proof
	ownerSalt  = fill32(0x51)
)

func TestMainnetParamsSelected(cur realm, t *testing.T) {
	// the realm picked its W with the same rule the deployed mainnet would use
	if core.Config().W != qrc.ChainParams("dev").W || core.Config().W != 30 {
		t.Fatal("test chain W")
	}
	if p := qrc.ChainParams("gnoland-1"); p.W != 1200 || p.D2 != 1200 {
		t.Fatal("mainnet params")
	}
	if coalqrc.DisputeWindow() != 20 {
		t.Fatal("coalqrc D2 on the test chain")
	}
}

func TestGas01Deposit(cur realm, t *testing.T) {
	begin()
	defer end()
	asPaying(carol, 1000000)
	testing.SetRealm(testing.NewUserRealm(carol))
	Deposit(cross(cur))
	if BalanceOf(carol) != 1000000 {
		t.Fatal("deposit")
	}
}

func TestGas02Request(cur realm, t *testing.T) {
	begin()
	defer end()
	as(carol)
	testing.SetRealm(testing.NewUserRealm(carol))
	gasReqID = Request(cross(cur), bob, 400000)
	if gasReqID != 1 || BalanceOf(carol) != 600000 {
		t.Fatal("request")
	}
}

func TestSettleTooEarly(cur realm, t *testing.T) {
	begin()
	defer end()
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	mustAbort(t, "not settleable before height", func() { Settle(cross(cur), gasReqID) })
	testing.SkipHeights(30)
}

func TestGas03SettlePays(cur realm, t *testing.T) {
	begin()
	defer end()
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	if Settle(cross(cur), gasReqID) != "paid" {
		t.Fatal("settle")
	}
	if bal(bob) != 400000 || bal(realmAddr()) != 600000 {
		t.Fatal("coins did not move as expected")
	}
}

func TestDepositAndRequestRules(cur realm, t *testing.T) {
	begin()
	defer end()
	as(carol)
	testing.SetRealm(testing.NewUserRealm(carol))
	mustAbort(t, "already settled", func() { Settle(cross(cur), gasReqID) })
	mustAbort(t, "unknown outflow", func() { Settle(cross(cur), 999) })
	mustAbort(t, "id must be positive", func() { Settle(cross(cur), 0) })
	mustAbort(t, "insufficient balance", func() { Request(cross(cur), bob, 600001) })
	mustAbort(t, "amount must be positive", func() { Request(cross(cur), bob, 0) })
	as(bob)
	testing.SetRealm(testing.NewUserRealm(bob))
	mustAbort(t, "no account", func() { Request(cross(cur), carol, 1) })
	testing.SetOriginSend(chainCoins("foo", 5))
	mustAbort(t, "ugnot only", func() { Deposit(cross(cur)) })
	testing.SetOriginSend(nil)
	mustAbort(t, "ugnot only", func() { Deposit(cross(cur)) })
	asPaying(carol, 250)
	testing.SetRealm(testing.NewUserRealm(carol))
	DepositTo(cross(cur), alice)
	if BalanceOf(alice) != 250 {
		t.Fatal("DepositTo")
	}
}

// ---- seed outranks key, live on PRODUCTION with no trip ----

func TestOwnerVetoSetup(cur realm, t *testing.T) {
	begin()
	defer end()
	asPaying(tvAddr00, 5000000)
	testing.SetRealm(testing.NewUserRealm(tvAddr00))
	Deposit(cross(cur))
	// a thief holding the curve key of tvAddr00 requests everything
	thiefReqID = Request(cross(cur), tvAtkAddr, 5000000)
	if thiefReqID <= 0 || BalanceOf(tvAddr00) != 0 {
		t.Fatal("before any seal the thief's request is pending")
	}
	// the seed holder commits in coalqrc
	signer = newSigner("vault-owner-lamport")
	as(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	coalqrc.Commit(cross(cur), commitHex(tvAddr00, signer.Sha(), signer.Kec(), ownerSalt, tvAcct0Pub, tvAcct0Chain))
	testing.SkipHeights(5)
}

func TestGas04SealInCoalqrc(cur realm, t *testing.T) {
	begin()
	defer end()
	as(tvAddr00)
	testing.SetRealm(testing.NewUserRealm(tvAddr00))
	coalqrc.Seal(cross(cur), tvAddr00, tvAcct0Pub, tvAcct0Chain, 0, signer.Sha(), signer.Kec(), ownerSalt)
	if !coalqrc.IsBound(tvAddr00) || coalqrc.IsSealed(tvAddr00) {
		t.Fatal("provisional")
	}
}

func TestSealVoidsThiefRequestAndRequestIsLogged(cur realm, t *testing.T) {
	begin()
	defer end()
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	// the seal voids the pending request immediately (not even mature)
	res := Settle(cross(cur), thiefReqID)
	if !strings.Contains(res, "void: account sealed in coalqrc") {
		t.Fatal("must void: " + res)
	}
	if bal(tvAtkAddr) != 0 || BalanceOf(tvAddr00) != 5000000 {
		t.Fatal("thief gets nothing; owner balance intact")
	}
	// the thief signs another Request with the leaked key: NO abort, nothing moves, it is logged
	as(tvAddr00)
	testing.SetRealm(testing.NewUserRealm(tvAddr00))
	before := core.Totals()
	if id := Request(cross(cur), tvAtkAddr, 5000000); id != 0 {
		t.Fatal("refused request returns 0")
	}
	after := core.Totals()
	if after.Liabilities != before.Liabilities || after.Pending != 0 || after.Thieves != before.Thieves+1 || bal(tvAtkAddr) != 0 {
		t.Fatal("refusal must not move coins and must log one entry")
	}
	rec := core.Thieves(0, 1)[0]
	if rec.Kind != "request" || rec.Caller != tvAddr00 || rec.To != tvAtkAddr || rec.Amount != 5000000 || rec.Height <= 0 ||
		!strings.Contains(rec.Verdict, "valid key, refused: account sealed") {
		t.Fatal("hall record: " + rec.Verdict)
	}
	if !strings.Contains(Render("thieves"), "valid key, refused: account sealed") {
		t.Fatal("hall page")
	}
	testing.SkipHeights(20) // D2: the seal becomes final
	if !coalqrc.IsSealed(tvAddr00) {
		t.Fatal("final")
	}
	if id := Request(cross(cur), tvAtkAddr, 1); id != 0 || !strings.Contains(core.Thieves(0, 1)[0].Verdict, "account sealed") {
		t.Fatal("final seal refusal")
	}
}

func TestLamportSign(cur realm, t *testing.T) {
	begin()
	defer end()
	msg := qrc.AuthMessage("dev", qrcPath, realmPath, tvAddr00, 0, coalcore3.SpendPayload(fresh, 2000000))
	spendProof = signer.Sign(msg, 0)
}

func TestGas05SpendLamport(cur realm, t *testing.T) {
	begin()
	defer end()
	as(relayer) // anyone may relay; the signature is the authority
	testing.SetRealm(testing.NewUserRealm(relayer))
	p := spendProof
	// wrong destination: the signature does not cover it, and no leaf is burned
	mustAbort(t, "lamport signature rejected", func() {
		SpendLamport(cross(cur), tvAddr00, tvAtkAddr, 2000000, 0, p.SigHex, p.OtherHex, p.PathShaHex, p.PathKecHex)
	})
	SpendLamport(cross(cur), tvAddr00, fresh, 2000000, 0, p.SigHex, p.OtherHex, p.PathShaHex, p.PathKecHex)
	if bal(fresh) != 2000000 {
		t.Fatal("lamport payout must reach the destination")
	}
}

func TestLamportResult(cur realm, t *testing.T) {
	begin()
	defer end()
	if BalanceOf(tvAddr00) != 3000000 || bankModel != 600000+250+3000000 {
		t.Fatal("lamport payout accounting")
	}
	p := spendProof
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	mustAbort(t, "already used", func() {
		SpendLamport(cross(cur), tvAddr00, fresh, 2000000, 0, p.SigHex, p.OtherHex, p.PathShaHex, p.PathKecHex)
	})
	mustAbort(t, "leaf must be in 0..63", func() { SpendLamport(cross(cur), tvAddr00, fresh, 1, 64, "", "", "", "") })
	mustAbort(t, "insufficient balance", func() { SpendLamport(cross(cur), tvAddr00, fresh, 3000001, 1, "", "", "", "") })
	if !strings.Contains(Render("account/"+string(tvAddr00)), "xpub proof, final since block") {
		t.Fatal("account page must show the coalqrc seal")
	}
	if !strings.Contains(Render("ai/account/"+string(tvAddr00)), "\"leaves_used\":1") {
		t.Fatal("account json")
	}
}

func TestGas06AttemptUnpublished(cur realm, t *testing.T) {
	begin()
	defer end()
	as(tvAtkAddr)
	testing.SetRealm(testing.NewUserRealm(tvAtkAddr))
	if v := Attempt(cross(cur), tvAddr00, tvAtkAddr, 1000000, 1, tvSigValid1); v != coalcore3.VerdictNotPublished {
		t.Fatal("verdict " + v)
	}
}

func TestAttemptGarbageNeverAborts(cur realm, t *testing.T) {
	begin()
	defer end()
	as(bob)
	testing.SetRealm(testing.NewUserRealm(bob))
	if v := Attempt(cross(cur), address("garbage"), bob, -1, -1, "zz"); v != coalcore3.VerdictNotPublished {
		t.Fatal("verdict " + v)
	}
}

// ---- canary trip: the curve-key Request is refused, logged, no abort ----

func TestCanaryTrip(cur realm, t *testing.T) {
	begin()
	defer end()
	asPaying(alice, 1000)
	testing.SetRealm(testing.NewUserRealm(alice))
	Deposit(cross(cur))
	as(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	pend := Request(cross(cur), bob, 500)
	if Tripped() || pend <= 0 {
		t.Fatal("not tripped yet")
	}
	as(tvS1Addr)
	testing.SetRealm(testing.NewUserRealm(tvS1Addr))
	coalcanary3.Sing(cross(cur))
	if !Tripped() || TripHeight() != coalcanary3.TripHeight() {
		t.Fatal("vault must see the canary trip")
	}
	if !strings.Contains(Render(""), "TRIPPED at the source") {
		t.Fatal("render must show the unsynced trip")
	}
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	if Sync(cross(cur)) != coalcanary3.TripHeight() {
		t.Fatal("sync")
	}
	as(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	n := core.Totals().Thieves
	if id := Request(cross(cur), bob, 1); id != 0 {
		t.Fatal("tripped Request is refused, not aborted")
	}
	if core.Totals().Thieves != n+1 || !strings.Contains(core.Thieves(0, 1)[0].Verdict, "valid key, refused: vault tripped") {
		t.Fatal("tripped Request must be logged")
	}
	testing.SkipHeights(30)
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	if res := Settle(cross(cur), pend); !strings.Contains(res, "void: vault tripped") {
		t.Fatal("pending request must void after trip: " + res)
	}
	if BalanceOf(alice) != 1250 {
		t.Fatal("voided funds return")
	}
}

func TestGas07RenderHome(cur realm, t *testing.T) {
	begin()
	defer end()
	out := Render("")
	for _, want := range []string{"PRODUCTION", "TRIPPED at block", "Fully backed | yes", "gno-form exec=\"Settle\"", "W = 30"} {
		if !strings.Contains(out, want) {
			t.Fatal("home missing: " + want)
		}
	}
}

func TestGas08RenderAI(cur realm, t *testing.T) {
	begin()
	defer end()
	out := Render("ai")
	if !strings.HasPrefix(out, "{") || !strings.HasSuffix(out, "}") || !strings.Contains(out, "\"label\":\"PRODUCTION\"") ||
		!strings.Contains(out, "\"backed\":true") || !strings.Contains(out, "\"tripped\":true") {
		t.Fatal("ai json: " + out)
	}
}

func TestRenderPaths(cur realm, t *testing.T) {
	begin()
	defer end()
	checks := map[string]string{
		"thieves":                     "Hall of Thieves",
		"thieves/2":                   "No entries",
		"accounts":                    "account/",
		"outflows":                    "lamport",
		"outflow/1":                   "settled",
		"account/" + string(tvAddr00): "final since block",
		"account/" + string(bob):      "No record",
		"nope":                        "Not found",
		"outflow/x":                   "Bad outflow id",
	}
	for p, want := range checks {
		if !strings.Contains(Render(p), want) {
			t.Fatal("Render(" + p + ") missing " + want)
		}
	}
}
