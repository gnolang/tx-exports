package coalcore

import (
	"strings"
	"testing"
)

// Addresses with no key relation to the vectors.
const (
	alice = address("g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh") // testutils "alice"
	bob   = address("g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu")
)

func claimIn(caller, addr address, pub, chain string, idx uint32, root, salt string) ClaimInput {
	return ClaimInput{Caller: caller, Addr: addr, PubHex: pub, ChainHex: chain, Index: idx, RootHex: root, SaltHex: salt}
}

func escIn(caller, addr address, k, c string, acct, idx uint32, root, salt string) EscalateInput {
	return EscalateInput{Caller: caller, Addr: addr, KHex: k, CHex: c, Account: acct, Index: idx, RootHex: root, SaltHex: salt}
}

// ---------------------------------------------------------------- config

func TestConfigValidation(t *testing.T) {
	bad := []Config{
		{Label: "x", W: 0, N: 5, D2: 20, MaxPending: 8},
		{Label: "x", W: 30, N: 0, D2: 20, MaxPending: 8},
		{Label: "x", W: 30, N: 5, D2: 0, MaxPending: 8},
		{Label: "x", W: 30, N: 5, D2: 20, MaxPending: 0},
		{Label: "x", W: 30, N: 5, D2: 20, MaxPending: 65},
		{Label: "", W: 30, N: 5, D2: 20, MaxPending: 8},
	}
	for i, c := range bad {
		if _, err := New(c); err == nil {
			t.Fatal("config " + string(rune('0'+i)) + " accepted")
		}
	}
	v := newV(t)
	if v.Config().W != 30 || v.TripHeight() != 0 || v.Tripped(1000) {
		t.Fatal("fresh vault state")
	}
}

// ---------------------------------------------------------------- deposit / request / settle

func TestDepositRequestSettle(t *testing.T) {
	v := newV(t)
	mustErr(t, v.Deposit(alice, 0, 100), "zero deposit")
	mustErr(t, v.Deposit(alice, -5, 100), "negative deposit")
	mustErr(t, v.Deposit(address("nope"), 5, 100), "invalid address")
	mustOK(t, v.Deposit(alice, 1000, 100), "deposit")
	id, err := v.Request(alice, false, bob, 400, 101)
	mustOK(t, err, "request")
	av := v.Account(alice, 101)
	if av.Balance != 600 || av.PendingSum != 400 || len(av.Pending) != 1 {
		t.Fatal("reservation wrong")
	}
	tot := v.Totals()
	if tot.Liabilities != 1000 || tot.Pending != 400 {
		t.Fatal("totals wrong")
	}
	_, err = v.Settle(id, 101+29)
	mustErr(t, err, "settle before W")
	p, err := v.Settle(id, 101+30)
	mustOK(t, err, "settle at W")
	if !p.Pay || p.To != bob || p.Amount != 400 || p.Voided {
		t.Fatal("payout wrong")
	}
	_, err = v.Settle(id, 200)
	mustErr(t, err, "double settle")
	_, err = v.Settle(999, 200)
	mustErr(t, err, "unknown id")
	if v.Totals().Liabilities != 600 || v.Totals().PaidOut != 400 {
		t.Fatal("after settle totals")
	}
	o, ok := v.Outflow(id)
	if !ok || o.Status != StatusSettled || o.ClosedHeight != 131 || o.SettleHeight != 131 {
		t.Fatal("outflow view")
	}
	mustInv(t, v)
}

func TestRequestRules(t *testing.T) {
	v := newV(t)
	_, err := v.Request(alice, false, bob, 1, 100)
	mustErr(t, err, "no account")
	mustOK(t, v.Deposit(alice, 100, 100), "deposit")
	_, err = v.Request(alice, true, bob, 1, 100)
	mustErr(t, err, "session key")
	_, err = v.Request(alice, false, address("bad"), 1, 100)
	mustErr(t, err, "bad destination")
	_, err = v.Request(alice, false, bob, 0, 100)
	mustErr(t, err, "zero amount")
	_, err = v.Request(alice, false, bob, 101, 100)
	mustErr(t, err, "over balance")
	for i := 0; i < 8; i++ {
		_, err = v.Request(alice, false, bob, 1, 100)
		mustOK(t, err, "request within cap")
	}
	_, err = v.Request(alice, false, bob, 1, 100)
	mustErr(t, err, "9th pending")
	if !strings.Contains(err.Error(), "too many pending") {
		t.Fatal("cap message: " + err.Error())
	}
	// settle one, then a new request fits again
	_, err = v.Settle(1, 130)
	mustOK(t, err, "settle 1")
	_, err = v.Request(alice, false, bob, 1, 130)
	mustOK(t, err, "request after a slot freed")
	mustInv(t, v)
}

// ---------------------------------------------------------------- trip

