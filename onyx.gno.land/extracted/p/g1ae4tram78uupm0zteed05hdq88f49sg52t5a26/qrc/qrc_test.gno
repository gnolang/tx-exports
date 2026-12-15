package qrc

import (
	"strings"
	"testing"
)

const (
	alice = address("g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh")
	bob   = address("g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu")
)

func sealIn(caller, addr address, pub, chain string, idx uint32, sha, kec, salt string) SealInput {
	return SealInput{Caller: caller, Addr: addr, PubHex: pub, ChainHex: chain, Index: idx, RootShaHex: sha, RootKecHex: kec, SaltHex: salt}
}

func escIn(caller, addr address, k, c string, acct, idx uint32, sha, kec, salt string) EscalateInput {
	return EscalateInput{Caller: caller, Addr: addr, KHex: k, CHex: c, Account: acct, Index: idx, RootShaHex: sha, RootKecHex: kec, SaltHex: salt}
}

func TestChainParams(t *testing.T) {
	for _, id := range []string{"onyx-1", "dev"} {
		if p := ChainParams(id); p.W != 30 || p.D2 != 20 || !IsTestnet(id) {
			t.Fatal("testnet params for " + id)
		}
	}
	// mainnet and ANY unknown id get the long windows: the safe failure mode
	for _, id := range []string{"gnoland-1", "gnoland1", "gnoland-2", "", "some-new-chain"} {
		if p := ChainParams(id); p.W != 1200 || p.D2 != 1200 || IsTestnet(id) {
			t.Fatal("mainnet params for " + id)
		}
	}
}

func TestConfigValidation(t *testing.T) {
	for _, c := range []Config{{Instance: "x", N: 0, D2: 5}, {Instance: "x", N: 5, D2: 0}, {Instance: "", N: 5, D2: 5}} {
		if _, err := New(c); err == nil {
			t.Fatal("bad config accepted")
		}
	}
}

func TestCommitRules(t *testing.T) {
	r := newR(t)
	_, _, err := r.Commit(alice, "zz", 100)
	mustErr(t, err, "bad hex")
	_, _, err = r.Commit(alice, fill32(1)[:62], 100)
	mustErr(t, err, "short hash")
	c, created, err := r.Commit(alice, fill32(7), 100)
	mustOK(t, err, "commit")
	if !created || c.Height != 100 || c.Committer != alice {
		t.Fatal("commit record")
	}
	c, created, err = r.Commit(bob, "0x"+strings.ToUpper(fill32(7)), 105)
	mustOK(t, err, "recommit")
	if created || c.Height != 100 || c.Committer != alice {
		t.Fatal("earliest commit must be kept")
	}
	if !r.GetCommit(fill32(7)).Found || r.GetCommit(fill32(8)).Found {
		t.Fatal("GetCommit")
	}
}

// A thief who holds only the leaked private key of the address cannot seal:
// it has no xpub of the seed (a wrong xpub, a relayer, a session key all fail).
func TestThiefWithKeyOnlyCannotSeal(t *testing.T) {
	r := newR(t)
	sha, kec, salt := fill32(0x66), fill32(0x67), fill32(0x68)
	// the thief tries the only xpub it can have: its OWN seed's, honestly committed
	r.Commit(tvAddr00, commitHex(tvAddr00, sha, kec, salt, tvAtkAcct0Pub, tvAtkAcct0Chain), 100)
	_, err := r.Seal(sealIn(tvAddr00, tvAddr00, tvAtkAcct0Pub, tvAtkAcct0Chain, 0, sha, kec, salt), 110)
	mustErr(t, err, "key-only thief with a foreign xpub")
	if !strings.Contains(err.Error(), "xpub proof failed") {
		t.Fatal("must fail on the proof: " + err.Error())
	}
	// guessing public data does not help either: the key's own pubkey/chain are not an xpub
	r.Commit(tvAddr00, commitHex(tvAddr00, sha, kec, salt, tvPub00, fill32(0)), 100)
	_, err = r.Seal(sealIn(tvAddr00, tvAddr00, tvPub00, fill32(0), 0, sha, kec, salt), 110)
	mustErr(t, err, "key-only thief with the leaf pubkey as xpub")
	// no commit, too recent commit
	_, err = r.Seal(sealIn(tvAddr00, tvAddr00, tvAcct0Pub, tvAcct0Chain, 0, sha, kec, salt), 110)
	mustErr(t, err, "no commit")
	if r.IsBound(tvAddr00) || r.Totals().Sealed != 0 {
		t.Fatal("nothing may be sealed")
	}
}

