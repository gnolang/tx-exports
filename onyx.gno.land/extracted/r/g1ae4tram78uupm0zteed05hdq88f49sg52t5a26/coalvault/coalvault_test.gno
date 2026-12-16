package coalvault

import (
	"strings"
	"testing"

	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/sealcore"
	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/vaultcore4"
	"gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalcanary3"
	"gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalseal"
)

// Tests run in source order and share realm state. TestGas* functions do a
// single realm call each (plus negligible setup). end() checks the accounting
// invariant after every test.

var (
	gasReqID   int64
	thiefReqID int64
	sgThief    = newSigner("vault-thief", 0, 1)
	sgOwner    = newSigner("vault-owner", 0, 1, 2, 3, 63)
	ownerSalt  = fill32(0x51)
	spendProof []byte
)

func roots(s *tsigner) (string, string) { return hx(s.rootSha), hx(s.rootKec) }

func spendMsg(addr, to address, amount int64, leaf int, rootSha string, epoch int) []byte {
	kec := hx(sgThief.rootKec)
	if rootSha == hx(sgOwner.rootSha) {
		kec = hx(sgOwner.rootKec)
	}
	return []byte(sealcore.AuthMessage("dev", sealPath, realmPath, addr, rootSha, kec, epoch, leaf, vaultcore4.SpendPayload(to, amount)))
}

func TestMainnetParamsSelected(cur realm, t *testing.T) {
	if core.Config().W != sealcore.ChainParams("dev").W || core.Config().W != 30 {
		t.Fatal("test chain W")
	}
	if p := sealcore.ChainParams("gnoland-1"); p.W != 1200 || p.D2 != 1200 || p.K != 21600 {
		t.Fatal("mainnet params")
	}
	if k, d2, _ := coalseal.Windows(); k != 40 || d2 != 20 {
		t.Fatal("coalseal windows on the test chain")
	}
	if core.Config().MaxPending != 8 {
		t.Fatal("at most 8 pending requests")
	}
}

