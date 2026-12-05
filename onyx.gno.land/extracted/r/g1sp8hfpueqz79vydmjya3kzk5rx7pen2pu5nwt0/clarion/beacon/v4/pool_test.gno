package beacon

import (
	"chain"
	"chain/banker"
	"testing"

	pbeacon "gno.land/p/g1sp8hfpueqz79vydmjya3kzk5rx7pen2pu5nwt0/clarion/beacon"
	"gno.land/p/nt/urequire/v0"
)

var (
	alice = address("g1alice0000000000000000000000000000000a0")
	bob   = address("g1bob00000000000000000000000000000000b0")
)

func balanceOf(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, "ugnot")
}

// JoinRound panics inside a cross() call, which plain recover() in Gno
// does not catch (confirmed by trying it: a bare defer/recover crashed
// the whole test binary instead of catching the panic) — urequire's
// AbortsContains exists specifically for this, via Gno's revive
// mechanism for a cross-realm "abort".
func TestJoinRoundRejectsSmallBond(cur realm, t *testing.T) {
	testing.IssueCoins(cur.Address(), chain.Coins{chain.NewCoin("ugnot", BondAmount-1)})
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", BondAmount-1)})
	testing.SetRealm(testing.NewUserRealm(alice))

	urequire.AbortsContains(t, cur, "bond too small", func() {
		JoinRound(cross(cur), 1001, [32]byte{1})
	})
}

// TestJoinRevealCloseRoundSingleParticipant drives the real JoinRound and
// RevealRound code paths end to end for one honest participant: join,
// reveal, close, get your own bond back, and a repeat close must not pay
// out twice.
func TestJoinRevealCloseRoundSingleParticipant(cur realm, t *testing.T) {
	const target = 2002
	commit := pbeacon.Combine([]byte("secret-a"), []byte("salt-a"))

	testing.IssueCoins(cur.Address(), chain.Coins{chain.NewCoin("ugnot", BondAmount)})
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", BondAmount)})
	testing.SetRealm(testing.NewUserRealm(alice))
	JoinRound(cross(cur), target, commit)

	joined, revealed, bonded, closed, ok := PoolStatus(target)
	if !ok || joined != 1 || revealed != 0 || bonded != BondAmount || closed {
		t.Fatal("unexpected pool status after joining")
	}

	testing.SetRealm(testing.NewUserRealm(alice))
	RevealRound(cross(cur), target, []byte("secret-a"), []byte("salt-a"))

	testing.SetHeight(target)
	testing.SetRealm(testing.NewUserRealm(alice))
	CloseRound(cross(cur), target)

	_, _, _, closed, ok = PoolStatus(target)
	if !ok || !closed {
		t.Fatal("expected round to be closed")
	}

	got := balanceOf(alice)
	if got != BondAmount {
		t.Fatalf("alice payout = %d, want %d (her own bond, nobody to slash)", got, BondAmount)
	}

	// Calling CloseRound again must be a no-op, not a second payout.
	testing.SetRealm(testing.NewUserRealm(alice))
	CloseRound(cross(cur), target)
	if balanceOf(alice) != got {
		t.Fatal("second CloseRound changed alice's balance")
	}
}