// An xpub-only attacker (no key) cannot seal: the account itself must send it.
func TestXpubOnlyAttackerAndSessionRefused(t *testing.T) {
	r := newR(t)
	sha, kec, salt := fill32(0x61), fill32(0x62), fill32(0x63)
	r.Commit(bob, commitHex(tvAddr00, sha, kec, salt, tvAcct0Pub, tvAcct0Chain), 100)
	in := sealIn(bob, tvAddr00, tvAcct0Pub, tvAcct0Chain, 0, sha, kec, salt)
	_, err := r.Seal(in, 110)
	mustErr(t, err, "xpub-only third party")
	in.Caller, in.IsSession = tvAddr00, true
	_, err = r.Seal(in, 110)
	mustErr(t, err, "session key")
	in.IsSession = false
	b, err := r.Seal(in, 110)
	mustOK(t, err, "owner seal (key + xpub)")
	if !b.Bound || b.Final || b.Kind != KindXpub || b.RootShaHex != sha || b.RootKecHex != kec || b.FinalHeight != 130 || b.CommitHeight != 100 {
		t.Fatal("binding view")
	}
	if r.IsSealed(tvAddr00, 129) || !r.IsSealed(tvAddr00, 130) || !r.IsBound(tvAddr00) {
		t.Fatal("IsSealed boundary")
	}
}

func TestMalformedAndWrongProofs(t *testing.T) {
	r := newR(t)
	sha, kec, salt := fill32(0xa1), fill32(0xa2), fill32(0x51)
	good := sealIn(tvAddr00, tvAddr00, tvAcct0Pub, tvAcct0Chain, 0, sha, kec, salt)
	r.Commit(bob, commitHex(tvAddr00, sha, kec, salt, tvAcct0Pub, tvAcct0Chain), 100)
	_, err := r.Seal(good, 104)
	mustErr(t, err, "commit N-1 old")
	in2 := good
	in2.SaltHex = fill32(0x52)
	_, err = r.Seal(in2, 200)
	mustErr(t, err, "salt mismatch")
	bads := []SealInput{good, good, good, good, good, good, good}
	bads[0].PubHex = "02"
	bads[1].ChainHex = "xyz"
	bads[2].RootShaHex = ""
	bads[3].SaltHex = fill32(1) + "00"
	bads[4].Index = 0x80000000
	bads[5].Addr = address("g1notanaddress")
	bads[6].RootKecHex = "00"
	for _, b := range bads {
		_, err = r.Seal(b, 200)
		mustErr(t, err, "malformed seal")
	}
	// wrong index / wrong account xpub
	r.Commit(bob, commitHex(tvAddr00, sha, kec, salt, tvAcct1Pub, tvAcct1Chain), 100)
	_, err = r.Seal(sealIn(tvAddr00, tvAddr00, tvAcct1Pub, tvAcct1Chain, 0, sha, kec, salt), 200)
	mustErr(t, err, "wrong account xpub")
	_, err = r.Seal(sealIn(tvAddr00, tvAddr00, tvAcct0Pub, tvAcct0Chain, 1, sha, kec, salt), 200)
	mustErr(t, err, "wrong index")
	if r.Totals().Sealed != 0 {
		t.Fatal("nothing should be sealed")
	}
}