func TestTripVoidsAllUnsettled(t *testing.T) {
	v := newV(t)
	mustOK(t, v.Deposit(alice, 1000, 100), "deposit")
	early, _ := v.Request(alice, false, bob, 100, 100) // matures at 130
	late, _ := v.Request(alice, false, bob, 200, 125)  // matures at 155
	if v.Trip(0) || v.Trip(-1) {
		t.Fatal("trip with non-positive height accepted")
	}
	if !v.Trip(140) {
		t.Fatal("trip not set")
	}
	if v.Trip(120) || v.TripHeight() != 140 {
		t.Fatal("trip must be one-way, first height sticks")
	}
	if v.Tripped(139) || !v.Tripped(140) {
		t.Fatal("Tripped boundary")
	}
	// matured before the trip but never settled: SPEC voids ALL unsettled.
	p, err := v.Settle(early, 141)
	mustOK(t, err, "settle after trip")
	if p.Pay || !p.Voided {
		t.Fatal("matured request must be voided after trip")
	}
	p, err = v.Settle(late, 141) // not even mature: still voided immediately
	mustOK(t, err, "settle immature after trip")
	if p.Pay || !p.Voided {
		t.Fatal("immature request must be voided after trip")
	}
	if v.Account(alice, 141).Balance != 1000 {
		t.Fatal("voided funds must return to balance")
	}
	_, err = v.Request(alice, false, bob, 1, 141)
	mustErr(t, err, "request after trip")
	mustInv(t, v)
}

func TestSettleBeforeTripHeightStillPays(t *testing.T) {
	v := newV(t)
	mustOK(t, v.Deposit(alice, 50, 100), "deposit")
	id, _ := v.Request(alice, false, bob, 50, 100)
	v.Trip(500) // a future trip height (e.g. recorded but not reached) does not block
	p, err := v.Settle(id, 130)
	mustOK(t, err, "settle")
	if !p.Pay {
		t.Fatal("must pay before trip height")
	}
	mustInv(t, v)
}

// ---------------------------------------------------------------- commit

func TestCommitRules(t *testing.T) {
	v := newV(t)
	_, _, err := v.Commit(alice, "zz", 100)
	mustErr(t, err, "bad hex")
	_, _, err = v.Commit(alice, fill32(1)[:62], 100)
	mustErr(t, err, "short hash")
	c, created, err := v.Commit(alice, fill32(7), 100)
	mustOK(t, err, "commit")
	if !created || c.Height != 100 || c.Committer != alice {
		t.Fatal("commit record")
	}
	c, created, err = v.Commit(bob, "0x"+strings.ToUpper(fill32(7)), 105)
	mustOK(t, err, "recommit")
	if created || c.Height != 100 || c.Committer != alice {
		t.Fatal("earliest commit must be kept")
	}
	if !v.GetCommit(fill32(7)).Found || v.GetCommit(fill32(8)).Found {
		t.Fatal("GetCommit")
	}
}

// ---------------------------------------------------------------- claim (xpub), real bip32proof

func TestClaimPreTripTwoFactorAndVoid(t *testing.T) {
	v := newV(t)
	root, salt := fill32(0xa1), fill32(0x51)
	mustOK(t, v.Deposit(tvAddr00, 1000, 100), "deposit")
	thiefReq, _ := v.Request(tvAddr00, false, tvAtkAddr, 900, 101) // the "thief" with the curve key
	h := commitHex(tvAddr00, root, salt, tvAcct0Pub, tvAcct0Chain)
	_, _, err := v.Commit(alice, h, 102) // committer identity does not matter
	mustOK(t, err, "commit")

	in := claimIn(alice, tvAddr00, tvAcct0Pub, tvAcct0Chain, 0, root, salt)
	_, err = v.Claim(in, 110)
	mustErr(t, err, "pre-trip claim by a third party")
	in.Caller = tvAddr00
	in.IsSession = true
	_, err = v.Claim(in, 110)
	mustErr(t, err, "pre-trip claim by a session key")
	in.IsSession = false
	b, err := v.Claim(in, 110)
	mustOK(t, err, "pre-trip owner claim")
	if !b.Bound || b.Final || b.Kind != KindXpub || b.RootHex != root || b.CommitHeight != 102 || b.FinalHeight != 130 {
		t.Fatal("binding view")
	}
	o, _ := v.Outflow(thiefReq)
	if o.Status != StatusVoid {
		t.Fatal("claim must void pending outflows")
	}
	av := v.Account(tvAddr00, 110)
	if av.Balance != 1000 || len(av.Pending) != 0 {
		t.Fatal("voided funds must return")
	}
	_, err = v.Settle(thiefReq, 200)
	mustErr(t, err, "settle a voided outflow")
	_, err = v.Request(tvAddr00, false, bob, 1, 111)
	mustErr(t, err, "bound account cannot Request")
	if v.Totals().Bound != 1 || v.Totals().Rescues != 1 {
		t.Fatal("counters")
	}
	if !v.Account(tvAddr00, 130).Binding.Final {
		t.Fatal("final after D2")
	}
	mustInv(t, v)
}

