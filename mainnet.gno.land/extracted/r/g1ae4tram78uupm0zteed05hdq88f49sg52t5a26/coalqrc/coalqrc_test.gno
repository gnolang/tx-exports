package coalqrc

import (
	"chain/runtime"
	"strings"
	"testing"

	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/qrc"
)

// Tests run in source order and share realm state. TestGas* do one realm call each.

const consumer = "gno.land/r/test/consumer"

var (
	owner    *lsigner
	hostile  *lsigner
	ownerSh  = fill32(0x51)
	hostSh   = fill32(0x52)
	hostSalt = fill32(0x53)
	proof0   qrc.Proof
)

var heightModel int64

func begin() {
	if heightModel > 0 {
		testing.SetHeight(heightModel)
	}
}

func end() { heightModel = runtime.ChainHeight() }

func as(who address) { testing.SetOriginCaller(who) }

func TestParams(cur realm, t *testing.T) {
	begin()
	defer end()
	if DisputeWindow() != 20 || network() != "LOCAL/TEST (dev)" {
		t.Fatal("test chain gets testnet params")
	}
	if qrc.ChainParams("gnoland-1").D2 != 1200 || qrc.ChainParams("gnoland-1").W != 1200 || qrc.ChainParams("onyx-1").D2 != 20 {
		t.Fatal("per-chain params")
	}
	if !strings.Contains(Render(""), "Escalate reveals the hardened coin-type-118 key") {
		t.Fatal("home must carry the Escalate warning")
	}
}

func TestGas01Commit(cur realm, t *testing.T) {
	begin()
	defer end()
	owner, hostile = newSigner("owner-lamport"), newSigner("hostile-lamport")
	as(tvAddr00)
	testing.SetRealm(testing.NewUserRealm(tvAddr00))
	if Commit(cross(cur), commitHex(tvAddr00, owner.Sha(), owner.Kec(), ownerSh, tvAcct0Pub, tvAcct0Chain)) <= 0 {
		t.Fatal("commit height")
	}
	// the hostile (earlier-than-owner? no: later) commit, by someone with key + xpub
	as(bob)
	testing.SetRealm(testing.NewUserRealm(bob))
	Commit(cross(cur), commitHex(tvAddr00, hostile.Sha(), hostile.Kec(), hostSalt, tvAcct0Pub, tvAcct0Chain))
	testing.SkipHeights(5)
}

func TestThiefWithKeyOnlyCannotSeal(cur realm, t *testing.T) {
	begin()
	defer end()
	// the thief signs as tvAddr00 (leaked key) but has no xpub of the seed
	as(tvAddr00)
	testing.SetRealm(testing.NewUserRealm(tvAddr00))
	mustAbort(t, "xpub proof failed", func() {
		Commit(cross(cur), commitHex(tvAddr00, owner.Sha(), owner.Kec(), fill32(0x77), tvAtkAcct0Pub, tvAtkAcct0Chain))
		testing.SkipHeights(5)
		Seal(cross(cur), tvAddr00, tvAtkAcct0Pub, tvAtkAcct0Chain, 0, owner.Sha(), owner.Kec(), fill32(0x77))
	})
	if IsBound(tvAddr00) || IsSealed(tvAddr00) {
		t.Fatal("must stay unsealed")
	}
}

func TestSealRules(cur realm, t *testing.T) {
	begin()
	defer end()
	as(bob) // an xpub holder who is not the account
	testing.SetRealm(testing.NewUserRealm(bob))
	mustAbort(t, "must be sent by the account itself", func() {
		Seal(cross(cur), tvAddr00, tvAcct0Pub, tvAcct0Chain, 0, owner.Sha(), owner.Kec(), ownerSh)
	})
	as(tvAddr00)
	testing.SetRealm(testing.NewUserRealm(tvAddr00))
	mustAbort(t, "index must be in", func() {
		Seal(cross(cur), tvAddr00, tvAcct0Pub, tvAcct0Chain, -1, owner.Sha(), owner.Kec(), ownerSh)
	})
	mustAbort(t, "xpub proof failed", func() {
		Seal(cross(cur), tvAddr00, tvAcct0Pub, tvAcct0Chain, 1, owner.Sha(), owner.Kec(), ownerSh)
	})
}

// A hostile seal by someone with key + xpub whose commit came LATER than the owner's loses.
func TestGas02Seal(cur realm, t *testing.T) {
	begin()
	defer end()
	as(tvAddr00)
	testing.SetRealm(testing.NewUserRealm(tvAddr00))
	Seal(cross(cur), tvAddr00, tvAcct0Pub, tvAcct0Chain, 0, owner.Sha(), owner.Kec(), ownerSh)
	if !IsBound(tvAddr00) || IsSealed(tvAddr00) {
		t.Fatal("provisional until D2")
	}
	kind, h, final := SealInfo(tvAddr00)
	if kind != "xpub" || h <= 0 || final {
		t.Fatal("SealInfo")
	}
	sha, kec := Roots(tvAddr00)
	if sha != owner.Sha() || kec != owner.Kec() {
		t.Fatal("Roots")
	}
	mustAbort(t, "already sealed to these roots", func() {
		Seal(cross(cur), tvAddr00, tvAcct0Pub, tvAcct0Chain, 0, owner.Sha(), owner.Kec(), ownerSh)
	})
	mustAbort(t, "earlier or equal commit", func() {
		Seal(cross(cur), tvAddr00, tvAcct0Pub, tvAcct0Chain, 0, hostile.Sha(), hostile.Kec(), hostSalt)
	})
}