// Earliest commit wins: a later commit cannot override, ties keep the existing.
func TestLaterXpubCommitLosesToEarlier(t *testing.T) {
	r := newR(t)
	aSha, aKec, aSalt := fill32(0xaa), fill32(0xab), fill32(0x0a) // committed first
	bSha, bKec, bSalt := fill32(0xbb), fill32(0xbc), fill32(0x0b) // later
	cSha, cKec, cSalt := fill32(0xcc), fill32(0xcd), fill32(0x0c) // ties with B
	r.Commit(alice, commitHex(tvAddr00, aSha, aKec, aSalt, tvAcct0Pub, tvAcct0Chain), 100)
	r.Commit(bob, commitHex(tvAddr00, bSha, bKec, bSalt, tvAcct0Pub, tvAcct0Chain), 101)
	r.Commit(bob, commitHex(tvAddr00, cSha, cKec, cSalt, tvAcct0Pub, tvAcct0Chain), 101)
	_, err := r.Seal(sealIn(tvAddr00, tvAddr00, tvAcct0Pub, tvAcct0Chain, 0, bSha, bKec, bSalt), 110)
	mustOK(t, err, "B seals first (later commit)")
	_, err = r.Seal(sealIn(tvAddr00, tvAddr00, tvAcct0Pub, tvAcct0Chain, 0, cSha, cKec, cSalt), 111)
	mustErr(t, err, "tie keeps existing")
	_, err = r.Seal(sealIn(tvAddr00, tvAddr00, tvAcct0Pub, tvAcct0Chain, 0, bSha, bKec, bSalt), 111)
	mustErr(t, err, "same roots")
	// the EARLIER commit still overrides inside D2, whatever the reveal order
	b, err := r.Seal(sealIn(tvAddr00, tvAddr00, tvAcct0Pub, tvAcct0Chain, 0, aSha, aKec, aSalt), 112)
	mustOK(t, err, "A overrides")
	if b.RootShaHex != aSha || b.Overrides != 1 || b.BindHeight != 112 {
		t.Fatal("override binding")
	}
	// B cannot come back with its later commit
	_, err = r.Seal(sealIn(tvAddr00, tvAddr00, tvAcct0Pub, tvAcct0Chain, 0, bSha, bKec, bSalt), 113)
	mustErr(t, err, "later commit cannot override")
	if !strings.Contains(err.Error(), "Escalate") {
		t.Fatal("error must point at Escalate and its warning: " + err.Error())
	}
	rs := r.Rescues(0, 10)
	if len(rs) != 2 || rs[0].RootShaHex != aSha || rs[0].ReplacedRoot != bSha {
		t.Fatal("rescue log")
	}
	if r.Totals().Sealed != 1 || r.Totals().Rescues != 2 {
		t.Fatal("counters: overrides must not double count")
	}
}

// An ancestor proof overrides an xpub seal inside D2, but not after finality.
func TestEscalateOverridesXpubWithinD2NotAfter(t *testing.T) {
	r := newR(t)
	thSha, thKec, thSalt := fill32(0x11), fill32(0x12), fill32(0x13)
	owSha, owKec, owSalt := fill32(0x21), fill32(0x22), fill32(0x23)
	r.Commit(tvAddr00, commitHex(tvAddr00, thSha, thKec, thSalt, tvAcct0Pub, tvAcct0Chain), 100) // earlier
	r.Commit(alice, commitHex(tvAddr00, owSha, owKec, owSalt, tvAcct0Pub, tvAcct0Chain), 103)
	_, err := r.Seal(sealIn(tvAddr00, tvAddr00, tvAcct0Pub, tvAcct0Chain, 0, thSha, thKec, thSalt), 106)
	mustOK(t, err, "hostile xpub seal (key + xpub)")
	// inside D2 (bind 106, final 126): the later-committed ancestor proof wins
	b, err := r.Escalate(escIn(alice, tvAddr00, tvKCoin, tvCCoin, 0, 0, owSha, owKec, owSalt), 125)
	mustOK(t, err, "escalate at D2-1")
	if b.Kind != KindAncestor || b.RootShaHex != owSha || b.Overrides != 1 || b.FinalHeight != 145 {
		t.Fatal("escalated binding")
	}
	// xpub can never replace an ancestor binding, even with an earlier commit
	r.Commit(tvAddr00, commitHex(tvAddr00, thSha, thKec, fill32(0x14), tvAcct0Pub, tvAcct0Chain), 90)
	_, err = r.Seal(sealIn(tvAddr00, tvAddr00, tvAcct0Pub, tvAcct0Chain, 0, thSha, thKec, fill32(0x14)), 126)
	mustErr(t, err, "xpub vs ancestor")
	_, err = r.Escalate(escIn(alice, tvAddr00, tvKCoin, tvCCoin, 0, 0, owSha, owKec, owSalt), 127)
	mustErr(t, err, "same roots again")

	// a different account: the xpub seal becomes FINAL, then escalation is refused
	r2 := newR(t)
	r2.Commit(tvAddr01, commitHex(tvAddr01, thSha, thKec, thSalt, tvAcct0Pub, tvAcct0Chain), 100)
	r2.Commit(alice, commitHex(tvAddr01, owSha, owKec, owSalt, tvAcct0Pub, tvAcct0Chain), 103)
	_, err = r2.Seal(sealIn(tvAddr01, tvAddr01, tvAcct0Pub, tvAcct0Chain, 1, thSha, thKec, thSalt), 106)
	mustOK(t, err, "hostile seal")
	_, err = r2.Escalate(escIn(alice, tvAddr01, tvKCoin, tvCCoin, 0, 1, owSha, owKec, owSalt), 126) // 106 + D2
	mustErr(t, err, "escalate at finality")
	if !strings.Contains(err.Error(), "final") {
		t.Fatal("final message: " + err.Error())
	}
	if v := r2.Binding(tvAddr01, 126); !v.Final || v.RootShaHex != thSha {
		t.Fatal("hostile seal stays final")
	}
}

