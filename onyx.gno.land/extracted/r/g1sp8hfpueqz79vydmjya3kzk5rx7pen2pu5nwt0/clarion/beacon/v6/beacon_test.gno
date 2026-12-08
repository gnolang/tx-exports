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
	carol = address("g1carol000000000000000000000000000000c0")
	dave  = address("g1dave0000000000000000000000000000000d0")
)

func bal(a address) int64 {
	return banker.NewReadonlyBanker().GetCoin(a, "ugnot")
}

func commitOf(name string) [32]byte {
	return pbeacon.Combine([]byte("secret-"+name), []byte("salt-"+name))
}

// join simulates one real user transaction: coins arrive at the realm with
// the message, then the user calls Join. realmAddr must be captured before
// any SetRealm call (SetRealm sticks for the rest of the test frame).
func join(cur realm, realmAddr, who address, id uint64, amount int64, name string) {
	syncBalance(realmAddr)
	testing.IssueCoins(realmAddr, chain.Coins{chain.NewCoin("ugnot", amount)})
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", amount)})
	testing.SetOriginSpend(nil)
	testing.SetRealm(testing.NewUserRealm(who))
	Join(cross(cur), id, commitOf(name))
}

func reveal(cur realm, who address, id uint64, name string) {
	testing.SetRealm(testing.NewUserRealm(who))
	Reveal(cross(cur), id, []byte("secret-"+name), []byte("salt-"+name))
}

func openRequest(cur realm, stake int64, minRev int) (uint64, int64, int64) {
	return Request(cross(cur), stake, minRev)
}

// Happy path: two honest joiners, result matches the published formula,
// VerifyReceipt and Recheck agree, everyone gets their bond back, and the
// realm holds nothing in escrow afterwards.
func TestHonestRoundPublishesVerifiableResult(cur realm, t *testing.T) {
	realmAddr := cur.Address()
	id, cd, rd := openRequest(cur, 0, 2)
	bond := RequiredBond(id)

	a0, b0 := bal(alice), bal(bob)
	join(cur, realmAddr, alice, id, bond, "a1")
	join(cur, realmAddr, bob, id, bond, "b1")
	if Status(id) != StatusCommit {
		t.Fatal("expected commit phase")
	}

	testing.SetHeight(cd + 1)
	reveal(cur, bob, id, "b1")
	reveal(cur, alice, id, "a1")

	testing.SetHeight(rd + 1)
	Fulfill(cross(cur), id)

	want := pbeacon.Combine([]byte(domain(id)), []byte("secret-a1"), []byte("secret-b1"))
	got, ok := GetRandomness(id)
	if !ok || got != want {
		t.Fatal("result must be Combine(domain, secrets in address order)")
	}
	if !VerifyReceipt(id, want) {
		t.Fatal("VerifyReceipt should accept the real result")
	}
	var forged [32]byte
	forged[0] = 1
	if VerifyReceipt(id, forged) {
		t.Fatal("VerifyReceipt must reject a forged result")
	}

	testing.SetRealm(testing.NewUserRealm(carol))
	Recheck(cross(cur), id)
	if rec, _ := GetRequest(id); !contains(rec, "|1") {
		t.Fatalf("recheck count not recorded: %s", rec)
	}

	if bal(alice)-a0 != bond || bal(bob)-b0 != bond {
		t.Fatal("honest revealers must get their bonds back")
	}
	if escrowed != burned {
		t.Fatalf("escrow should hold only burned coins, got %d", escrowed-burned)
	}
}

// The attack v4 allowed: wait for everyone else's reveal, then join with a
// chosen secret. v5 closes joins before reveals open.
func TestLateJoinAfterRevealsOpenIsRejected(cur realm, t *testing.T) {
	realmAddr := cur.Address()
	id, cd, _ := openRequest(cur, 0, 2)
	bond := RequiredBond(id)
	join(cur, realmAddr, alice, id, bond, "a2")

	testing.SetHeight(cd + 1)
	syncBalance(realmAddr)
	testing.IssueCoins(realmAddr, chain.Coins{chain.NewCoin("ugnot", bond)})
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", bond)})
	testing.SetOriginSpend(nil)
	testing.SetRealm(testing.NewUserRealm(dave))
	urequire.AbortsContains(t, cur, "commit phase is over", func() {
		Join(cross(cur), id, commitOf("d2"))
	})
	// The coins dave attached never entered escrow; return them to the
	// mock's view so later tests' deposit math stays exact.
	escrowedFixup(cur, realmAddr, bond)
	cleanup(cur, id)
}

