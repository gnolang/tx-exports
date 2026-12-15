package coalmine

import (
	"strings"
	"testing"

	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalcore"
	"gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalcanary"
)

// Tests run in source order and share realm state. TestGas* functions do a
// single realm call each (plus negligible setup), so their GAS line is the
// cost of that call in `gno test` (package load / storage gas not included).

var (
	gasReqID   int64
	thiefReqID int64
	signer     *lsigner
	spendProof coalcore.LamportProof
	ownerSalt1 = fill32(0x51)
	ownerSalt2 = fill32(0x52)
)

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

func TestGas03Commit(cur realm, t *testing.T) {
	begin()
	defer end()
	as(carol)
	testing.SetRealm(testing.NewUserRealm(carol))
	if Commit(cross(cur), fill32(0xee)) <= 0 {
		t.Fatal("commit height")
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

func TestGas04SettlePays(cur realm, t *testing.T) {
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
	// gift to another account
	asPaying(carol, 250)
	testing.SetRealm(testing.NewUserRealm(carol))
	DepositTo(cross(cur), alice)
	if BalanceOf(alice) != 250 {
		t.Fatal("DepositTo")
	}
}

// ---- seed outranks key, live on PRODUCTION with no trip (Judge R §7.1) ----

func TestOwnerVetoSetup(cur realm, t *testing.T) {
	begin()
	defer end()
	asPaying(tvAddr00, 5000000)
	testing.SetRealm(testing.NewUserRealm(tvAddr00))
	Deposit(cross(cur))
	// a thief holding the curve key of tvAddr00 requests everything
	as(tvAddr00)
	testing.SetRealm(testing.NewUserRealm(tvAddr00))
	thiefReqID = Request(cross(cur), tvAtkAddr, 5000000)
	// the seed holder commits (from any address) to its own Lamport root
	signer = newSigner("vault-owner-lamport")
	as(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	Commit(cross(cur), commitHex(tvAddr00, signer.RootHex(), ownerSalt1, tvAcct0Pub, tvAcct0Chain))
	Commit(cross(cur), commitHex(tvAddr00, signer.RootHex(), ownerSalt2, tvAcct0Pub, tvAcct0Chain))
	as(tvAddr00)
	testing.SetRealm(testing.NewUserRealm(tvAddr00))
	mustAbort(t, "commit too recent", func() {
		Claim(cross(cur), tvAddr00, tvAcct0Pub, tvAcct0Chain, 0, signer.RootHex(), ownerSalt1)
	})
	testing.SkipHeights(5)
	as(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	mustAbort(t, "pre-trip claims must be sent by the account itself", func() {
		Claim(cross(cur), tvAddr00, tvAcct0Pub, tvAcct0Chain, 0, signer.RootHex(), ownerSalt1)
	})
	as(tvAddr00)
	testing.SetRealm(testing.NewUserRealm(tvAddr00))
	mustAbort(t, "index must be in", func() {
		Claim(cross(cur), tvAddr00, tvAcct0Pub, tvAcct0Chain, -1, signer.RootHex(), ownerSalt1)
	})
	mustAbort(t, "xpub proof failed", func() {
		Claim(cross(cur), tvAddr00, tvAcct0Pub, tvAcct0Chain, 1, signer.RootHex(), ownerSalt1)
	})
}

func TestGas05ClaimXpub(cur realm, t *testing.T) {
	begin()
	defer end()
	as(tvAddr00)
	testing.SetRealm(testing.NewUserRealm(tvAddr00))
	Claim(cross(cur), tvAddr00, tvAcct0Pub, tvAcct0Chain, 0, signer.RootHex(), ownerSalt1)
}

func TestGas06EscalateAncestor(cur realm, t *testing.T) {
	begin()
	defer end()
	as(alice) // the ancestor proof needs no particular caller
	testing.SetRealm(testing.NewUserRealm(alice))
	Escalate(cross(cur), tvAddr00, tvKCoin, tvCCoin, 0, 0, signer.RootHex(), ownerSalt2)
}

func TestOwnerVetoResult(cur realm, t *testing.T) {
	begin()
	defer end()
	if !strings.Contains(Render("account/"+string(tvAddr00)), "ancestor proof, provisional") {
		t.Fatal("account page must show the provisional ancestor binding")
	}
	testing.SkipHeights(30)
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	// the binding already voided the thief's pending request
	mustAbort(t, "outflow is already void", func() { Settle(cross(cur), thiefReqID) })
	if !strings.Contains(Render("outflow/"+itoa(thiefReqID)), "account bound by xpub proof") {
		t.Fatal("outflow page must show why it was voided")
	}
	if bal(tvAtkAddr) != 0 || BalanceOf(tvAddr00) != 5000000 {
		t.Fatal("thief must get nothing; owner balance intact")
	}
	as(tvAddr00)
	testing.SetRealm(testing.NewUserRealm(tvAddr00))
	mustAbort(t, "bound to a hash key", func() { Request(cross(cur), tvAtkAddr, 1) })
	mustAbort(t, "final", func() {
		Claim(cross(cur), tvAddr00, tvAcct0Pub, tvAcct0Chain, 0, signer.RootHex(), ownerSalt1)
	})
}

func TestLamportSign(cur realm, t *testing.T) {
	begin()
	defer end()
	msg := coalcore.LamportMessage(tvChainID, realmPath, tvAddr00, fresh, 2000000, 0)
	spendProof = signer.Sign(msg, 0)
}

func TestGas07SpendLamport(cur realm, t *testing.T) {
	begin()
	defer end()
	as(relayer) // anyone may relay; the signature is the authority
	testing.SetRealm(testing.NewUserRealm(relayer))
	p := spendProof
	SpendLamport(cross(cur), tvAddr00, fresh, 2000000, 0, p.SigHex, p.OtherHex, p.PathShaHex, p.PathKecHex, p.RootShaHex, p.RootKecHex)
	if bal(fresh) != 2000000 {
		t.Fatal("lamport payout must reach the destination")
	}
}

func TestLamportResult(cur realm, t *testing.T) {
	begin()
	defer end()
	if BalanceOf(tvAddr00) != 3000000 || bankModel != 600000+250+3000000 {
		t.Fatal("lamport payout")
	}
	p := spendProof
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	mustAbort(t, "leaf 0 already used", func() {
		SpendLamport(cross(cur), tvAddr00, fresh, 2000000, 0, p.SigHex, p.OtherHex, p.PathShaHex, p.PathKecHex, p.RootShaHex, p.RootKecHex)
	})
	mustAbort(t, "lamport signature rejected", func() {
		SpendLamport(cross(cur), tvAddr00, tvAtkAddr, 2000000, 1, p.SigHex, p.OtherHex, p.PathShaHex, p.PathKecHex, p.RootShaHex, p.RootKecHex)
	})
	mustAbort(t, "leaf must be in 0..63", func() {
		SpendLamport(cross(cur), tvAddr00, fresh, 1, 64, "", "", "", "", "", "")
	})
}

func TestGas08AttemptUnpublished(cur realm, t *testing.T) {
	begin()
	defer end()
	as(tvAtkAddr)
	testing.SetRealm(testing.NewUserRealm(tvAtkAddr))
	if v := Attempt(cross(cur), tvAddr00, tvAtkAddr, 1000000, 1, tvSigValid1); v != coalcore.VerdictNotPublished {
		t.Fatal("verdict " + v)
	}
}

func TestAttemptGarbageNeverAborts(cur realm, t *testing.T) {
	begin()
	defer end()
	as(bob)
	testing.SetRealm(testing.NewUserRealm(bob))
	if v := Attempt(cross(cur), address("garbage"), bob, -1, -1, "zz"); v != coalcore.VerdictNotPublished {
		t.Fatal("verdict " + v)
	}
}

// ---- canary trip ----

func TestCanaryTrip(cur realm, t *testing.T) {
	begin()
	defer end()
	as(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	asPaying(alice, 1000)
	testing.SetRealm(testing.NewUserRealm(alice))
	Deposit(cross(cur))
	as(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	pend := Request(cross(cur), bob, 500)
	if Tripped() {
		t.Fatal("not tripped yet")
	}
	// S1 sings (in reality that needs a secp256k1 break)
	as(tvS1Addr)
	testing.SetRealm(testing.NewUserRealm(tvS1Addr))
	coalcanary.Sing(cross(cur))
	if !Tripped() || TripHeight() != coalcanary.TripHeight() {
		t.Fatal("vault must see the canary trip")
	}
	if !strings.Contains(Render(""), "TRIPPED at the source") {
		t.Fatal("render must show the unsynced trip")
	}
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	if Sync(cross(cur)) != coalcanary.TripHeight() {
		t.Fatal("sync")
	}
	as(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	mustAbort(t, "vault is tripped", func() { Request(cross(cur), bob, 1) })
	testing.SkipHeights(30)
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	if res := Settle(cross(cur), pend); !strings.Contains(res, "void: vault tripped") {
		t.Fatal("pending request must void after trip: " + res)
	}
	if BalanceOf(alice) != 1250 {
		t.Fatal("voided funds return")
	}
	// post-trip: anyone may claim an account with its xpub
	asPaying(tvAddr01, 7000)
	testing.SetRealm(testing.NewUserRealm(tvAddr01))
	Deposit(cross(cur))
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	root, salt := fill32(0x77), fill32(0x78)
	Commit(cross(cur), commitHex(tvAddr01, root, salt, tvAcct0Pub, tvAcct0Chain))
	testing.SkipHeights(5)
	Claim(cross(cur), tvAddr01, tvAcct0Pub, tvAcct0Chain, 1, root, salt)
	if !strings.Contains(Render("ai/account/"+string(tvAddr01)), "\"kind\":\"xpub\"") {
		t.Fatal("post-trip claim by a relayer")
	}
}

func TestGas09RenderHome(cur realm, t *testing.T) {
	begin()
	defer end()
	out := Render("")
	for _, want := range []string{"PRODUCTION", "TRIPPED at block", "Fully backed | yes", "gno-form exec=\"Settle\""} {
		if !strings.Contains(out, want) {
			t.Fatal("home missing: " + want)
		}
	}
}

func TestGas10RenderAI(cur realm, t *testing.T) {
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
		"rescues":                     "ancestor",
		"outflow/1":                   "settled",
		"account/" + string(tvAddr00): "final since block",
		"account/" + string(bob):      "No record",
		"commit/" + fill32(0xee):      "first seen at block",
		"nope":                        "Not found",
		"outflow/x":                   "Bad outflow id",
	}
	for p, want := range checks {
		if !strings.Contains(Render(p), want) {
			t.Fatal("Render(" + p + ") missing " + want)
		}
	}
	if bal(realmAddr()) < 0 {
		t.Fatal("bank")
	}
}
