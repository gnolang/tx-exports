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
//
// This stays single-participant deliberately: gno's local TestBanker mock
// makes banker.NewBanker(BankerTypeOriginSend, cur).GetCoin(...) return the
// realm's whole cumulative balance regardless of BankerType (see
// gnovm/tests/stdlibs/chain/runtime/testing_runtime.go — TestBanker.GetCoin
// ignores the bt argument entirely), where real chain scopes it to exactly
// what THIS message's -send attached. With a second local participant,
// every join after the first would see the pool's growing total rather
// than their own bond, so a locally-run multi-join test would not be
// testing what it claims to. The multi-party slash-split math itself is
// verified in TestCloseRoundSlashesNoShow below by seeding state directly
// instead of driving it through two JoinRound calls, and the full thing
// — two real wallets, two real -send transactions — gets verified for
// real against Onyx testnet before this ships.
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
// package as pool.gno, so this is a white-box test — to get bonds
// recorded exactly as two isolated -send envelopes would produce on real
// chain (see the mock limitation explained above), then runs the real
// CloseRound against that state: alice revealed, bob didn't, so alice
// must get her own bond back plus all of bob's forfeited bond.
func TestCloseRoundSlashesNoShow(cur realm, t *testing.T) {
	const target = 3003
	realmAddr := cur.Address()

	round := roundFor(target)
	round.commits[string(alice)] = [32]byte{0xA}
	round.commits[string(bob)] = [32]byte{0xB}
	round.bonds[string(alice)] = BondAmount
	round.bonds[string(bob)] = BondAmount
	round.reveals[string(alice)] = []byte("secret-a")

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