// Reveals are refused during the commit phase (so no secret leaks while
// people can still join) and after the reveal window closes.
func TestRevealWindowIsEnforced(cur realm, t *testing.T) {
	realmAddr := cur.Address()
	id, cd, rd := openRequest(cur, 0, 2)
	join(cur, realmAddr, alice, id, RequiredBond(id), "a3")

	testing.SetRealm(testing.NewUserRealm(alice))
	urequire.AbortsContains(t, cur, "has not started", func() {
		Reveal(cross(cur), id, []byte("secret-a3"), []byte("salt-a3"))
	})
	testing.SetHeight(rd + 1)
	testing.SetRealm(testing.NewUserRealm(alice))
	urequire.AbortsContains(t, cur, "reveal phase is over", func() {
		Reveal(cross(cur), id, []byte("secret-a3"), []byte("salt-a3"))
	})
	_ = cd
	cleanup(cur, id)
}

func TestFulfillBeforeRevealsCloseIsRejected(cur realm, t *testing.T) {
	id, cd, _ := openRequest(cur, 0, 2)
	testing.SetHeight(cd + 1)
	urequire.AbortsContains(t, cur, "not over yet", func() {
		Fulfill(cross(cur), id)
	})
	cleanup(cur, id)
}

// The guarantee: a bond equal to the stake is refused; stake+1 is the
// minimum, so withholding always costs more than the stake.
func TestBondMustExceedStakeAtRisk(cur realm, t *testing.T) {
	realmAddr := cur.Address()
	const stake = 5_000_000
	id, _, _ := openRequest(cur, stake, 2)
	if RequiredBond(id) != stake+1 {
		t.Fatalf("required bond = %d, want %d", RequiredBond(id), stake+1)
	}

	syncBalance(realmAddr)
	testing.IssueCoins(realmAddr, chain.Coins{chain.NewCoin("ugnot", stake)})
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", stake)})
	testing.SetOriginSpend(nil)
	testing.SetRealm(testing.NewUserRealm(alice))
	urequire.AbortsContains(t, cur, "bond too small", func() {
		Join(cross(cur), id, commitOf("a4"))
	})
	// this abort happened after takeDeposit ran, so undo its escrow too
	escrowed -= stake
	escrowedFixup(cur, realmAddr, stake)

	join(cur, realmAddr, alice, id, stake+1, "a4")
	cost, atStake := SecurityMargin(id)
	if !(cost > atStake) || atStake != stake {
		t.Fatalf("security margin broken: cost %d, stake %d", cost, atStake)
	}
	cleanup(cur, id)
}

// A withholder's whole bond is burned, and the result is still published
// from the honest reveals. Revealers get exactly their own bond back.
func TestWithholderBondIsBurned(cur realm, t *testing.T) {
	realmAddr := cur.Address()
	id, cd, rd := openRequest(cur, 0, 2)
	bond := RequiredBond(id)
	a0, b0, c0 := bal(alice), bal(bob), bal(carol)
	burned0 := Burned()
	join(cur, realmAddr, alice, id, bond, "a5")
	join(cur, realmAddr, bob, id, bond, "b5")
	join(cur, realmAddr, carol, id, bond, "c5")

	testing.SetHeight(cd + 1)
	reveal(cur, alice, id, "a5")
	reveal(cur, bob, id, "b5")
	// carol withholds

	testing.SetHeight(rd + 1)
	Fulfill(cross(cur), id)
	if Status(id) != StatusFulfilled {
		t.Fatal("two honest reveals meet minRevealers=2, result should publish")
	}
	if bal(alice)-a0 != bond || bal(bob)-b0 != bond {
		t.Fatal("revealers get their own bond back, nothing more")
	}
	if bal(carol) != c0 {
		t.Fatal("withholder must get nothing back")
	}
	if Burned()-burned0 != bond {
		t.Fatalf("the withheld bond must be burned, burned grew by %d", Burned()-burned0)
	}
	if escrowed != burned {
		t.Fatal("escrow should hold only burned coins")
	}
}