func TestClaimNeedsAgedCommit(t *testing.T) {
	v := newV(t)
	root, salt := fill32(0xa1), fill32(0x51)
	in := claimIn(tvAddr00, tvAddr00, tvAcct0Pub, tvAcct0Chain, 0, root, salt)
	_, err := v.Claim(in, 110)
	mustErr(t, err, "no commit")
	h := commitHex(tvAddr00, root, salt, tvAcct0Pub, tvAcct0Chain)
	v.Commit(bob, h, 110)
	_, err = v.Claim(in, 110)
	mustErr(t, err, "same-height commit")
	_, err = v.Claim(in, 114)
	mustErr(t, err, "commit N-1 old")
	// a commit for a different salt does not match
	in2 := in
	in2.SaltHex = fill32(0x52)
	_, err = v.Claim(in2, 200)
	mustErr(t, err, "salt mismatch")
	// malformed inputs: errors, never panics
	bads := []ClaimInput{in, in, in, in, in, in}
	bads[0].PubHex = "02"
	bads[1].ChainHex = "xyz"
	bads[2].RootHex = ""
	bads[3].SaltHex = fill32(1) + "00"
	bads[4].Index = 0x80000000
	bads[5].Addr = address("g1notanaddress")
	for _, b := range bads {
		_, err = v.Claim(b, 200)
		mustErr(t, err, "malformed claim")
	}
	if v.Totals().Bound != 0 {
		t.Fatal("nothing should be bound")
	}
}

func TestClaimWrongXpubRejected(t *testing.T) {
	v := newV(t)
	mustOK(t, v.Deposit(tvAddr00, 10, 100), "deposit")
	root, salt := fill32(0xb2), fill32(0x62)
	// attacker's own xpub, honestly committed, cannot claim the owner's address
	v.Commit(tvAtkAddr, commitHex(tvAddr00, root, salt, tvAtkAcct0Pub, tvAtkAcct0Chain), 100)
	v.Trip(100) // post-trip: anyone may try
	_, err := v.Claim(claimIn(tvAtkAddr, tvAddr00, tvAtkAcct0Pub, tvAtkAcct0Chain, 0, root, salt), 106)
	mustErr(t, err, "foreign xpub")
	// owner's xpub of account 1 does not derive an account-0 address
	v.Commit(tvAtkAddr, commitHex(tvAddr00, root, salt, tvAcct1Pub, tvAcct1Chain), 100)
	_, err = v.Claim(claimIn(tvAtkAddr, tvAddr00, tvAcct1Pub, tvAcct1Chain, 0, root, salt), 106)
	mustErr(t, err, "wrong account xpub")
	// right xpub, wrong index
	v.Commit(tvAtkAddr, commitHex(tvAddr00, root, salt, tvAcct0Pub, tvAcct0Chain), 100)
	_, err = v.Claim(claimIn(tvAtkAddr, tvAddr00, tvAcct0Pub, tvAcct0Chain, 1, root, salt), 106)
	mustErr(t, err, "wrong index")
	if v.Account(tvAddr00, 106).Binding.Bound {
		t.Fatal("must stay unbound")
	}
	mustInv(t, v)
}

func TestClaimPostTripAnyone(t *testing.T) {
	v := newV(t)
	mustOK(t, v.Deposit(tvAddr01, 77, 100), "deposit")
	v.Trip(100)
	root, salt := fill32(0xc3), fill32(0x73)
	v.Commit(bob, commitHex(tvAddr01, root, salt, tvAcct0Pub, tvAcct0Chain), 100)
	b, err := v.Claim(claimIn(bob, tvAddr01, tvAcct0Pub, tvAcct0Chain, 1, root, salt), 105)
	mustOK(t, err, "post-trip claim by anyone (idx 1)")
	if b.Claimer != bob || b.Index != 1 {
		t.Fatal("binding fields")
	}
	mustInv(t, v)
}

// ---------------------------------------------------------------- ordering