// TestCloseRoundSlashesNoShow seeds a round's state directly — same
// package as pool.gno, so this is a white-box test — then runs the real
// CloseRound against that state: alice revealed, bob didn't, so alice
// must get her own bond back plus all of bob's forfeited bond. (The real
// two-join path that would normally seed this state the honest way is
// covered end to end by TestJoinRoundTwoRealParticipants below; this test
// isolates the payout math on its own.)
func TestCloseRoundSlashesNoShow(cur realm, t *testing.T) {
	const target = 3003
	realmAddr := cur.Address()

	round := roundFor(target)
	round.commits[string(alice)] = [32]byte{0xA}
	round.commits[string(bob)] = [32]byte{0xB}
	round.bonds[string(alice)] = BondAmount
	round.bonds[string(bob)] = BondAmount
	round.reveals[string(alice)] = []byte("secret-a")
	// escrowed (see pool.gno) is realm state, not per-test state — it is
	// not reset between Test functions in the same package, unlike the
	// bank-balance mock. Bypassing JoinRound to seed round.bonds directly
	// means escrowed never saw these two bonds added; CloseRound below
	// will still subtract them, so credit escrowed here to match what
	// two real JoinRound calls would have recorded. Omitting this once
	// drove escrowed negative and corrupted every JoinRound test that
	// ran after this one in the same `gno test` invocation.
	escrowed += 2 * BondAmount

	testing.IssueCoins(realmAddr, chain.Coins{chain.NewCoin("ugnot", 2*BondAmount)})
	testing.SetHeight(target)
	testing.SetRealm(testing.NewUserRealm(alice))
	CloseRound(cross(cur), target)

	got := balanceOf(alice)
	want := int64(2 * BondAmount) // her own bond back + all of bob's forfeited bond
	if got != want {
		t.Fatalf("alice payout = %d, want %d", got, want)
	}

	_, _, _, closed, ok := PoolStatus(target)
	if !ok || !closed {
		t.Fatal("expected round to be closed")
	}

	testing.SetRealm(testing.NewUserRealm(alice))
	CloseRound(cross(cur), target)
	if balanceOf(alice) != got {
		t.Fatal("second CloseRound changed alice's balance")
	}
}

// TestJoinRoundTwoRealParticipants drives two real, separate JoinRound
// calls — not seeded state — and checks each gets credited with only
// their own bond, not the realm's running total.
//
// This is possible locally only because of escrowed (see pool.gno):
// before that fix, both the real chain and gno's local TestBanker mock
// have banker.NewBanker(BankerTypeOriginSend, cur).GetCoin(...) return the
// realm's whole cumulative ugnot balance regardless of BankerType — not
// scoped to the message that is currently running — so bob's JoinRound
// would have seen alice's already-bonded coins as his own delta too.
// That bug shipped past this test suite the first time specifically
// because no test here drove two separate real JoinRound calls against
// the same realm balance; this test exists to make sure that gap stays
// closed.
func TestJoinRoundTwoRealParticipants(cur realm, t *testing.T) {
	const target = 4004
	// Captured before any SetRealm call, same reason as
	// TestCloseRoundSlashesNoShow's realmAddr: SetRealm sticks to the rest
	// of this frame, not just the one crossing call it precedes — calling
	// cur.Address() again after alice's SetRealm(alice) below would
	// resolve to alice's address, not the realm's, and silently mint
	// bob's coins to the wrong account. Caught by running this test, the
	// same way that exact gotcha was caught once before.
	realmAddr := cur.Address()
	aliceCommit := pbeacon.Combine([]byte("secret-a2"), []byte("salt-a2"))
	bobCommit := pbeacon.Combine([]byte("secret-b2"), []byte("salt-b2"))

	testing.IssueCoins(realmAddr, chain.Coins{chain.NewCoin("ugnot", BondAmount)})
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", BondAmount)})
	// SetOriginSend alone round-trips the already-spent tracker unchanged
	// (it reads the current one via GetContext and writes it straight
	// back — see gnovm/tests/stdlibs/testing/context_testing.gno), so
	// without also resetting it here, alice's self-send inside JoinRound
	// would still count against bob's "already spent" below, as if both
	// calls were one message instead of two. On real chain each JoinRound
	// is its own transaction with a fresh tracker; SetOriginSpend(nil)
	// is what makes this test's second call model that correctly.
	testing.SetOriginSpend(nil)
	testing.SetRealm(testing.NewUserRealm(alice))
	JoinRound(cross(cur), target, aliceCommit)

	testing.IssueCoins(realmAddr, chain.Coins{chain.NewCoin("ugnot", BondAmount)})
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", BondAmount)})
	testing.SetOriginSpend(nil)
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinRound(cross(cur), target, bobCommit)

	round := roundFor(target)
	if round.bonds[string(alice)] != BondAmount {
		t.Fatalf("alice's recorded bond = %d, want %d (her own, not the pool's running total)",
			round.bonds[string(alice)], BondAmount)
	}
	if round.bonds[string(bob)] != BondAmount {
		t.Fatalf("bob's recorded bond = %d, want %d (his own, not alice's plus his)",
			round.bonds[string(bob)], BondAmount)
	}

	joined, _, bonded, _, ok2 := PoolStatus(target)
	if !ok2 || joined != 2 || bonded != 2*BondAmount {
		t.Fatalf("pool status after both joins: joined=%d bonded=%d, want joined=2 bonded=%d",
			joined, bonded, 2*BondAmount)
	}

	testing.SetRealm(testing.NewUserRealm(alice))
	RevealRound(cross(cur), target, []byte("secret-a2"), []byte("salt-a2"))
	testing.SetHeight(target)
	testing.SetRealm(testing.NewUserRealm(alice))
	CloseRound(cross(cur), target)

	got2 := balanceOf(alice)
	want2 := int64(2 * BondAmount) // her own bond back + all of bob's forfeited (no-show) bond
	if got2 != want2 {
		t.Fatalf("alice payout = %d, want %d", got2, want2)
	}
}