// The v5 gap, found in review: an attacker running two of the three joiners
// withholds one of them. In v5 the forfeit was split among the revealers,
// so the attacker's other wallet collected half of it back. In v6 the
// attacker loses the full bond, which is more than the stake at risk.
func TestSybilWithholderStillLosesFullBond(cur realm, t *testing.T) {
	realmAddr := cur.Address()
	const stake = 3_000_000
	id, cd, rd := openRequest(cur, stake, 2)
	bond := RequiredBond(id)
	// bob and carol are the same attacker
	attacker0 := bal(bob) + bal(carol)
	join(cur, realmAddr, alice, id, bond, "a12")
	join(cur, realmAddr, bob, id, bond, "b12")
	join(cur, realmAddr, carol, id, bond, "c12")

	testing.SetHeight(cd + 1)
	reveal(cur, alice, id, "a12")
	reveal(cur, bob, id, "b12")
	// carol, the attacker's second wallet, withholds after seeing the reveals

	testing.SetHeight(rd + 1)
	Fulfill(cross(cur), id)
	// The test harness issues join coins to the realm without debiting the
	// joiner, so count what the attacker put in by hand: two bonds.
	received := (bal(bob) + bal(carol)) - attacker0
	loss := 2*bond - received
	if loss != bond {
		t.Fatalf("attacker should lose exactly one full bond, lost %d", loss)
	}
	if !(loss > stake) {
		t.Fatal("withholding must cost more than the stake at risk")
	}
	cost, _ := SecurityMargin(id)
	if cost != loss {
		t.Fatalf("SecurityMargin must report the real cost: says %d, real %d", cost, loss)
	}
}

// Not enough reveals: no result, never weak randomness. Honest revealers
// get their bond back; withheld bonds are burned.
func TestTooFewRevealersFailsOpenly(cur realm, t *testing.T) {
	realmAddr := cur.Address()
	id, cd, rd := openRequest(cur, 0, 3)
	bond := RequiredBond(id)
	a0 := bal(alice)
	join(cur, realmAddr, alice, id, bond, "a6")
	join(cur, realmAddr, bob, id, bond, "b6")
	testing.SetHeight(cd + 1)
	reveal(cur, alice, id, "a6")
	testing.SetHeight(rd + 1)
	Fulfill(cross(cur), id)

	if Status(id) != StatusFailed {
		t.Fatal("expected failed status")
	}
	if _, ok := GetRandomness(id); ok {
		t.Fatal("a failed request must not return randomness")
	}
	if VerifyReceipt(id, [32]byte{}) {
		t.Fatal("a failed request has no valid receipt")
	}
	if bal(alice)-a0 != bond {
		t.Fatal("the honest revealer gets their own bond back")
	}
	if escrowed != burned {
		t.Fatal("escrow should be empty")
	}
}

// Nobody reveals: the bond is burned and any reward goes back to the
// requester. A requester can't profit from its own request failing.
func TestNobodyRevealsBurnsBondAndRefundsReward(cur realm, t *testing.T) {
	realmAddr := cur.Address()
	id, _, rd := openRequest(cur, 0, 2)
	bond := RequiredBond(id)
	burned0 := Burned()
	join(cur, realmAddr, alice, id, bond, "a7")
	const reward = 700
	syncBalance(realmAddr)
	testing.IssueCoins(realmAddr, chain.Coins{chain.NewCoin("ugnot", reward)})
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", reward)})
	testing.SetOriginSpend(nil)
	testing.SetRealm(testing.NewUserRealm(dave))
	Fund(cross(cur), id)
	// The requester here is this test realm itself; the reward leaves escrow
	// back to it, so escrow drops by exactly the reward.
	e0 := escrowed
	testing.SetHeight(rd + 1)
	Fulfill(cross(cur), id)
	if Status(id) != StatusFailed {
		t.Fatal("expected failed")
	}
	if Burned()-burned0 != bond {
		t.Fatal("the unrevealed bond must be burned")
	}
	if e0-escrowed != reward {
		t.Fatalf("only the reward should be paid out, escrow moved by %d", e0-escrowed)
	}
	if escrowed != burned {
		t.Fatal("escrow should be empty")
	}
}