func TestEarliestCommitWinsAndTies(t *testing.T) {
	v := newV(t)
	v.Trip(100)
	rootA, saltA := fill32(0xaa), fill32(0x0a) // committed first
	rootB, saltB := fill32(0xbb), fill32(0x0b) // committed later
	rootC, saltC := fill32(0xcc), fill32(0x0c) // ties with B
	v.Commit(alice, commitHex(tvAddr00, rootA, saltA, tvAcct0Pub, tvAcct0Chain), 100)
	v.Commit(bob, commitHex(tvAddr00, rootB, saltB, tvAcct0Pub, tvAcct0Chain), 101)
	v.Commit(bob, commitHex(tvAddr00, rootC, saltC, tvAcct0Pub, tvAcct0Chain), 101)

	// B reveals first (the later commit) and binds provisionally.
	_, err := v.Claim(claimIn(bob, tvAddr00, tvAcct0Pub, tvAcct0Chain, 0, rootB, saltB), 110)
	mustOK(t, err, "B binds")
	// C has the same commit height as B: ties keep the existing.
	_, err = v.Claim(claimIn(bob, tvAddr00, tvAcct0Pub, tvAcct0Chain, 0, rootC, saltC), 111)
	mustErr(t, err, "tie must keep existing")
	// same root again is refused
	_, err = v.Claim(claimIn(bob, tvAddr00, tvAcct0Pub, tvAcct0Chain, 0, rootB, saltB), 111)
	mustErr(t, err, "same root")
	// A has a strictly earlier commit: overrides inside D2, regardless of reveal order.
	b, err := v.Claim(claimIn(alice, tvAddr00, tvAcct0Pub, tvAcct0Chain, 0, rootA, saltA), 112)
	mustOK(t, err, "A overrides")
	if b.RootHex != rootA || b.Overrides != 1 || b.BindHeight != 112 {
		t.Fatal("override binding")
	}
	// B cannot come back.
	_, err = v.Claim(claimIn(bob, tvAddr00, tvAcct0Pub, tvAcct0Chain, 0, rootB, saltB), 113)
	mustErr(t, err, "later commit cannot override")
	rs := v.RecentRescues(10)
	if len(rs) != 2 || rs[0].RootHex != rootA || rs[0].ReplacedRoot != rootB {
		t.Fatal("rescue log")
	}
	if v.Totals().Bound != 1 {
		t.Fatal("bound count must not double count overrides")
	}
	mustInv(t, v)
}

func TestFailedRevealReplayIsOverridden(t *testing.T) {
	// Judge H4: the owner's reveal fails (e.g. out of gas) but its data is now
	// public. A third party commits AFTER that and replays with its own root.
	// The owner's retry (commit strictly earlier) overrides within D2, and the
	// attacker cannot spend while the binding is provisional.
	v := newV(t)
	mustOK(t, v.Deposit(tvAddr00, 500, 100), "deposit")
	v.Trip(100)
	ownerRoot, ownerSalt := fill32(0x01), fill32(0x02)
	atk := newSigner("attacker-lamport")
	atkSalt := fill32(0x03)
	v.Commit(tvAddr00, commitHex(tvAddr00, ownerRoot, ownerSalt, tvAcct0Pub, tvAcct0Chain), 100)
	// ... owner's Escalate at 106 fails on chain, k/c now public ...
	v.Commit(tvAtkAddr, commitHex(tvAddr00, atk.RootHex(), atkSalt, tvAcct0Pub, tvAcct0Chain), 107)
	_, err := v.Escalate(escIn(tvAtkAddr, tvAddr00, tvKCoin, tvCCoin, 0, 0, atk.RootHex(), atkSalt), 112)
	mustOK(t, err, "attacker replays the leaked ancestor proof")
	// attacker tries to spend immediately: provisional
	msg := LamportMessage(tvChainID, testInstance, tvAddr00, tvAtkAddr, 500, 0)
	_, err = v.SpendLamport(SpendInput{Addr: tvAddr00, To: tvAtkAddr, Amount: 500, Leaf: 0, Proof: atk.Sign(msg, 0)}, tvChainID, 113)
	mustErr(t, err, "provisional binding cannot spend")
	// owner retries with the earlier commit
	b, err := v.Escalate(escIn(tvAddr00, tvAddr00, tvKCoin, tvCCoin, 0, 0, ownerRoot, ownerSalt), 114)
	mustOK(t, err, "owner overrides with earlier commit")
	if b.RootHex != ownerRoot {
		t.Fatal("owner root")
	}
	// after D2 the attacker's signature is for the wrong root
	_, err = v.SpendLamport(SpendInput{Addr: tvAddr00, To: tvAtkAddr, Amount: 500, Leaf: 0, Proof: atk.Sign(msg, 0)}, tvChainID, 200)
	mustErr(t, err, "attacker spend under replaced root")
	if v.Account(tvAddr00, 200).Balance != 500 {
		t.Fatal("funds must be intact")
	}
	mustInv(t, v)
}