func TestAncestorRules(t *testing.T) {
	r := newR(t)
	r1s, r1k, s1 := fill32(0x41), fill32(0x42), fill32(0x43)
	r2s, r2k, s2 := fill32(0x44), fill32(0x45), fill32(0x46)
	// the attacker's seed cannot escalate the owner's address
	r.Commit(tvAtkAddr, commitHex(tvAddr00, r1s, r1k, s1, tvAtkAcct0Pub, tvAtkAcct0Chain), 100)
	_, err := r.Escalate(escIn(tvAtkAddr, tvAddr00, tvAtkKCoin, tvAtkCCoin, 0, 0, r1s, r1k, s1), 106)
	mustErr(t, err, "wrong seed")
	r.Commit(bob, commitHex(tvAddr00, r1s, r1k, s1, tvAcct1Pub, tvAcct1Chain), 100)
	_, err = r.Escalate(escIn(bob, tvAddr00, tvKCoin, tvCCoin, 1, 0, r1s, r1k, s1), 106)
	mustErr(t, err, "wrong account")
	_, err = r.Escalate(escIn(bob, tvAddr00, fill32(0), tvCCoin, 0, 0, r1s, r1k, s1), 106)
	mustErr(t, err, "k = 0")
	_, err = r.Escalate(escIn(bob, tvAddr00, tvKCoin, tvCCoin, 0, 0x80000000, r1s, r1k, s1), 106)
	mustErr(t, err, "hardened index")
	_, err = r.Escalate(escIn(bob, tvAddr00, tvKCoin, tvCCoin[:10], 0, 0, r1s, r1k, s1), 106)
	mustErr(t, err, "short c")
	// two ancestor reveals: the strictly earlier commit wins
	r.Commit(bob, commitHex(tvAddr00, r2s, r2k, s2, tvAcct0Pub, tvAcct0Chain), 101)
	r.Commit(alice, commitHex(tvAddr00, r1s, r1k, s1, tvAcct0Pub, tvAcct0Chain), 100)
	_, err = r.Escalate(escIn(bob, tvAddr00, tvKCoin, tvCCoin, 0, 0, r2s, r2k, s2), 107)
	mustOK(t, err, "first ancestor seal (no caller restriction)")
	_, err = r.Escalate(escIn(alice, tvAddr00, tvKCoin, tvCCoin, 0, 0, r1s, r1k, s1), 108)
	mustOK(t, err, "earlier-committed ancestor overrides")
	_, err = r.Escalate(escIn(bob, tvAddr00, tvKCoin, tvCCoin, 0, 0, r2s, r2k, s2), 109)
	mustErr(t, err, "later ancestor cannot come back")
}

func msgFor(consumer string, addr address, leaf int, payload string) string {
	return AuthMessage(tvChainID, testInstance, consumer, addr, leaf, payload)
}

func sealFinal(t *testing.T, r *Registry, s *lsigner, addr address) int64 {
	salt := fill32(0x99)
	r.Commit(bob, commitHex(addr, s.Sha(), s.Kec(), salt, tvAcct0Pub, tvAcct0Chain), 101)
	b, err := r.Escalate(escIn(bob, addr, tvKCoin, tvCCoin, 0, 0, s.Sha(), s.Kec(), salt), 106)
	mustOK(t, err, "seal for authorize")
	return b.FinalHeight
}