func TestBadRevealsAndDoubleActionsAreRejected(cur realm, t *testing.T) {
	realmAddr := cur.Address()
	id, cd, _ := openRequest(cur, 0, 2)
	bond := RequiredBond(id)
	join(cur, realmAddr, alice, id, bond, "a8")

	syncBalance(realmAddr)
	testing.IssueCoins(realmAddr, chain.Coins{chain.NewCoin("ugnot", bond)})
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", bond)})
	testing.SetOriginSpend(nil)
	testing.SetRealm(testing.NewUserRealm(alice))
	urequire.AbortsContains(t, cur, "already joined", func() {
		Join(cross(cur), id, commitOf("a8"))
	})
	escrowedFixup(cur, realmAddr, bond)

	testing.SetHeight(cd + 1)
	testing.SetRealm(testing.NewUserRealm(alice))
	urequire.AbortsContains(t, cur, "does not match", func() {
		Reveal(cross(cur), id, []byte("wrong"), []byte("salt-a8"))
	})
	testing.SetRealm(testing.NewUserRealm(bob))
	urequire.AbortsContains(t, cur, "no commit", func() {
		Reveal(cross(cur), id, []byte("secret-a8"), []byte("salt-a8"))
	})
	reveal(cur, alice, id, "a8")
	testing.SetRealm(testing.NewUserRealm(alice))
	urequire.AbortsContains(t, cur, "already revealed", func() {
		Reveal(cross(cur), id, []byte("secret-a8"), []byte("salt-a8"))
	})
	cleanup(cur, id)
}

// Fulfill twice must never pay twice.
func TestFulfillIsIdempotent(cur realm, t *testing.T) {
	realmAddr := cur.Address()
	id, cd, rd := openRequest(cur, 0, 1)
	bond := RequiredBond(id)
	a0 := bal(alice)
	join(cur, realmAddr, alice, id, bond, "a9")
	testing.SetHeight(cd + 1)
	reveal(cur, alice, id, "a9")
	testing.SetHeight(rd + 1)
	Fulfill(cross(cur), id)
	Fulfill(cross(cur), id)
	if bal(alice)-a0 != bond {
		t.Fatal("second Fulfill must not pay again")
	}
}

// Rewards are split among honest revealers, with no ugnot left behind.
func TestRewardSplitsAmongRevealers(cur realm, t *testing.T) {
	realmAddr := cur.Address()
	id, cd, rd := openRequest(cur, 0, 2)
	bond := RequiredBond(id)
	a0, b0 := bal(alice), bal(bob)
	join(cur, realmAddr, alice, id, bond, "a10")
	join(cur, realmAddr, bob, id, bond, "b10")

	const reward = 1001
	syncBalance(realmAddr)
	testing.IssueCoins(realmAddr, chain.Coins{chain.NewCoin("ugnot", reward)})
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", reward)})
	testing.SetOriginSpend(nil)
	testing.SetRealm(testing.NewUserRealm(dave))
	Fund(cross(cur), id)

	testing.SetHeight(cd + 1)
	reveal(cur, alice, id, "a10")
	reveal(cur, bob, id, "b10")
	testing.SetHeight(rd + 1)
	Fulfill(cross(cur), id)

	if bal(alice)-a0 != bond+501 || bal(bob)-b0 != bond+500 {
		t.Fatal("reward must split 501/500 with the remainder to the first address")
	}
	if escrowed != burned {
		t.Fatal("escrow should be empty")
	}
}

