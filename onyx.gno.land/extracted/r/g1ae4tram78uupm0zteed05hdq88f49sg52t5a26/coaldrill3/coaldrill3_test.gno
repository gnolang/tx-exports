package coaldrill3

import (
	"chain"
	"strings"
	"testing"

	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalcore3"
	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/qrc"
	"gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalqrc"
)

// Tests run in source order and share realm state (see helpers_test.gno).

var (
	dsigner *lsigner
	dproof  qrc.Proof
	dSalt   = fill32(0x61)
	dSalt2  = fill32(0x62)
)

func TestDrillTrippedFromDeploy(cur realm, t *testing.T) {
	begin()
	defer end()
	if TripHeight() <= 0 || !Tripped() {
		t.Fatal("drill must be tripped from deploy")
	}
	out := Render("")
	if !strings.Contains(out, "**DRILL** vault") || !strings.Contains(out, "DRILL on") || !strings.Contains(out, "tripped from deploy block") {
		t.Fatal("DRILL labels missing")
	}
}

func TestPublishOwnerOnly(cur realm, t *testing.T) {
	begin()
	defer end()
	as(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	mustAbort(t, "only the deployer", func() { Publish(cross(cur), tvAddr00, tvPub00, tvPriv00) })
	as(owner)
	testing.SetRealm(testing.NewUserRealm(owner))
	mustAbort(t, "pub does not derive addr", func() { Publish(cross(cur), tvAddr01, tvPub00, tvPriv00) })
	Publish(cross(cur), tvAddr00, tvPub00, tvPriv00)
	mustAbort(t, "already published", func() { Publish(cross(cur), tvAddr00, tvPub00, tvPriv00) })
	asPaying(owner, 3000000)
	testing.SetRealm(testing.NewUserRealm(owner))
	DepositTo(cross(cur), tvAddr00)
	page := Render("account/" + string(tvAddr00))
	if !strings.Contains(page, tvPriv00) || !strings.Contains(page, "public on purpose") {
		t.Fatal("published private key must be on the page")
	}
}

// The thief signs a real Request with the published key: the tx does not abort,
// nothing moves, and the Hall of Thieves gets a row.
func TestCurveKeyRequestIsLoggedNotPaid(cur realm, t *testing.T) {
	begin()
	defer end()
	as(tvAddr00)
	testing.SetRealm(testing.NewUserRealm(tvAddr00))
	n := core.Totals().Thieves
	if id := Request(cross(cur), tvAtkAddr, 3000000); id != 0 {
		t.Fatal("refused request returns 0")
	}
	if core.Totals().Thieves != n+1 || bal(tvAtkAddr) != 0 || BalanceOf(tvAddr00) != 3000000 {
		t.Fatal("nothing may move")
	}
	rec := core.Thieves(0, 1)[0]
	if rec.Caller != tvAddr00 || rec.Amount != 3000000 || rec.To != tvAtkAddr || rec.Verdict != "valid key, refused: vault tripped" {
		t.Fatal("hall record: " + rec.Verdict)
	}
}

func TestGasAttemptWrongKey(cur realm, t *testing.T) {
	begin()
	defer end()
	as(bob)
	testing.SetRealm(testing.NewUserRealm(bob))
	if v := Attempt(cross(cur), tvAddr00, tvAtkAddr, 1000000, 1, tvSigWrongKey); v != coalcore3.VerdictBadSig {
		t.Fatal("verdict " + v)
	}
}

func TestGasAttemptValidKey(cur realm, t *testing.T) {
	begin()
	defer end()
	as(tvAtkAddr)
	testing.SetRealm(testing.NewUserRealm(tvAtkAddr))
	if v := Attempt(cross(cur), tvAddr00, tvAtkAddr, 1000000, 1, tvSigValid1); v != coalcore3.VerdictValidRefused {
		t.Fatal("verdict " + v)
	}
}

func TestAttemptReplayCountedOnce(cur realm, t *testing.T) {
	begin()
	defer end()
	as(bob)
	testing.SetRealm(testing.NewUserRealm(bob))
	n := core.Totals().Thieves
	for i := 0; i < 3; i++ {
		if v := Attempt(cross(cur), tvAddr00, tvAtkAddr, 1000000, 1, tvSigValid1); v != coalcore3.VerdictDuplicate {
			t.Fatal("verdict " + v)
		}
	}
	if core.Totals().Thieves != n || core.Account(tvAddr00).Refused != 2 { // 1 refused Request + 1 valid attempt
		t.Fatal("the same signature must count once")
	}
}

func TestAttemptMalformed(cur realm, t *testing.T) {
	begin()
	defer end()
	as(carol)
	testing.SetRealm(testing.NewUserRealm(carol))
	for _, sig := range []string{"", "00", "zz", tvSigValid1 + "ff"} {
		if v := Attempt(cross(cur), tvAddr00, tvAtkAddr, 1000000, 9, sig); v != coalcore3.VerdictMalformed {
			t.Fatal("verdict " + v)
		}
	}
	thieves := Render("thieves")
	if !strings.Contains(thieves, coalcore3.VerdictValidRefused) || !strings.Contains(thieves, "vault tripped") {
		t.Fatal("hall of thieves")
	}
	if BalanceOf(tvAddr00) != 3000000 || bankModel != 3000000 {
		t.Fatal("attempts must not move coins")
	}
	ai := Render("ai")
	if !strings.Contains(ai, "\"label\":\"DRILL\"") || !strings.Contains(ai, "\"refused_valid\":2") || !strings.Contains(ai, "\"priv\":\""+tvPriv00+"\"") {
		t.Fatal("ai json: " + ai)
	}
}

// The rescue: the seed holder (here: the public "abandon" test mnemonic) seals
// the published account in coalqrc and moves the bounty with a Lamport signature.
func TestRescueCommit(cur realm, t *testing.T) {
	begin()
	defer end()
	dsigner = newSigner("drill-rescuer")
	as(fresh)
	testing.SetRealm(testing.NewUserRealm(fresh))
	coalqrc.Commit(cross(cur), commitHex(tvAddr00, dsigner.Sha(), dsigner.Kec(), dSalt, tvAcct0Pub, tvAcct0Chain))
	// a hostile seal needs key + xpub: the published key AND a leaked xpub; commits too
	coalqrc.Commit(cross(cur), commitHex(tvAddr00, fill32(0x66), fill32(0x67), dSalt2, tvAcct0Pub, tvAcct0Chain))
	testing.SkipHeights(5)
	// a thief holding only the published key cannot seal
	as(tvAddr00)
	testing.SetRealm(testing.NewUserRealm(tvAddr00))
	mustAbort(t, "no commit matches", func() {
		coalqrc.Seal(cross(cur), tvAddr00, tvAtkAcct0Pub, tvAtkAcct0Chain, 0, fill32(0x66), fill32(0x67), dSalt2)
	})
	as(tvAddr00)
	testing.SetRealm(testing.NewUserRealm(tvAddr00))
	coalqrc.Seal(cross(cur), tvAddr00, tvAcct0Pub, tvAcct0Chain, 0, fill32(0x66), fill32(0x67), dSalt2) // hostile xpub seal
}

func TestGasRescueEscalate(cur realm, t *testing.T) {
	begin()
	defer end()
	as(fresh)
	testing.SetRealm(testing.NewUserRealm(fresh))
	coalqrc.Escalate(cross(cur), tvAddr00, tvKCoin, tvCCoin, 0, 0, dsigner.Sha(), dsigner.Kec(), dSalt)
}

func TestRescueSpendProvisionalRefused(cur realm, t *testing.T) {
	begin()
	defer end()
	if !strings.Contains(Render("account/"+string(tvAddr00)), "ancestor proof, provisional") {
		t.Fatal("account page must show the provisional ancestor seal")
	}
	dproof = dsigner.Sign(qrc.AuthMessage("dev", qrcPath, realmPath, tvAddr00, 2, coalcore3.SpendPayload(fresh, 3000000)), 2)
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	p := dproof
	mustAbort(t, "provisional", func() {
		SpendLamport(cross(cur), tvAddr00, fresh, 3000000, 2, p.SigHex, p.OtherHex, p.PathShaHex, p.PathKecHex)
	})
}

// testing.SkipHeights resets the chain id in the mock context, so the wait is
// its own test (begin/end carry the height).
func TestRescueWaitD2(cur realm, t *testing.T) {
	begin()
	defer end()
	testing.SkipHeights(20)
}

func TestGasRescueSpend(cur realm, t *testing.T) {
	begin()
	defer end()
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	// a signature made for the production vault is not valid here (consumer realm is signed)
	wrong := dsigner.Sign(qrc.AuthMessage("dev", qrcPath, "gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalmine3", tvAddr00, 3, coalcore3.SpendPayload(fresh, 1)), 3)
	mustAbort(t, "lamport signature rejected", func() {
		SpendLamport(cross(cur), tvAddr00, fresh, 1, 3, wrong.SigHex, wrong.OtherHex, wrong.PathShaHex, wrong.PathKecHex)
	})
	p := dproof
	SpendLamport(cross(cur), tvAddr00, fresh, 3000000, 2, p.SigHex, p.OtherHex, p.PathShaHex, p.PathKecHex)
	if bal(fresh) != 3000000 || BalanceOf(tvAddr00) != 0 {
		t.Fatal("bounty must reach the rescuer's fresh address")
	}
	if !strings.Contains(Render("account/"+string(tvAddr00)), "ancestor proof, final since block") {
		t.Fatal("final seal on the account page")
	}
}

func TestDrillDeposits(cur realm, t *testing.T) {
	begin()
	defer end()
	asPaying(carol, 1234)
	testing.SetRealm(testing.NewUserRealm(carol))
	Deposit(cross(cur))
	if BalanceOf(carol) != 1234 {
		t.Fatal("deposit")
	}
	testing.SetOriginSend(chain.Coins{{"ugnot", 0}})
	mustAbort(t, "ugnot only", func() { Deposit(cross(cur)) })
	if !strings.Contains(Render(""), "Fully backed | yes") {
		t.Fatal("backed")
	}
}