func TestEscalationBeatsXpub(t *testing.T) {
	v := newV(t)
	mustOK(t, v.Deposit(tvAddr00, 1000, 100), "deposit")
	// pre-trip: the thief holds the curve key AND the leaked xpub, commits first.
	thiefRoot, thiefSalt := fill32(0x11), fill32(0x12)
	ownerRoot, ownerSalt := fill32(0x21), fill32(0x22)
	v.Commit(tvAddr00, commitHex(tvAddr00, thiefRoot, thiefSalt, tvAcct0Pub, tvAcct0Chain), 100)
	v.Commit(alice, commitHex(tvAddr00, ownerRoot, ownerSalt, tvAcct0Pub, tvAcct0Chain), 103)
	_, err := v.Claim(claimIn(tvAddr00, tvAddr00, tvAcct0Pub, tvAcct0Chain, 0, thiefRoot, thiefSalt), 106)
	mustOK(t, err, "thief xpub claim")
	// owner: later commit, but an ancestor proof. No caller restriction.
	b, err := v.Escalate(escIn(alice, tvAddr00, tvKCoin, tvCCoin, 0, 0, ownerRoot, ownerSalt), 110)
	mustOK(t, err, "escalation")
	if b.Kind != KindAncestor || b.RootHex != ownerRoot || b.Overrides != 1 {
		t.Fatal("escalated binding")
	}
	// an xpub claim can never replace an ancestor binding, even with an earlier commit
	earlyRoot, earlySalt := fill32(0x31), fill32(0x32)
	v.Commit(tvAddr00, commitHex(tvAddr00, earlyRoot, earlySalt, tvAcct0Pub, tvAcct0Chain), 90)
	_, err = v.Claim(claimIn(tvAddr00, tvAddr00, tvAcct0Pub, tvAcct0Chain, 0, earlyRoot, earlySalt), 111)
	mustErr(t, err, "xpub vs ancestor")
	// same root by ancestor again: refused
	_, err = v.Escalate(escIn(alice, tvAddr00, tvKCoin, tvCCoin, 0, 0, ownerRoot, ownerSalt), 112)
	mustErr(t, err, "same root ancestor")
	mustInv(t, v)
}

func TestAncestorVsAncestorAndWrongSeed(t *testing.T) {
	v := newV(t)
	v.Trip(100)
	r1, s1 := fill32(0x41), fill32(0x42)
	r2, s2 := fill32(0x43), fill32(0x44)
	// attacker seed cannot escalate the owner's address
	atkDigestRoot, atkSalt := fill32(0x45), fill32(0x46)
	v.Commit(tvAtkAddr, hx(CommitHash(tvAddr00, unhex(atkDigestRoot), unhex(atkSalt), XpubDigest(unhex(tvAtkAcct0Pub), unhex(tvAtkAcct0Chain)))), 100)
	_, err := v.Escalate(escIn(tvAtkAddr, tvAddr00, tvAtkKCoin, tvAtkCCoin, 0, 0, atkDigestRoot, atkSalt), 106)
	mustErr(t, err, "wrong seed")
	// wrong account / index for the owner's own seed
	v.Commit(bob, commitHex(tvAddr00, r1, s1, tvAcct1Pub, tvAcct1Chain), 100)
	_, err = v.Escalate(escIn(bob, tvAddr00, tvKCoin, tvCCoin, 1, 0, r1, s1), 106)
	mustErr(t, err, "wrong account")
	// malformed: k = 0, hardened index, short c
	_, err = v.Escalate(escIn(bob, tvAddr00, fill32(0), tvCCoin, 0, 0, r1, s1), 106)
	mustErr(t, err, "k = 0")
	_, err = v.Escalate(escIn(bob, tvAddr00, tvKCoin, tvCCoin, 0, 0x80000000, r1, s1), 106)
	mustErr(t, err, "hardened index")
	_, err = v.Escalate(escIn(bob, tvAddr00, tvKCoin, tvCCoin[:10], 0, 0, r1, s1), 106)
	mustErr(t, err, "short c")
	// two ancestor reveals: strictly earlier commit wins
	v.Commit(bob, commitHex(tvAddr00, r2, s2, tvAcct0Pub, tvAcct0Chain), 101)   // later
	v.Commit(alice, commitHex(tvAddr00, r1, s1, tvAcct0Pub, tvAcct0Chain), 100) // earlier
	_, err = v.Escalate(escIn(bob, tvAddr00, tvKCoin, tvCCoin, 0, 0, r2, s2), 107)
	mustOK(t, err, "first ancestor binding")
	_, err = v.Escalate(escIn(alice, tvAddr00, tvKCoin, tvCCoin, 0, 0, r1, s1), 108)
	mustOK(t, err, "earlier-committed ancestor overrides")
	_, err = v.Escalate(escIn(bob, tvAddr00, tvKCoin, tvCCoin, 0, 0, r2, s2), 109)
	mustErr(t, err, "later ancestor cannot come back")
	mustInv(t, v)
}

