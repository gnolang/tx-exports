package coaltipjar

import (
	"strings"
	"testing"

	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/qrc"
	"gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalqrc"
)

var (
	signer *lsigner
	good   qrc.Proof
	salt   = fill32(0x31)
)

func TestTipNeedsFinalSeal(cur realm, t *testing.T) {
	begin()
	defer end()
	signer = newSigner("tipjar-owner")
	asPaying(carol, 5000000)
	testing.SetRealm(testing.NewUserRealm(carol))
	mustAbort(t, "no final seal", func() { Tip(cross(cur), tvAddr00) })
	// the owner seals in coalqrc
	as(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	coalqrc.Commit(cross(cur), commitHex(tvAddr00, signer.Sha(), signer.Kec(), salt, tvAcct0Pub, tvAcct0Chain))
	testing.SkipHeights(5)
}

func TestSealOwner(cur realm, t *testing.T) {
	begin()
	defer end()
	as(tvAddr00)
	testing.SetRealm(testing.NewUserRealm(tvAddr00))
	coalqrc.Seal(cross(cur), tvAddr00, tvAcct0Pub, tvAcct0Chain, 0, signer.Sha(), signer.Kec(), salt)
	asPaying(carol, 5000000)
	testing.SetRealm(testing.NewUserRealm(carol))
	mustAbort(t, "no final seal", func() { Tip(cross(cur), tvAddr00) }) // provisional is not enough
	testing.SkipHeights(20)
}

func TestTipAndSigs(cur realm, t *testing.T) {
	begin()
	defer end()
	asPaying(carol, 5000000)
	testing.SetRealm(testing.NewUserRealm(carol))
	Tip(cross(cur), tvAddr00)
	if BalanceOf(tvAddr00) != 5000000 {
		t.Fatal("tip")
	}
	good = signer.Sign(qrc.AuthMessage("dev", "gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalqrc", realmPath, tvAddr00, 0, WithdrawPayload(fresh, 2000000)), 0)
}

func TestWithdrawWrongSigFails(cur realm, t *testing.T) {
	begin()
	defer end()
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	p := good
	// signature is for `fresh`, not for the thief's address
	mustAbort(t, "lamport signature rejected", func() {
		Withdraw(cross(cur), tvAddr00, tvAtkAddr, 2000000, 0, p.SigHex, p.OtherHex, p.PathShaHex, p.PathKecHex)
	})
	// or for another amount
	mustAbort(t, "lamport signature rejected", func() {
		Withdraw(cross(cur), tvAddr00, fresh, 2000001, 0, p.SigHex, p.OtherHex, p.PathShaHex, p.PathKecHex)
	})
	// a thief who only has the curve key signs nothing the jar accepts
	mustAbort(t, "insufficient jar balance", func() {
		Withdraw(cross(cur), tvAddr00, fresh, 9000000, 0, p.SigHex, p.OtherHex, p.PathShaHex, p.PathKecHex)
	})
	if BalanceOf(tvAddr00) != 5000000 || bal(fresh) != 0 {
		t.Fatal("nothing may have moved")
	}
}

func TestGasWithdrawViaAuthorize(cur realm, t *testing.T) {
	begin()
	defer end()
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	p := good
	Withdraw(cross(cur), tvAddr00, fresh, 2000000, 0, p.SigHex, p.OtherHex, p.PathShaHex, p.PathKecHex)
	if bal(fresh) != 2000000 || BalanceOf(tvAddr00) != 3000000 || !coalqrc.LeafUsed(tvAddr00, 0) {
		t.Fatal("withdraw")
	}
}

func TestWithdrawReplayFails(cur realm, t *testing.T) {
	begin()
	defer end()
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	p := good
	mustAbort(t, "already used", func() {
		Withdraw(cross(cur), tvAddr00, fresh, 2000000, 0, p.SigHex, p.OtherHex, p.PathShaHex, p.PathKecHex)
	})
	out := Render("")
	if !strings.Contains(out, "owed to jars: 3000000") || !strings.Contains(Render("account/"+string(tvAddr00)), "xpub seal, final") {
		t.Fatal("render")
	}
}