func TestGas01Deposit(cur realm, t *testing.T) {
	begin()
	defer end()
	asPaying(carol, 1000000)
	testing.SetRealm(testing.NewUserRealm(carol))
	Deposit(cross(cur))
	testing.SetOriginSend(nil) // one call per transaction: no coins on the next one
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

func TestMalformedInputEveryEntry(cur realm, t *testing.T) {
	begin()
	defer end()
	as(carol)
	testing.SetRealm(testing.NewUserRealm(carol))
	mustAbort(t, "already settled", func() { Settle(cross(cur), gasReqID) })
	mustAbort(t, "unknown outflow", func() { Settle(cross(cur), 999) })
	mustAbort(t, "id must be positive", func() { Settle(cross(cur), 0) })
	mustAbort(t, "id must be positive", func() { Settle(cross(cur), -4) })
	mustAbort(t, "insufficient balance", func() { Request(cross(cur), bob, 600001) })
	mustAbort(t, "amount must be positive", func() { Request(cross(cur), bob, 0) })
	mustAbort(t, "amount must be positive", func() { Request(cross(cur), bob, -5) })
	mustAbort(t, "invalid destination", func() { Request(cross(cur), address("g1nope"), 5) })
	as(bob)
	testing.SetRealm(testing.NewUserRealm(bob))
	mustAbort(t, "no account", func() { Request(cross(cur), carol, 1) })
	testing.SetOriginSend(chainCoins("foo", 5))
	mustAbort(t, "ugnot only", func() { Deposit(cross(cur)) })
	testing.SetOriginSend(chainCoins("ugnot", 0))
	mustAbort(t, "ugnot only", func() { Deposit(cross(cur)) })
	testing.SetOriginSend(nil)
	mustAbort(t, "ugnot only", func() { Deposit(cross(cur)) })
	mustAbort(t, "ugnot only", func() { DepositTo(cross(cur), alice) })
	asPaying(carol, 250)
	testing.SetRealm(testing.NewUserRealm(carol))
	mustAbort(t, "invalid address", func() { DepositTo(cross(cur), address("g1nope")) })
	DepositTo(cross(cur), alice)
	if BalanceOf(alice) != 250 {
		t.Fatal("DepositTo")
	}
	// Spend with garbage: leaf out of range, no account, bad addresses, empty proof
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	mustAbort(t, "leaf must be in 0..63", func() { Spend(cross(cur), carol, fresh, 1, 64, nil) })
	mustAbort(t, "leaf must be in 0..63", func() { Spend(cross(cur), carol, fresh, 1, -1, nil) })
	mustAbort(t, "amount must be positive", func() { Spend(cross(cur), carol, fresh, 0, 1, nil) })
	mustAbort(t, "invalid destination", func() { Spend(cross(cur), carol, address("g1nope"), 5, 1, nil) })
	mustAbort(t, "invalid account", func() { Spend(cross(cur), address("g1nope"), fresh, 5, 1, nil) })
	mustAbort(t, "no account", func() { Spend(cross(cur), bob, fresh, 5, 1, nil) })
	mustAbort(t, "insufficient balance", func() { Spend(cross(cur), carol, fresh, 600001, 1, nil) })
	mustAbort(t, "no FINAL seal", func() { Spend(cross(cur), carol, fresh, 5, 1, nil) })
}

// ---- the owner is attacked: thief with the key seals first, the seed answers ----

func TestOwnerDepositAndThiefRequest(cur realm, t *testing.T) {
	begin()
	defer end()
	asPaying(tvAddr00, 5000000)
	testing.SetRealm(testing.NewUserRealm(tvAddr00))
	Deposit(cross(cur))
	testing.SetOriginSend(nil) // one call per transaction: no coins on the next one
	// a thief holding the leaked key of tvAddr00 requests everything: before any seal it is pending
	thiefReqID = Request(cross(cur), tvAtkAddr, 5000000)
	if thiefReqID <= 0 || BalanceOf(tvAddr00) != 0 {
		t.Fatal("before any seal the thief's request is pending")
	}
}

// Threats 2 and 9: the thief seals provisionally with the key (one transaction).
func TestThreat2And9ThiefSealsFirst(cur realm, t *testing.T) {
	begin()
	defer end()
	as(tvAddr00)
	testing.SetRealm(testing.NewUserRealm(tvAddr00))
	sha, kec := roots(sgThief)
	coalseal.SealWithKey(cross(cur), sha, kec)
	if !coalseal.IsBound(tvAddr00) || coalseal.IsSealed(tvAddr00) {
		t.Fatal("provisional")
	}
	// R7: the provisional seal voids the pending request at Settle, even before maturity
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	res := Settle(cross(cur), thiefReqID)
	if !strings.Contains(res, "void: account sealed in coalseal") {
		t.Fatal("must void: " + res)
	}
	if bal(tvAtkAddr) != 0 || BalanceOf(tvAddr00) != 5000000 {
		t.Fatal("the pending request is voided; the money is intact")
	}
	// R7: the normal key is refused WITHOUT aborting, and the refusal is logged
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
	if rec.Caller != tvAddr00 || rec.To != tvAtkAddr || rec.Amount != 5000000 || rec.Height <= 0 || rec.Verdict != vaultcore4.ReasonProvisional {
		t.Fatal("hall record: " + rec.Verdict)
	}
	// threat 9: coins cannot leave while provisional, not even with the thief's own signature
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	mustAbort(t, "no FINAL seal", func() { Spend(cross(cur), tvAddr00, fresh, 100, 0, make([]byte, 33152)) })
	if bal(fresh) != 0 || BalanceOf(tvAddr00) != 5000000 {
		t.Fatal("nothing may move")
	}
	// the owner comes back from another wallet and commits
	as(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	osha, okec := roots(sgOwner)
	coalseal.Commit(cross(cur), commitHex(tvAddr00, osha, okec, ownerSalt, tvAcct0Pub, tvAcct0Chain))
	testing.SkipHeights(5)
}

func TestGas04OwnerOverturns(cur realm, t *testing.T) {
	begin()
	defer end()
	as(tvAddr00)
	testing.SetRealm(testing.NewUserRealm(tvAddr00))
	osha, okec := roots(sgOwner)
	coalseal.SealWithXpub(cross(cur), tvAddr00, tvAcct0Pub, tvAcct0Chain, 0, osha, okec, ownerSalt)
	if kind, _, _, final := coalseal.SealInfo(tvAddr00); kind != "xpub" || final {
		t.Fatal("the owner's xpub proof replaced the thief's key seal")
	}
}

func TestProvisionalStillBlocksThenFinal(cur realm, t *testing.T) {
	begin()
	defer end()
	as(tvAddr00)
	testing.SetRealm(testing.NewUserRealm(tvAddr00))
	if Request(cross(cur), tvAtkAddr, 1) != 0 {
		t.Fatal("the owner's own provisional seal also refuses the normal key")
	}
	testing.SkipHeights(20) // D2: final
	if !coalseal.IsSealed(tvAddr00) {
		t.Fatal("final")
	}
	if Request(cross(cur), tvAtkAddr, 1) != 0 || core.Thieves(0, 1)[0].Verdict != vaultcore4.ReasonSealed {
		t.Fatal("final seal refusal")
	}
	osha, _ := roots(sgOwner)
	spendProof = sgOwner.Sign(spendMsg(tvAddr00, fresh, 2000000, 0, osha, 0), 0)
}

func TestGas05Spend(cur realm, t *testing.T) {
	begin()
	defer end()
	as(relayer) // anyone may relay; the signature is the authority
	testing.SetRealm(testing.NewUserRealm(relayer))
	Spend(cross(cur), tvAddr00, fresh, 2000000, 0, spendProof)
	if bal(fresh) != 2000000 {
		t.Fatal("the payout must reach the destination")
	}
}

func TestSpendResultAndRefusals(cur realm, t *testing.T) {
	begin()
	defer end()
	if BalanceOf(tvAddr00) != 3000000 || bankModel != 600000+250+3000000 {
		t.Fatal("payout accounting")
	}
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	p := spendProof
	// replay, other destination, other amount, other leaf: the signature covers none of them
	mustAbort(t, "already used", func() { Spend(cross(cur), tvAddr00, fresh, 2000000, 0, p) })
	mustAbort(t, "rejected", func() { Spend(cross(cur), tvAddr00, tvAtkAddr, 2000000, 1, p) })
	mustAbort(t, "rejected", func() { Spend(cross(cur), tvAddr00, fresh, 2000001, 1, p) })
	mustAbort(t, "rejected", func() { Spend(cross(cur), tvAddr00, fresh, 2000000, 1, p) })
	mustAbort(t, "insufficient balance", func() { Spend(cross(cur), tvAddr00, fresh, 3000001, 1, p) })
	// the thief's own signature (made under the thief's roots) is useless now
	tsha, _ := roots(sgThief)
	tp := sgThief.Sign(spendMsg(tvAddr00, tvAtkAddr, 100, 1, tsha, 0), 1)
	mustAbort(t, "rejected", func() { Spend(cross(cur), tvAddr00, tvAtkAddr, 100, 1, tp) })
	if bal(tvAtkAddr) != 0 || BalanceOf(tvAddr00) != 3000000 {
		t.Fatal("nothing may have moved")
	}
	out := Render("account/" + string(tvAddr00))
	if !strings.Contains(out, "xpub proof, final since block") || !strings.Contains(out, "Keys used / rotations | 1 of 64") {
		t.Fatal("account page must show the coalseal seal: " + out)
	}
	if !strings.Contains(Render("ai/account/"+string(tvAddr00)), "\"leaves_used\":1") {
		t.Fatal("account json")
	}
}

// Threat 8 at the vault: it cannot forget to check, and an invalid proof aborts the whole transaction.
func TestThreat8SpendInvalidProofAbortsAll(cur realm, t *testing.T) {
	begin()
	defer end()
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	osha, _ := roots(sgOwner)
	good := sgOwner.Sign(spendMsg(tvAddr00, fresh, 10, 2, osha, 0), 2)
	bad := append([]byte(nil), good...)
	bad[20000] ^= 0x01
	freshBefore, ownerBefore, bankBefore := bal(fresh), BalanceOf(tvAddr00), bal(realmAddr())
	mustAbort(t, "rejected", func() { Spend(cross(cur), tvAddr00, fresh, 10, 2, bad) })
	if bal(fresh) != freshBefore || BalanceOf(tvAddr00) != ownerBefore || bal(realmAddr()) != bankBefore {
		t.Fatal("an invalid proof must move nothing")
	}
	if coalseal.LeafUsed(tvAddr00, 2) {
		t.Fatal("an invalid proof must not burn a leaf")
	}
	Spend(cross(cur), tvAddr00, fresh, 10, 2, good)
	if bal(fresh) != freshBefore+10 {
		t.Fatal("the valid proof pays")
	}
}

// ---- canary trip: the normal-key Request is refused, logged, no abort ----

func TestCanaryTrip(cur realm, t *testing.T) {
	begin()
	defer end()
	asPaying(alice, 1000)
	testing.SetRealm(testing.NewUserRealm(alice))
	Deposit(cross(cur))
	testing.SetOriginSend(nil) // one call per transaction: no coins on the next one
	as(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	pend := Request(cross(cur), bob, 500)
	if Tripped() || pend <= 0 {
		t.Fatal("not tripped yet")
	}
	// the S1 key sings: only its own address can, which needs the S1 private key
	as(tvS1Addr)
	testing.SetRealm(testing.NewUserRealm(tvS1Addr))
	coalcanary3.Sing(cross(cur))
	if !coalcanary3.Demonstrated() || !Tripped() {
		t.Fatal("tripped")
	}
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	res := Settle(cross(cur), pend)
	if !strings.Contains(res, "void: vault tripped") {
		t.Fatal("settle voids on a tripped vault: " + res)
	}
	if BalanceOf(alice) != 1250 {
		t.Fatal("funds returned") // 1000 deposited + 250 gifted earlier
	}
	as(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	if id := Request(cross(cur), bob, 100); id != 0 {
		t.Fatal("tripped request is refused without abort")
	}
	if core.Thieves(0, 1)[0].Verdict != vaultcore4.ReasonTripped {
		t.Fatal("tripped verdict")
	}
	// a Spend with a valid signature still works on a tripped vault: the seal is the way out
	if Sync(cross(cur)) != core.TripHeight() || core.TripHeight() <= 0 {
		t.Fatal("sync")
	}
}

func TestRenderPaths(cur realm, t *testing.T) {
	begin()
	defer end()
	checks := map[string]string{
		"":                            "What can go wrong",
		"thieves":                     "valid key, refused",
		"accounts":                    string(tvAddr00),
		"outflows":                    "| spend |",
		"outflow/1":                   "Settleable from",
		"account/" + string(carol):    "Free balance",
		"account/" + string(tvAtkAddr): "No record",
		"ai":                          "\"tripped\":true",
		"nope":                        "Not found",
	}
	for p, want := range checks {
		if !strings.Contains(Render(p), want) {
			t.Fatal("Render(" + p + ") missing " + want + " :: " + Render(p))
		}
	}
	ai := Render("ai")
	if !strings.HasPrefix(ai, "{") || !strings.HasSuffix(ai, "}") || strings.Count(ai, "{") != strings.Count(ai, "}") || strings.Count(ai, "[") != strings.Count(ai, "]") {
		t.Fatal("ai json shape")
	}
	if !strings.Contains(ai, "\"backed\":true") {
		t.Fatal("must be backed")
	}
}