// TestGetRevealsSortedOrder is new in v4. It reveals bob before alice (the
// opposite of join order and of alphabetical order) specifically to prove
// GetReveals' order comes from sorting addresses (see sortedRevealAddrs),
// not from call order or map iteration — and that poolEntropyFor folds in
// that exact same order, since that agreement is the whole point of
// exposing GetReveals for a client-side verifier to use.
func TestGetRevealsSortedOrder(cur realm, t *testing.T) {
	const target = 5005
	realmAddr := cur.Address()
	aliceCommit := pbeacon.Combine([]byte("secret-a3"), []byte("salt-a3"))
	bobCommit := pbeacon.Combine([]byte("secret-b3"), []byte("salt-b3"))

	testing.IssueCoins(realmAddr, chain.Coins{chain.NewCoin("ugnot", BondAmount)})
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", BondAmount)})
	testing.SetOriginSpend(nil)
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinRound(cross(cur), target, bobCommit)

	testing.IssueCoins(realmAddr, chain.Coins{chain.NewCoin("ugnot", BondAmount)})
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", BondAmount)})
	testing.SetOriginSpend(nil)
	testing.SetRealm(testing.NewUserRealm(alice))
	JoinRound(cross(cur), target, aliceCommit)

	// Reveal bob first, then alice, on purpose.
	testing.SetRealm(testing.NewUserRealm(bob))
	RevealRound(cross(cur), target, []byte("secret-b3"), []byte("salt-b3"))
	testing.SetRealm(testing.NewUserRealm(alice))
	RevealRound(cross(cur), target, []byte("secret-a3"), []byte("salt-a3"))

	record, ok := GetReveals(target)
	if !ok || record == "" {
		t.Fatal("expected a non-empty reveals record")
	}
	// alice sorts before bob ("g1alice..." < "g1bob..."), so her entry
	// must come first regardless of bob having revealed first above.
	wantPrefix := string(alice) + "=" + toHex([]byte("secret-a3")) + ","
	if len(record) < len(wantPrefix) || record[:len(wantPrefix)] != wantPrefix {
		t.Fatalf("GetReveals record %q does not start with alice's entry (sorted-address order)", record)
	}

	want := pbeacon.Combine([]byte("secret-a3"), []byte("secret-b3"))
	got := poolEntropyFor(target)
	if string(want[:]) != string(got) {
		t.Fatal("poolEntropyFor must fold reveals in the same sorted-address order as GetReveals")
	}
}