func TestD2Finality(t *testing.T) {
	v := newV(t)
	v.Trip(100)
	r1, s1 := fill32(0x51), fill32(0x52)
	r0, s0 := fill32(0x53), fill32(0x54)
	v.Commit(bob, commitHex(tvAddr00, r0, s0, tvAcct0Pub, tvAcct0Chain), 99) // earlier, revealed too late
	v.Commit(bob, commitHex(tvAddr00, r1, s1, tvAcct0Pub, tvAcct0Chain), 100)
	_, err := v.Claim(claimIn(bob, tvAddr00, tvAcct0Pub, tvAcct0Chain, 0, r1, s1), 105)
	mustOK(t, err, "bind")
	// at bindHeight + D2 the binding is final: even an earlier commit or an ancestor proof is refused
	_, err = v.Claim(claimIn(bob, tvAddr00, tvAcct0Pub, tvAcct0Chain, 0, r0, s0), 125)
	mustErr(t, err, "xpub after final")
	_, err = v.Escalate(escIn(bob, tvAddr00, tvKCoin, tvCCoin, 0, 0, r0, s0), 125)
	mustErr(t, err, "ancestor after final")
	if !strings.Contains(err.Error(), "final") {
		t.Fatal("final message: " + err.Error())
	}
	b := v.Account(tvAddr00, 125).Binding
	if !b.Final || b.RootHex != r1 {
		t.Fatal("final binding")
	}
}

// ---------------------------------------------------------------- lamport spends (real lamport package)

func bindFinal(t *testing.T, v *Vault, s *lsigner, addr address, idx uint32, commitH int64) int64 {
	salt := fill32(0x99)
	v.Commit(bob, commitHex(addr, s.RootHex(), salt, tvAcct0Pub, tvAcct0Chain), commitH)
	_, err := v.Escalate(escIn(bob, addr, tvKCoin, tvCCoin, 0, idx, s.RootHex(), salt), commitH+5)
	mustOK(t, err, "bind for spend")
	return commitH + 5 + v.cfg.D2
}

func TestSpendLamport(t *testing.T) {
	v := newV(t)
	mustOK(t, v.Deposit(tvAddr00, 1000, 100), "deposit")
	s := newSigner("owner-lamport")
	// unbound account cannot spend
	msg := LamportMessage(tvChainID, testInstance, tvAddr00, bob, 300, 0)
	_, err := v.SpendLamport(SpendInput{Addr: tvAddr00, To: bob, Amount: 300, Leaf: 0, Proof: s.Sign(msg, 0)}, tvChainID, 101)
	mustErr(t, err, "unbound")
	final := bindFinal(t, v, s, tvAddr00, 0, 101)
	_, err = v.SpendLamport(SpendInput{Addr: tvAddr00, To: bob, Amount: 300, Leaf: 0, Proof: s.Sign(msg, 0)}, tvChainID, final-1)
	mustErr(t, err, "provisional")
	p, err := v.SpendLamport(SpendInput{Addr: tvAddr00, To: bob, Amount: 300, Leaf: 0, Proof: s.Sign(msg, 0)}, tvChainID, final)
	mustOK(t, err, "spend leaf 0")
	if !p.Pay || p.To != bob || p.Amount != 300 {
		t.Fatal("payout")
	}
	// leaf reuse refused (even with a fresh, valid signature for a different message)
	msg2 := LamportMessage(tvChainID, testInstance, tvAddr00, bob, 100, 0)
	_, err = v.SpendLamport(SpendInput{Addr: tvAddr00, To: bob, Amount: 100, Leaf: 0, Proof: s.Sign(msg2, 0)}, tvChainID, final)
	mustErr(t, err, "leaf reuse")
	// signature over a different amount / destination / chain / instance
	sig1 := s.Sign(LamportMessage(tvChainID, testInstance, tvAddr00, bob, 100, 1), 1)
	_, err = v.SpendLamport(SpendInput{Addr: tvAddr00, To: bob, Amount: 101, Leaf: 1, Proof: sig1}, tvChainID, final)
	mustErr(t, err, "amount not covered")
	_, err = v.SpendLamport(SpendInput{Addr: tvAddr00, To: alice, Amount: 100, Leaf: 1, Proof: sig1}, tvChainID, final)
	mustErr(t, err, "destination not covered")
	_, err = v.SpendLamport(SpendInput{Addr: tvAddr00, To: bob, Amount: 100, Leaf: 1, Proof: sig1}, "other-chain", final)
	mustErr(t, err, "chain not covered")
	_, err = v.SpendLamport(SpendInput{Addr: tvAddr00, To: bob, Amount: 100, Leaf: 2, Proof: sig1}, tvChainID, final)
	mustErr(t, err, "wrong leaf position")
	// a different key set (wrong root)
	other := newSigner("someone-else")
	_, err = v.SpendLamport(SpendInput{Addr: tvAddr00, To: bob, Amount: 100, Leaf: 1, Proof: other.Sign(LamportMessage(tvChainID, testInstance, tvAddr00, bob, 100, 1), 1)}, tvChainID, final)
	mustErr(t, err, "wrong root")
	// failed attempts did not burn leaf 1
	p, err = v.SpendLamport(SpendInput{Addr: tvAddr00, To: bob, Amount: 100, Leaf: 1, Proof: sig1}, tvChainID, final)
	mustOK(t, err, "spend leaf 1")
	// insufficient balance (600 left)
	sig2 := s.Sign(LamportMessage(tvChainID, testInstance, tvAddr00, bob, 601, 2), 2)
	_, err = v.SpendLamport(SpendInput{Addr: tvAddr00, To: bob, Amount: 601, Leaf: 2, Proof: sig2}, tvChainID, final)
	mustErr(t, err, "insufficient")
	// malformed proof and leaf range
	bad := sig2
	bad.SigHex = bad.SigHex[:100]
	_, err = v.SpendLamport(SpendInput{Addr: tvAddr00, To: bob, Amount: 1, Leaf: 2, Proof: bad}, tvChainID, final)
	mustErr(t, err, "short sig")
	_, err = v.SpendLamport(SpendInput{Addr: tvAddr00, To: bob, Amount: 1, Leaf: 64, Proof: sig2}, tvChainID, final)
	mustErr(t, err, "leaf 64")
	_, err = v.SpendLamport(SpendInput{Addr: tvAddr00, To: bob, Amount: 1, Leaf: -1, Proof: sig2}, tvChainID, final)
	mustErr(t, err, "leaf -1")
	av := v.Account(tvAddr00, final)
	if av.Balance != 600 || av.Spent != 400 || av.LeavesUsed != 2 || av.LeafMask != 3 {
		t.Fatal("account after spends")
	}
	tot := v.Totals()
	if tot.PaidOut != 400 || tot.Liabilities != 600 {
		t.Fatal("totals after spends")
	}
	mustInv(t, v)
}

