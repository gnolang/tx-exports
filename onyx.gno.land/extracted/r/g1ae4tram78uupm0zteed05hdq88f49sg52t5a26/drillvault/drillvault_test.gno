package drillvault

import (
	"chain"
	"strings"
	"testing"

	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/vaultcore"
)

// Tests run in source order and share realm state (see helpers_test.gno).

var (
	dsigner *lsigner
	dproof  vaultcore.LamportProof
	dSalt   = fill32(0x61)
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
	// the bounty: the deployer funds the published account
	asPaying(owner, 3000000)
	testing.SetRealm(testing.NewUserRealm(owner))
	DepositTo(cross(cur), tvAddr00)
	page := Render("account/" + string(tvAddr00))
	if !strings.Contains(page, tvPriv00) || !strings.Contains(page, "public on purpose") {
		t.Fatal("published private key must be on the page")
	}
}

func TestCurveKeyCannotWithdraw(cur realm, t *testing.T) {
	begin()
	defer end()
	as(tvAddr00) // anyone holding the published key can sign as tvAddr00 ...
	testing.SetRealm(testing.NewUserRealm(tvAddr00))
	mustAbort(t, "vault is tripped", func() { Request(cross(cur), tvAtkAddr, 3000000) })
}

func TestGasAttemptValidKey(cur realm, t *testing.T) {
	begin()
	defer end()
	as(tvAtkAddr) // ... and from any address with a signature by that key
	testing.SetRealm(testing.NewUserRealm(tvAtkAddr))
	if v := Attempt(cross(cur), tvAddr00, tvAtkAddr, 1000000, 1, tvSigValid1); v != vaultcore.VerdictValidRefused {
		t.Fatal("verdict " + v)
	}
}

func TestGasAttemptWrongKey(cur realm, t *testing.T) {
	begin()
	defer end()
	as(bob)
	testing.SetRealm(testing.NewUserRealm(bob))
	if v := Attempt(cross(cur), tvAddr00, tvAtkAddr, 1000000, 1, tvSigWrongKey); v != vaultcore.VerdictBadSig {
		t.Fatal("verdict " + v)
	}
}

func TestAttemptMalformed(cur realm, t *testing.T) {
	begin()
	defer end()
	as(carol)
	testing.SetRealm(testing.NewUserRealm(carol))
	for _, sig := range []string{"", "00", "zz", tvSigValid1 + "ff"} {
		if v := Attempt(cross(cur), tvAddr00, tvAtkAddr, 1000000, 1, sig); v != vaultcore.VerdictMalformed {
			t.Fatal("verdict " + v)
		}
	}
	thieves := Render("thieves")
	if !strings.Contains(thieves, vaultcore.VerdictValidRefused) || !strings.Contains(thieves, string(carol)) {
		t.Fatal("hall of thieves")
	}
	if BalanceOf(tvAddr00) != 3000000 || bankModel != 3000000 {
		t.Fatal("attempts must not move coins")
	}
	ai := Render("ai")
	if !strings.Contains(ai, "\"label\":\"DRILL\"") || !strings.Contains(ai, "\"refused_valid\":1") || !strings.Contains(ai, "\"priv\":\""+tvPriv00+"\"") {
		t.Fatal("ai json: " + ai)
	}
}

// The rescue: the seed holder (here: the public "abandon" test mnemonic) binds
// the published account to a hash key and moves the bounty.
func TestRescueCommit(cur realm, t *testing.T) {
	begin()
	defer end()
	dsigner = newSigner("drill-rescuer")
	as(fresh)
	testing.SetRealm(testing.NewUserRealm(fresh))
	Commit(cross(cur), commitHex(tvAddr00, dsigner.RootHex(), dSalt, tvAcct0Pub, tvAcct0Chain))
	// a watch-only attacker with the (public) xpub binds first, with its own root
	Commit(cross(cur), commitHex(tvAddr00, fill32(0x66), fill32(0x67), tvAcct0Pub, tvAcct0Chain))
	testing.SkipHeights(5)
	as(tvAtkAddr)
	testing.SetRealm(testing.NewUserRealm(tvAtkAddr))
	Claim(cross(cur), tvAddr00, tvAcct0Pub, tvAcct0Chain, 0, fill32(0x66), fill32(0x67))
}

func TestGasRescueEscalate(cur realm, t *testing.T) {
	begin()
	defer end()
	as(fresh)
	testing.SetRealm(testing.NewUserRealm(fresh))
	Escalate(cross(cur), tvAddr00, tvKCoin, tvCCoin, 0, 0, dsigner.RootHex(), dSalt)
}

func TestRescueSpend(cur realm, t *testing.T) {
	begin()
	defer end()
	if !strings.Contains(Render("rescues"), "xpub") {
		t.Fatal("rescue log must show the replaced xpub binding")
	}
	dproof = dsigner.Sign(vaultcore.LamportMessage(tvChainID, realmPath, tvAddr00, fresh, 3000000, 2), 2)
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	p := dproof
	mustAbort(t, "provisional", func() {
		SpendLamport(cross(cur), tvAddr00, fresh, 3000000, 2, p.SigHex, p.OtherHex, p.PathShaHex, p.PathKecHex, p.RootShaHex, p.RootKecHex)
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
	// a production-vault signature is not valid here (instance is signed)
	wrong := dsigner.Sign(vaultcore.LamportMessage(tvChainID, "gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/vault", tvAddr00, fresh, 1, 3), 3)
	mustAbort(t, "lamport signature rejected", func() {
		SpendLamport(cross(cur), tvAddr00, fresh, 1, 3, wrong.SigHex, wrong.OtherHex, wrong.PathShaHex, wrong.PathKecHex, wrong.RootShaHex, wrong.RootKecHex)
	})
	p := dproof
	SpendLamport(cross(cur), tvAddr00, fresh, 3000000, 2, p.SigHex, p.OtherHex, p.PathShaHex, p.PathKecHex, p.RootShaHex, p.RootKecHex)
	if bal(fresh) != 3000000 || BalanceOf(tvAddr00) != 0 {
		t.Fatal("bounty must reach the rescuer's fresh address")
	}
}

func TestDrillDeposits(cur realm, t *testing.T) {
	begin()
	defer end()
	// BYO-seed mode: anyone can deposit into the drill; withdrawals need the rescue path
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