func TestGas03EscalateOverride(cur realm, t *testing.T) {
	begin()
	defer end()
	// the owner escalates to an ancestor seal of a second root set (relayed, any caller)
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	Commit(cross(cur), commitHex(tvAddr00, hostile.Sha(), hostile.Kec(), fill32(0x54), tvAcct0Pub, tvAcct0Chain))
	testing.SkipHeights(5)
	Escalate(cross(cur), tvAddr00, tvKCoin, tvCCoin, 0, 0, hostile.Sha(), hostile.Kec(), fill32(0x54))
	kind, _, final := SealInfo(tvAddr00)
	if kind != "ancestor" || final {
		t.Fatal("escalated")
	}
	sha, _ := Roots(tvAddr00)
	if sha != hostile.Sha() {
		t.Fatal("roots after escalate")
	}
	owner = hostile // from now on the bound key set is this one
	testing.SkipHeights(20)
	if !IsSealed(tvAddr00) {
		t.Fatal("final after D2")
	}
	mustAbort(t, "final", func() {
		Escalate(cross(cur), tvAddr00, tvKCoin, tvCCoin, 0, 0, owner.Sha(), owner.Kec(), fill32(0x54))
	})
}

func TestAuthorizeSign(cur realm, t *testing.T) {
	begin()
	defer end()
	msg := qrc.AuthMessage("dev", realmPath, consumer, tvAddr00, 0, "withdraw:"+string(fresh)+":5")
	proof0 = owner.Sign(msg, 0)
}

func TestGas04Authorize(cur realm, t *testing.T) {
	begin()
	defer end()
	p := proof0
	// a user may not call it
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	if err := Authorize(cross(cur), tvAddr00, 0, "withdraw:"+string(fresh)+":5", p.SigHex, p.OtherHex, p.PathShaHex, p.PathKecHex); err == nil {
		t.Fatal("user call must be refused")
	}
	testing.SetRealm(testing.NewCodeRealm(consumer))
	err := Authorize(cross(cur), tvAddr00, 0, "withdraw:"+string(fresh)+":5", p.SigHex, p.OtherHex, p.PathShaHex, p.PathKecHex)
	if err != nil {
		t.Fatal("authorize: " + err.Error())
	}
	if !LeafUsed(tvAddr00, 0) || LeafUsed(tvAddr00, 1) {
		t.Fatal("leaf accounting")
	}
}

func TestAuthorizeReplayRejected(cur realm, t *testing.T) {
	begin()
	defer end()
	p := proof0
	testing.SetRealm(testing.NewCodeRealm(consumer))
	err := Authorize(cross(cur), tvAddr00, 0, "withdraw:"+string(fresh)+":5", p.SigHex, p.OtherHex, p.PathShaHex, p.PathKecHex)
	if err == nil || !strings.Contains(err.Error(), "already used") {
		t.Fatal("replay must be rejected")
	}
	// another consumer realm cannot use the signature
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/evil"))
	if err := Authorize(cross(cur), tvAddr00, 1, "withdraw:"+string(fresh)+":5", p.SigHex, p.OtherHex, p.PathShaHex, p.PathKecHex); err == nil {
		t.Fatal("signature must not work for another consumer or leaf")
	}
	// unsealed account
	testing.SetRealm(testing.NewCodeRealm(consumer))
	if err := Authorize(cross(cur), tvAddr01, 0, "x", p.SigHex, p.OtherHex, p.PathShaHex, p.PathKecHex); err == nil {
		t.Fatal("unsealed account")
	}
	if err := Authorize(cross(cur), tvAddr00, 64, "x", p.SigHex, p.OtherHex, p.PathShaHex, p.PathKecHex); err == nil {
		t.Fatal("leaf range")
	}
	if err := Authorize(cross(cur), tvAddr00, 2, strings.Repeat("x", 2000), p.SigHex, p.OtherHex, p.PathShaHex, p.PathKecHex); err == nil {
		t.Fatal("payload cap")
	}
}

func TestRenderPaths(cur realm, t *testing.T) {
	begin()
	defer end()
	checks := map[string]string{
		"":                            "Sealed accounts (provisional + final) | 1",
		"import":                      "coalqrc.Authorize(cross(cur)",
		"account/" + string(tvAddr00): "FINAL since block",
		"account/" + string(bob):      "Not sealed",
		"sealed":                      "| ancestor | final |",
		"rescues":                     "ancestor",
		"rescues/2":                   "None yet",
		"commit/" + fill32(0xee):      "No commit",
		"ai":                          "\"leaves_used\":1",
		"nope":                        "Not found",
		"sealed/x":                    "Not found",
	}
	for p, want := range checks {
		if !strings.Contains(Render(p), want) {
			t.Fatal("Render(" + p + ") missing " + want + " :: " + Render(p))
		}
	}
}