// Rule changes wait out the timelock, only the admin can propose, and a
// request already open keeps the rules it started with.
func TestParamChangesAreTimelocked(cur realm, t *testing.T) {
	// init's deployer address is not a user realm in the test harness;
	// pin the admin to a known test user.
	admin = carol
	before, _, _ := openRequest(cur, 0, 2)
	oldBond := RequiredBond(before)

	testing.SetRealm(testing.NewUserRealm(bob))
	urequire.AbortsContains(t, cur, "admin only", func() {
		ProposeParams(cross(cur), 5, 5, 2, 2_000_000)
	})

	// One revealer would pick the result alone, so the floor is 2.
	testing.SetRealm(testing.NewUserRealm(admin))
	urequire.AbortsContains(t, cur, "minRevealers must be between 2", func() {
		ProposeParams(cross(cur), 5, 5, 1, 2_000_000)
	})

	testing.SetRealm(testing.NewUserRealm(admin))
	ProposeParams(cross(cur), 5, 5, 2, 2_000_000)
	testing.SetRealm(testing.NewUserRealm(bob))
	urequire.AbortsContains(t, cur, "timelock", func() {
		ExecuteParams(cross(cur))
	})

	testing.SkipHeights(TimelockBlocks)
	testing.SetRealm(testing.NewUserRealm(bob))
	ExecuteParams(cross(cur))
	if current().MinBond != 2_000_000 {
		t.Fatal("change should apply after the timelock")
	}
	if RequiredBond(before) != oldBond {
		t.Fatal("an open request must keep its original rules")
	}

	// restore defaults for other tests
	testing.SetRealm(testing.NewUserRealm(admin))
	ProposeParams(cross(cur), 5, 5, 2, 1_000_000)
	testing.SkipHeights(TimelockBlocks)
	ExecuteParams(cross(cur))
	cleanup(cur, before)
}

func TestRenderSelfVerifies(cur realm, t *testing.T) {
	realmAddr := cur.Address()
	id, cd, rd := openRequest(cur, 0, 2)
	join(cur, realmAddr, alice, id, RequiredBond(id), "a11")
	join(cur, realmAddr, bob, id, RequiredBond(id), "b11")
	testing.SetHeight(cd + 1)
	reveal(cur, alice, id, "a11")
	reveal(cur, bob, id, "b11")
	testing.SetHeight(rd + 1)
	Fulfill(cross(cur), id)

	page := Render(strconvU(id))
	if !contains(page, "re-verified in the VM") {
		t.Fatal("the request page should show its in-VM verification")
	}
	if !contains(Render(""), "Guaranteed Fairness") {
		t.Fatal("index page should render")
	}
}

// --- helpers ---

// cleanup runs a request to completion so its escrow is released.
func cleanup(cur realm, id uint64) {
	req := mustGet(id)
	if req.done {
		return
	}
	testing.SetHeight(req.RevealDeadline + 1)
	Fulfill(cross(cur), id)
}

// escrowedFixup accounts for coins a test attached to a call that aborted:
// on a real chain the whole transaction reverts and the coins never arrive;
// the test mock keeps them in the realm's balance, so mark them as
// belonging to nobody's request by burning them back out.
func escrowedFixup(cur realm, realmAddr address, amount int64) {
	testing.IssueCoins(realmAddr, chain.Coins{chain.NewCoin("ugnot", -amount)})
}

// syncBalance tops the realm's mock balance up to what it has escrowed.
// The test harness does not carry coin balances across test functions the
// way it carries realm state, and burned coins stay in escrow forever, so
// without this a later test would see escrow that no longer exists in the
// mock bank and every deposit would look too small.
func syncBalance(realmAddr address) {
	if d := escrowed - bal(realmAddr); d > 0 {
		testing.IssueCoins(realmAddr, chain.Coins{chain.NewCoin("ugnot", d)})
	}
}

func contains(s, sub string) bool {
	for i := 0; i+len(sub) <= len(s); i++ {
		if s[i:i+len(sub)] == sub {
			return true
		}
	}
	return false
}

func strconvU(v uint64) string {
	if v == 0 {
		return "0"
	}
	var b []byte
	for v > 0 {
		b = append([]byte{byte('0' + v%10)}, b...)
		v /= 10
	}
	return string(b)
}
