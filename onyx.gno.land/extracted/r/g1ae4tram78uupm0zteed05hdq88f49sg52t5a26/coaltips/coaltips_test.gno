package coaltips

import (
	"strings"
	"testing"

	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/sealcore"
	"gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalseal"
)

const sealPath = "gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalseal"

var (
	sg   = newSigner("tips-owner", 0, 1, 2)
	salt = fill32(0x31)
	good []byte
)

func roots(s *tsigner) (string, string) { return hx(s.rootSha), hx(s.rootKec) }

func withdrawMsg(addr, to address, amount int64, leaf int) []byte {
	sha, kec := roots(sg)
	return []byte(sealcore.AuthMessage("dev", sealPath, realmPath, addr, sha, kec, 0, leaf, WithdrawPayload(to, amount)))
}

func TestTipNeedsFinalSeal(cur realm, t *testing.T) {
	begin()
	defer end()
	asPaying(carol, 5000000)
	testing.SetRealm(testing.NewUserRealm(carol))
	mustAbort(t, "no final seal", func() { Tip(cross(cur), tvAddr00) })
	// the owner seals in coalseal with an xpub proof: commit from any wallet
	as(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	sha, kec := roots(sg)
	coalseal.Commit(cross(cur), commitHex(tvAddr00, sha, kec, salt, tvAcct0Pub, tvAcct0Chain))
	testing.SkipHeights(5)
}

func TestSealOwner(cur realm, t *testing.T) {
	begin()
	defer end()
	as(tvAddr00)
	testing.SetRealm(testing.NewUserRealm(tvAddr00))
	sha, kec := roots(sg)
	coalseal.SealWithXpub(cross(cur), tvAddr00, tvAcct0Pub, tvAcct0Chain, 0, sha, kec, salt)
	asPaying(carol, 5000000)
	testing.SetRealm(testing.NewUserRealm(carol))
	mustAbort(t, "no final seal", func() { Tip(cross(cur), tvAddr00) }) // provisional is not enough
	testing.SkipHeights(20)
}

func TestTipRules(cur realm, t *testing.T) {
	begin()
	defer end()
	asPaying(carol, 5000000)
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginSend(chainCoins("foo", 5))
	mustAbort(t, "ugnot only", func() { Tip(cross(cur), tvAddr00) })
	testing.SetOriginSend(nil)
	mustAbort(t, "ugnot only", func() { Tip(cross(cur), tvAddr00) })
	testing.SetOriginSend(chainCoins("ugnot", 5000000))
	Tip(cross(cur), tvAddr00)
	if BalanceOf(tvAddr00) != 5000000 {
		t.Fatal("tip")
	}
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/middleman"))
	mustAbort(t, "direct user call", func() { Tip(cross(cur), tvAddr00) })
	good = sg.Sign(withdrawMsg(tvAddr00, fresh, 2000000, 0), 0)
}

func TestWithdrawWrongSigFails(cur realm, t *testing.T) {
	begin()
	defer end()
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	// signature is for `fresh`, not for the thief's address
	mustAbort(t, "rejected", func() { Withdraw(cross(cur), tvAddr00, tvAtkAddr, 2000000, 0, good) })
	// or for another amount, or another leaf
	mustAbort(t, "rejected", func() { Withdraw(cross(cur), tvAddr00, fresh, 2000001, 0, good) })
	mustAbort(t, "rejected", func() { Withdraw(cross(cur), tvAddr00, fresh, 2000000, 1, good) })
	mustAbort(t, "leaf must be", func() { Withdraw(cross(cur), tvAddr00, fresh, 2000000, 64, good) })
	// malformed input
	mustAbort(t, "insufficient jar balance", func() { Withdraw(cross(cur), tvAddr00, fresh, 9000000, 0, good) })
	mustAbort(t, "valid destination", func() { Withdraw(cross(cur), tvAddr00, address("g1nope"), 1, 0, good) })
	mustAbort(t, "valid destination", func() { Withdraw(cross(cur), tvAddr00, fresh, 0, 0, good) })
	mustAbort(t, "valid destination", func() { Withdraw(cross(cur), tvAddr00, fresh, -4, 0, good) })
	mustAbort(t, "rejected", func() { Withdraw(cross(cur), tvAddr00, fresh, 2000000, 0, nil) })
	mustAbort(t, "rejected", func() { Withdraw(cross(cur), tvAddr00, fresh, 2000000, 0, good[:100]) })
	if BalanceOf(tvAddr00) != 5000000 || bal(fresh) != 0 {
		t.Fatal("nothing may have moved")
	}
}

func TestGasWithdrawViaAuthorize(cur realm, t *testing.T) {
	begin()
	defer end()
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	Withdraw(cross(cur), tvAddr00, fresh, 2000000, 0, good)
	if bal(fresh) != 2000000 || BalanceOf(tvAddr00) != 3000000 || !coalseal.LeafUsed(tvAddr00, 0) {
		t.Fatal("withdraw")
	}
}

func TestWithdrawReplayFails(cur realm, t *testing.T) {
	begin()
	defer end()
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	mustAbort(t, "already used", func() { Withdraw(cross(cur), tvAddr00, fresh, 2000000, 0, good) })
	out := Render("")
	if !strings.Contains(out, "owed to jars: 3000000") || !strings.Contains(Render("account/"+string(tvAddr00)), "xpub seal, final") {
		t.Fatal("render")
	}
	if !strings.Contains(Render("account/"+string(bob)), "no seal in coalseal") || !strings.Contains(Render("nope"), "Not found") {
		t.Fatal("render of unknown account and path")
	}
}