// ---------------------------------------------------------------- publish / attempt (real ECDSA)

func TestPublish(t *testing.T) {
	v := newV(t)
	mustErr(t, v.Publish(tvAddr01, tvPub00, tvPriv00), "pub does not derive addr")
	mustErr(t, v.Publish(tvAddr00, tvPub00, "abc"), "short priv")
	mustErr(t, v.Publish(tvAddr00, "02"+fill32(0), tvPriv00), "not a curve point")
	mustOK(t, v.Publish(tvAddr00, tvPub00, tvPriv00), "publish")
	mustErr(t, v.Publish(tvAddr00, tvPub00, tvPriv00), "republish")
	av := v.Account(tvAddr00, 1)
	if !av.Published || av.PrivHex != tvPriv00 || av.PubHex != tvPub00 {
		t.Fatal("published view")
	}
	if len(v.PublishedAccounts()) != 1 || v.Totals().Published != 1 {
		t.Fatal("published list")
	}
}

func TestAttemptNeverPanicsNeverPays(t *testing.T) {
	v := newV(t)
	mustOK(t, v.Deposit(tvAddr00, 5000000, 100), "deposit")
	before := v.Totals()
	// not yet published
	r := v.Attempt(alice, tvAddr00, tvAtkAddr, 1000000, 1, tvSigValid1, tvChainID, 101)
	if r.Verdict != VerdictNotPublished {
		t.Fatal("unpublished: " + r.Verdict)
	}
	mustOK(t, v.Publish(tvAddr00, tvPub00, tvPriv00), "publish")
	cases := []struct {
		sig, want string
		amount    int64
	}{
		{"zz", VerdictMalformed, 1000000},
		{"", VerdictMalformed, 1000000},
		{tvSigValid1[:126], VerdictMalformed, 1000000},
		{tvSigValid1 + "00", VerdictMalformed, 1000000},
		{fill32(0) + fill32(0), VerdictBadSig, 1000000}, // r = s = 0
		{tvSigWrongKey, VerdictBadSig, 1000000},         // attacker's own key
		{tvSigValid1, VerdictBadSig, 999999},            // valid sig, different amount
		{tvSigValid1, VerdictValidRefused, 1000000},     // THE published key: refused anyway
	}
	for _, c := range cases {
		r = v.Attempt(tvAtkAddr, tvAddr00, tvAtkAddr, c.amount, 1, c.sig, tvChainID, 102)
		if r.Verdict != c.want {
			t.Fatal("attempt verdict: got " + r.Verdict + " want " + c.want)
		}
	}
	// garbage target address: recorded, no panic
	r = v.Attempt(bob, address("not-an-address"), tvAtkAddr, -5, -1, "", tvChainID, 103)
	if r.Verdict != VerdictNotPublished {
		t.Fatal("garbage target")
	}
	after := v.Totals()
	if after.Liabilities != before.Liabilities || after.PaidOut != 0 || after.Outflows != 0 {
		t.Fatal("Attempt must never move or reserve funds")
	}
	if after.Thieves != 10 {
		t.Fatal("thief count")
	}
	av := v.Account(tvAddr00, 103)
	if av.Attempts != 8 || av.Refused != 1 || av.Balance != 5000000 {
		t.Fatal("account attempt counters")
	}
	recent := v.RecentThieves(3)
	if len(recent) != 3 || recent[0].Seq != 10 || recent[1].Verdict != VerdictValidRefused {
		t.Fatal("hall of thieves order")
	}
	mustInv(t, v)
}