func TestAuthorizeReplayAndTamper(t *testing.T) {
	r := newR(t)
	s := newSigner("owner-lamport")
	const consumer = "gno.land/r/test/jar"
	msg := msgFor(consumer, tvAddr00, 0, "withdraw:x:5")
	pf := s.Sign(msg, 0)
	err := r.Authorize(tvAddr00, 0, []byte(msg), pf, 1000)
	mustErr(t, err, "unsealed account")
	final := sealFinal(t, r, s, tvAddr00)
	mustErr(t, r.Authorize(tvAddr00, 0, []byte(msg), pf, final-1), "provisional seal")
	mustOK(t, r.Authorize(tvAddr00, 0, []byte(msg), pf, final), "authorize leaf 0")
	if !r.LeafUsed(tvAddr00, 0) || r.LeafUsed(tvAddr00, 1) || r.Totals().LeavesUsed != 1 {
		t.Fatal("leaf accounting")
	}
	err = r.Authorize(tvAddr00, 0, []byte(msg), pf, final)
	mustErr(t, err, "replay")
	if !strings.Contains(err.Error(), "already used") {
		t.Fatal("replay message: " + err.Error())
	}
	// a fresh valid signature on the burned leaf is still refused
	msg2 := msgFor(consumer, tvAddr00, 0, "withdraw:y:6")
	mustErr(t, r.Authorize(tvAddr00, 0, []byte(msg2), s.Sign(msg2, 0), final), "leaf reuse, other payload")
	// tampering: payload, consumer, chain, leaf position, other key set
	pf1 := s.Sign(msgFor(consumer, tvAddr00, 1, "p"), 1)
	mustErr(t, r.Authorize(tvAddr00, 1, []byte(msgFor(consumer, tvAddr00, 1, "q")), pf1, final), "payload")
	mustErr(t, r.Authorize(tvAddr00, 1, []byte(msgFor("gno.land/r/test/evil", tvAddr00, 1, "p")), pf1, final), "consumer")
	mustErr(t, r.Authorize(tvAddr00, 1, []byte(AuthMessage("other", testInstance, consumer, tvAddr00, 1, "p")), pf1, final), "chain")
	mustErr(t, r.Authorize(tvAddr00, 2, []byte(msgFor(consumer, tvAddr00, 2, "p")), pf1, final), "leaf position")
	other := newSigner("someone-else")
	mustErr(t, r.Authorize(tvAddr00, 1, []byte(msgFor(consumer, tvAddr00, 1, "p")), other.Sign(msgFor(consumer, tvAddr00, 1, "p"), 1), final), "wrong roots")
	bad := pf1
	bad.SigHex = bad.SigHex[:100]
	mustErr(t, r.Authorize(tvAddr00, 1, []byte(msgFor(consumer, tvAddr00, 1, "p")), bad, final), "short sig")
	mustErr(t, r.Authorize(tvAddr00, 64, []byte("x"), pf1, final), "leaf 64")
	mustErr(t, r.Authorize(tvAddr00, -1, []byte("x"), pf1, final), "leaf -1")
	// failed attempts did not burn leaf 1
	mustOK(t, r.Authorize(tvAddr00, 1, []byte(msgFor(consumer, tvAddr00, 1, "p")), pf1, final), "leaf 1 still usable")
}

func TestPagingViews(t *testing.T) {
	r := newR(t)
	s := newSigner("x")
	sealFinal(t, r, s, tvAddr00)
	if len(r.Sealed(0, 10)) != 1 || len(r.Sealed(1, 10)) != 0 || len(r.Rescues(0, 1)) != 1 || len(r.Rescues(1, 1)) != 0 {
		t.Fatal("paging")
	}
	if r.Binding(alice, 1).Bound || r.IsSealed(alice, 1) {
		t.Fatal("unknown account")
	}
}

// Cross-language vector: the same hash is asserted by tools/rescue (TestCommitHashVector).
func TestCommitHashMatchesGoTool(t *testing.T) {
	h := hx(CommitHash(tvAddr00, unhex(strings.Repeat("aa", 32)), unhex(strings.Repeat("bb", 32)), unhex(strings.Repeat("cc", 32)),
		XpubDigest(unhex(tvAcct0Pub), unhex(tvAcct0Chain))))
	if h != "ed5d1f67cbe24573d653d2c7368f49ef1d224164b87b15e81a960dcac60eb26e" {
		t.Fatal("commit hash differs from tools/rescue: " + h)
	}
	if AuthMessage("onyx-1", "r/q", "r/c", alice, 3, "p") != "coalqrc:authorize:v1:onyx-1:r/q:r/c:"+string(alice)+":3:p" {
		t.Fatal("auth message format")
	}
}