// ---------------------------------------------------------------- views / invariants

func TestViewsAreCopies(t *testing.T) {
	v := newV(t)
	mustOK(t, v.Deposit(alice, 10, 100), "deposit")
	v.Request(alice, false, bob, 3, 100)
	av := v.Account(alice, 100)
	av.Pending[0].Amount = 999999
	av.Pending[0].Status = StatusSettled
	av.Balance = 0
	again := v.Account(alice, 100)
	if again.Pending[0].Amount != 3 || again.Pending[0].Status != StatusPending || again.Balance != 7 {
		t.Fatal("view mutation leaked into state")
	}
	c := v.Config()
	c.W = 1
	if v.Config().W != 30 {
		t.Fatal("config copy leaked")
	}
	if v.Account(bob, 100).Exists {
		t.Fatal("unknown account must not exist")
	}
	mustInv(t, v)
}

// Deterministic pseudo-random walk over deposit/request/settle/trip; checks
// conservation and the pending cap after every step.
func TestInvariantRandomWalk(t *testing.T) {
	v := newV(t)
	users := []address{alice, bob, tvAddr01, tvAddr10}
	seed := uint64(0x9e3779b97f4a7c15)
	rnd := func(n int) int {
		seed ^= seed << 13
		seed ^= seed >> 7
		seed ^= seed << 17
		return int(seed % uint64(n))
	}
	now := int64(100)
	var paid int64
	for step := 0; step < 400; step++ {
		u := users[rnd(len(users))]
		switch rnd(5) {
		case 0, 1:
			v.Deposit(u, int64(1+rnd(1000)), now)
		case 2:
			v.Request(u, rnd(10) == 0, users[rnd(len(users))], int64(1+rnd(600)), now)
		case 3:
			p, err := v.Settle(uint64(1+rnd(int(v.nextOut)+1)), now)
			if err == nil && p.Pay {
				paid += p.Amount
			}
		case 4:
			now += int64(rnd(15))
		}
		if step == 300 {
			v.Trip(now)
		}
		mustInv(t, v)
	}
	if v.Totals().PaidOut != paid {
		t.Fatal("paid mismatch")
	}
}

func TestEscalateAsFirstClaimPreTrip(t *testing.T) {
	// Pre-trip, the ancestor proof needs no particular caller: it is the deed.
	// (The xpub path needs caller == addr; see TestClaimPreTripTwoFactorAndVoid.)
	v := newV(t)
	mustOK(t, v.Deposit(tvAddr00, 10, 100), "deposit")
	id, _ := v.Request(tvAddr00, false, tvAtkAddr, 10, 100)
	r, s := fill32(0x81), fill32(0x82)
	v.Commit(bob, commitHex(tvAddr00, r, s, tvAcct0Pub, tvAcct0Chain), 101)
	b, err := v.Escalate(escIn(bob, tvAddr00, tvKCoin, tvCCoin, 0, 0, r, s), 106)
	mustOK(t, err, "pre-trip escalate by a third party")
	if b.Kind != KindAncestor || b.Overrides != 0 {
		t.Fatal("binding")
	}
	o, _ := v.Outflow(id)
	if o.Status != StatusVoid {
		t.Fatal("pending must be void")
	}
	mustInv(t, v)
}

func TestRenderSmoke(t *testing.T) {
	v := newV(t)
	mustOK(t, v.Deposit(alice, 1500000, 100), "deposit")
	v.Request(alice, false, bob, 500000, 100)
	ctx := RenderCtx{RealmPath: "gno.land/r/x/vault", Network: "LOCAL/TEST (dev)", ChainID: "dev", Height: 101, Bank: 1500000, TripSource: "test"}
	home := v.Render("", ctx)
	for _, want := range []string{"1.5 GNOT", "Fully backed | yes", "(/r/x/vault:outflow/1)", "not tripped"} {
		if !strings.Contains(home, want) {
			t.Fatal("home missing " + want)
		}
	}
	ctx.Bank = 1
	if !strings.Contains(v.Render("", ctx), "Fully backed | NO") || !strings.Contains(v.Render("ai", ctx), "\"backed\":false") {
		t.Fatal("must show under-backing honestly")
	}
	if !strings.Contains(v.Render("ai/account/"+string(alice), ctx), "\"pending_sum\":500000") {
		t.Fatal("account json")
	}
	if js("a\"b\\c\n\x01") != "\"a\\\"b\\\\c\\n\\u0001\"" {
		t.Fatal("json escaping: " + js("a\"b\\c\n\x01"))
	}
}
