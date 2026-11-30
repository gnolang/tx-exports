// Tests for the arisan realm v2 (commit–reveal winner selection +
// stall deadlines). These test the unexported logic helpers directly
// with explicit caller addresses and heights, so no chain state is
// needed. The exported wrappers (thin: caller = origin caller, coins =
// origin send, height = block height) are verified end-to-end on
// testnet (see ../M2-LOG.md).
package arisan

import (
	"testing"

	"chain"
)

var (
	alice = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	bob   = address("g1dvqd8qgvavqayxklzfdmccd2eps263p43pu2c6")
	carol = address("g1rsk9cwv034cw3s6csjeun2jqypj0ztpecqcm3v")
	dave  = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf6")
)

// secrets are the per-member reveal secrets used across the tests.
var secrets = map[address]string{
	alice: "alice-secret-1",
	bob:   "bob-secret-2",
	carol: "carol-secret-3",
	dave:  "dave-secret-4",
}

func mustPanic(t *testing.T, name string, f func()) {
	t.Helper()
	defer func() {
		if r := recover(); r == nil {
			t.Fatalf("%s: expected panic, got none", name)
		}
	}()
	f()
}

// payAll has every member of c contribute for the current round with a
// commitment over their test secret, at consecutive heights from h0.
func payAll(c *Circle, h0 int64) {
	for i, m := range c.Members {
		contribute(c, m, c.Contribution, commitmentFor(m, secrets[m]), h0+int64(i))
	}
}

// revealAll has every member of c reveal their test secret.
func revealAll(c *Circle) {
	for _, m := range c.Members {
		reveal(c, m, secrets[m])
	}
}

// activeCircle builds a full, active 3-member circle whose round 1
// started at height 1000.
func activeCircle() *Circle {
	c := newCircle(alice, "Arisan RT 05", 1000000, 3, 900)
	joinCircle(c, bob, 950)
	joinCircle(c, carol, 1000)
	return c
}

func TestCreateCircle(t *testing.T) {
	nextID = 1
	c := newCircle(alice, "Arisan RT 05", 1000000, 3, 900)
	if c.ID != "ARS-1" {
		t.Fatalf("expected ARS-1, got %s", c.ID)
	}
	if c.Status != "open" || c.Round != 0 {
		t.Fatalf("new circle should be open round 0, got %s round %d", c.Status, c.Round)
	}
	if len(c.Members) != 1 || c.Members[0] != alice {
		t.Fatalf("creator should be sole member")
	}
	if c.Contribution != 1000000 || c.MaxMembers != 3 {
		t.Fatalf("fields mismatch")
	}
}

func TestJoinAndActivate(t *testing.T) {
	c := newCircle(alice, "Arisan RT 05", 1000000, 3, 900)
	joinCircle(c, bob, 950)
	if c.Status != "open" {
		t.Fatalf("2/3 members: should still be open")
	}
	joinCircle(c, carol, 1000)
	if c.Status != "active" || c.Round != 1 {
		t.Fatalf("full circle should be active round 1, got %s round %d", c.Status, c.Round)
	}
	if c.RoundStart != 1000 {
		t.Fatalf("round 1 should start at the activation height 1000, got %d", c.RoundStart)
	}
	mustPanic(t, "join full circle", func() { joinCircle(c, dave, 1001) })
	mustPanic(t, "re-join", func() { joinCircle(c, alice, 1001) })
}

func TestFullLifecycleThreeMembers(t *testing.T) {
	c := activeCircle()

	// 3 rounds, one winner per round, every member wins exactly once.
	seen := map[address]bool{}
	for round := 1; round <= 3; round++ {
		if c.Round != round {
			t.Fatalf("round %d: current round is %d", round, c.Round)
		}
		payAll(c, int64(2000+round*100))
		if !c.allPaid() {
			t.Fatalf("round %d: allPaid should be true", round)
		}
		revealAll(c)
		if !c.allRevealed() {
			t.Fatalf("round %d: allRevealed should be true", round)
		}
		w, pot := settleRound(c, int64(3000+round*100))
		if pot != 3000000 {
			t.Fatalf("round %d: pot should be 3000000, got %d", round, pot)
		}
		if seen[w] {
			t.Fatalf("round %d: %s won twice", round, string(w))
		}
		seen[w] = true
		if !c.hasWon(w) {
			t.Fatalf("round %d: winner not recorded", round)
		}
	}
	if len(seen) != 3 {
		t.Fatalf("expected 3 distinct winners, got %d", len(seen))
	}
	if c.Status != "complete" {
		t.Fatalf("after 3 rounds circle should be complete, got %s", c.Status)
	}
}

func TestContributeRejections(t *testing.T) {
	c := activeCircle()

	mustPanic(t, "non-member contribute", func() {
		contribute(c, dave, 1000000, commitmentFor(dave, secrets[dave]), 1001)
	})
	mustPanic(t, "wrong amount", func() {
		contribute(c, alice, 999999, commitmentFor(alice, secrets[alice]), 1001)
	})
	mustPanic(t, "zero amount", func() {
		contribute(c, alice, 0, commitmentFor(alice, secrets[alice]), 1001)
	})
	mustPanic(t, "short commitment", func() {
		contribute(c, alice, 1000000, "abcd", 1001)
	})
	mustPanic(t, "non-hex commitment", func() {
		contribute(c, alice, 1000000, "zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz", 1001)
	})
	contribute(c, alice, 1000000, commitmentFor(alice, secrets[alice]), 1001)
	mustPanic(t, "double contribute", func() {
		contribute(c, alice, 1000000, commitmentFor(alice, secrets[alice]), 1002)
	})
	mustPanic(t, "reveal before fully paid", func() { reveal(c, alice, secrets[alice]) })
	mustPanic(t, "settle too early (unpaid)", func() { settleRound(c, 1002) })

	// Finish the round's payments, then exercise the reveal gates.
	contribute(c, bob, 1000000, commitmentFor(bob, secrets[bob]), 1002)
	contribute(c, carol, 1000000, commitmentFor(carol, secrets[carol]), 1003)
	mustPanic(t, "settle before reveals", func() { settleRound(c, 1004) })
	mustPanic(t, "reveal wrong secret", func() { reveal(c, alice, "not-my-secret") })
	mustPanic(t, "reveal by non-member", func() { reveal(c, dave, secrets[dave]) })
	reveal(c, alice, secrets[alice])
	mustPanic(t, "double reveal", func() { reveal(c, alice, secrets[alice]) })
}

// TestWinnerIgnoresSettleHeight is the H1 steering test: two circles
// with identical id, members and secrets must produce the identical
// winner no matter what height SettleRound is called at. Under the v1
// height-hash this failed by construction (the settler picked the
// height, hence the winner).
func TestWinnerIgnoresSettleHeight(t *testing.T) {
	build := func() *Circle {
		c := newCircle(alice, "A", 1000000, 3, 900)
		c.ID = "ARS-1" // force identical seed material
		joinCircle(c, bob, 950)
		joinCircle(c, carol, 1000)
		payAll(c, 2000)
		revealAll(c)
		return c
	}
	w1, _ := settleRound(build(), 5000)
	w2, _ := settleRound(build(), 987654)
	if w1 != w2 {
		t.Fatalf("settle height steered the winner: %s at 5000 vs %s at 987654", w1, w2)
	}
	// Winner is always an eligible member.
	c := build()
	found := false
	for _, m := range c.eligibleWinners() {
		if m == w1 {
			found = true
		}
	}
	if !found {
		t.Fatalf("winner is not an eligible member")
	}
	_ = c
}

// TestWinnerDependsOnSecrets checks the seed actually comes from the
// revealed secrets: across many different secret sets (same members,
// same round), the winner must vary — a seed ignoring the secrets would
// crown the same member every time.
func TestWinnerDependsOnSecrets(t *testing.T) {
	winners := map[address]bool{}
	for i := 0; i < 40; i++ {
		sfx := string(rune('a'+i%26)) + string(rune('a'+i/26))
		s := map[address]string{
			alice: "s1-" + sfx,
			bob:   "s2-" + sfx,
			carol: "s3-" + sfx,
		}
		c := newCircle(alice, "A", 1000000, 3, 900)
		c.ID = "ARS-1"
		joinCircle(c, bob, 950)
		joinCircle(c, carol, 1000)
		for _, m := range c.Members {
			contribute(c, m, c.Contribution, commitmentFor(m, s[m]), 2000)
		}
		for _, m := range c.Members {
			reveal(c, m, s[m])
		}
		w, _ := settleRound(c, 5000)
		winners[w] = true
	}
	if len(winners) < 2 {
		t.Fatalf("winner never varied across 40 secret sets: seed ignores the secrets")
	}
}

// TestCommitmentBinding: a commitment made for one member cannot be
// revealed by another, and copying someone else's commitment verbatim
// leaves the copier unable to reveal (they do not know the secret, and
// the commitment is bound to the victim's address anyway).
func TestCommitmentBinding(t *testing.T) {
	c := activeCircle()
	stolen := commitmentFor(alice, secrets[alice])
	contribute(c, alice, 1000000, stolen, 1001)
	contribute(c, bob, 1000000, stolen, 1002) // bob copies alice's commitment
	contribute(c, carol, 1000000, commitmentFor(carol, secrets[carol]), 1003)
	mustPanic(t, "copier cannot reveal with victim's secret", func() {
		reveal(c, bob, secrets[alice])
	})
	reveal(c, alice, secrets[alice])
	reveal(c, carol, secrets[carol])
	mustPanic(t, "settle blocked by unrevealed copier", func() { settleRound(c, 1004) })
}

func TestEligibleShrinks(t *testing.T) {
	c := activeCircle()
	if len(c.eligibleWinners()) != 3 {
		t.Fatalf("expected 3 eligible, got %d", len(c.eligibleWinners()))
	}
	payAll(c, 2000)
	revealAll(c)
	settleRound(c, 2100)
	if len(c.eligibleWinners()) != 2 {
		t.Fatalf("after 1 win expected 2 eligible, got %d", len(c.eligibleWinners()))
	}
}

// TestExpireContributePhaseStall is the H2 test for the contribute
// phase: one member never pays; after the deadline the round expires —
// the staller is kicked, the payers are refunded, the round restarts —
// and the two remaining members can still finish the circle, each
// winning exactly once.
func TestExpireContributePhaseStall(t *testing.T) {
	c := activeCircle() // round 1 starts at height 1000
	contribute(c, alice, 1000000, commitmentFor(alice, secrets[alice]), 1001)
	contribute(c, bob, 1000000, commitmentFor(bob, secrets[bob]), 1002)
	// carol never contributes.

	mustPanic(t, "expire before deadline", func() { expireRound(c, 1600) })
	kicked, refunds, forfeited := expireRound(c, 1601)
	if forfeited != 0 {
		t.Fatalf("contribute-phase expiry forfeits nothing (staller paid nothing), got %d", forfeited)
	}
	if len(kicked) != 1 || kicked[0] != carol {
		t.Fatalf("expected carol kicked, got %v", kicked)
	}
	if len(refunds) != 2 {
		t.Fatalf("expected 2 refunds, got %d", len(refunds))
	}
	for _, r := range refunds {
		if r.Amount != 1000000 || r.To == carol {
			t.Fatalf("bad refund: %s gets %d", r.To, r.Amount)
		}
	}
	if len(c.Members) != 2 || c.Status != "active" || c.Round != 1 {
		t.Fatalf("after expiry: members=%d status=%s round=%d", len(c.Members), c.Status, c.Round)
	}
	if len(c.Paid[1]) != 0 || c.FullyPaidAt != 0 {
		t.Fatalf("stalled round state not cleared")
	}
	if c.RoundStart != 1601 {
		t.Fatalf("restarted round should start at the expiry height, got %d", c.RoundStart)
	}

	// The remaining two members complete the circle: 2 rounds, each wins once.
	seen := map[address]bool{}
	for round := 1; round <= 2; round++ {
		payAll(c, int64(2000+round*100))
		revealAll(c)
		w, _ := settleRound(c, int64(3000+round*100))
		seen[w] = true
	}
	if len(seen) != 2 || c.Status != "complete" {
		t.Fatalf("remaining members should each win once and complete; seen=%d status=%s", len(seen), c.Status)
	}
}

// TestExpireRevealPhaseStall is the H2 test for the reveal phase:
// everyone pays, one member withholds their reveal past the deadline —
// they are kicked and FORFEIT their contribution into the restarted
// round's pot (pricing the outcome-veto), the honest revealers are
// refunded, and the restarted round pays out contributions + forfeit.
func TestExpireRevealPhaseStall(t *testing.T) {
	c := activeCircle()
	payAll(c, 2000) // FullyPaidAt = 2002 (carol's contribution height)
	if c.FullyPaidAt != 2002 {
		t.Fatalf("FullyPaidAt should be 2002, got %d", c.FullyPaidAt)
	}
	reveal(c, alice, secrets[alice])
	reveal(c, bob, secrets[bob])
	// carol withholds her reveal.

	mustPanic(t, "expire before reveal deadline", func() { expireRound(c, 2602) })
	kicked, refunds, forfeited := expireRound(c, 2603)
	if len(kicked) != 1 || kicked[0] != carol {
		t.Fatalf("expected carol kicked, got %v", kicked)
	}
	if len(refunds) != 2 {
		t.Fatalf("only the 2 honest revealers are refunded, got %d", len(refunds))
	}
	for _, r := range refunds {
		if r.To == carol || r.Amount != 1000000 {
			t.Fatalf("bad refund: %s gets %d", r.To, r.Amount)
		}
	}
	if forfeited != 1000000 || c.Bonus != 1000000 {
		t.Fatalf("carol's contribution should be forfeited into the bonus: forfeited=%d bonus=%d", forfeited, c.Bonus)
	}
	if len(c.Members) != 2 || c.Status != "active" || len(c.Paid[1]) != 0 || len(c.Reveals[1]) != 0 {
		t.Fatalf("after reveal expiry: members=%d status=%s paid=%d reveals=%d",
			len(c.Members), c.Status, len(c.Paid[1]), len(c.Reveals[1]))
	}
	// The restarted round is fully playable, and its pot carries the
	// forfeit: 2 contributions + 1000000 bonus = 3000000, paid once —
	// the following round (if any) would have no bonus left.
	payAll(c, 3000)
	revealAll(c)
	w, pot := settleRound(c, 3100)
	if w != alice && w != bob {
		t.Fatalf("winner %s is not a remaining member", w)
	}
	if pot != 3000000 {
		t.Fatalf("restarted pot should be 2000000 contributions + 1000000 forfeit = 3000000, got %d", pot)
	}
	if c.Bonus != 0 {
		t.Fatalf("bonus must be consumed by the settle, got %d", c.Bonus)
	}
}

// TestForfeitPaidOutOnCancellation: a carried bonus must never be
// trapped. If a later stall cancels the circle, the bonus is paid out
// to the final round's refund recipients on top of their refunds.
func TestForfeitPaidOutOnCancellation(t *testing.T) {
	c := activeCircle()
	// Round 1 reveal stall: carol kicked, her 1000000 forfeited as bonus.
	payAll(c, 2000)
	reveal(c, alice, secrets[alice])
	reveal(c, bob, secrets[bob])
	expireRound(c, 2603)
	if c.Bonus != 1000000 || len(c.Members) != 2 {
		t.Fatalf("setup: bonus=%d members=%d", c.Bonus, len(c.Members))
	}
	// Restarted round 1 (alice + bob): alice pays at 3000, bob stalls.
	contribute(c, alice, 1000000, commitmentFor(alice, secrets[alice]), 3000)
	kicked, refunds, _ := expireRound(c, 2603+601)
	if len(kicked) != 1 || kicked[0] != bob {
		t.Fatalf("expected bob kicked, got %v", kicked)
	}
	if c.Status != "cancelled" {
		t.Fatalf("circle should be cancelled, got %s", c.Status)
	}
	// Alice is the only refund recipient: her 1000000 contribution plus
	// the whole 1000000 carried bonus.
	if len(refunds) != 1 || refunds[0].To != alice || refunds[0].Amount != 2000000 {
		t.Fatalf("expected alice refunded 2000000 (contribution + bonus), got %v", refunds)
	}
	if c.Bonus != 0 {
		t.Fatalf("bonus must be paid out on cancellation, got %d", c.Bonus)
	}
}

// TestExpireGuards: expiry is impossible while a round is healthy —
// too early in either phase, or at all once the round can be settled.
func TestExpireGuards(t *testing.T) {
	c := activeCircle()
	mustPanic(t, "expire fresh round", func() { expireRound(c, 1001) })
	payAll(c, 2000)
	mustPanic(t, "expire during reveal window", func() { expireRound(c, 2003) })
	revealAll(c)
	mustPanic(t, "expire a settleable round", func() { expireRound(c, 999999) })
	mustPanic(t, "expire an open circle", func() {
		open := newCircle(alice, "B", 1000000, 3, 900)
		expireRound(open, 999999)
	})
}

// TestExpireKickToCompletion: a member who already won is unaffected
// when a later staller is kicked; if the kick leaves only members who
// still owe/hold wins correctly, the circle completes through the
// restarted round with the sole eligible member winning it.
func TestExpireKickToCompletion(t *testing.T) {
	c := activeCircle()
	// Round 1: settle normally; remember the winner.
	payAll(c, 2000)
	revealAll(c)
	w1, _ := settleRound(c, 2100) // round 2 starts at 2100

	// Round 2: pick a staller who is NOT the round-1 winner and not the
	// member we keep; the keeper is the remaining one.
	var staller, keeper address
	for _, m := range c.Members {
		if m != w1 {
			if staller == "" {
				staller = m
			} else {
				keeper = m
			}
		}
	}
	for _, m := range c.Members {
		if m != staller {
			contribute(c, m, c.Contribution, commitmentFor(m, secrets[m]), 2200)
		}
	}
	kicked, _, _ := expireRound(c, 2100+601)
	if len(kicked) != 1 || kicked[0] != staller {
		t.Fatalf("expected %s kicked, got %v", staller, kicked)
	}
	if c.Status != "active" || len(c.Members) != 2 {
		t.Fatalf("circle should continue with 2 members, got %d (%s)", len(c.Members), c.Status)
	}
	// Restarted round 2: the keeper is the only eligible member
	// (w1 already won), so the keeper must win it, completing the circle.
	payAll(c, 3000)
	revealAll(c)
	w2, _ := settleRound(c, 3100)
	if w2 != keeper {
		t.Fatalf("sole eligible member %s should win, got %s", keeper, w2)
	}
	if c.Status != "complete" {
		t.Fatalf("circle should be complete, got %s", c.Status)
	}
}

// TestExpireDissolvesBelowTwo: in a 2-member circle a single stall
// leaves 1 member — the circle is cancelled and the payer refunded.
func TestExpireDissolvesBelowTwo(t *testing.T) {
	c := newCircle(alice, "Duo", 1000000, 2, 900)
	joinCircle(c, bob, 1000) // active, round 1 starts at 1000
	contribute(c, alice, 1000000, commitmentFor(alice, secrets[alice]), 1001)
	// bob never contributes.
	kicked, refunds, _ := expireRound(c, 1601)
	if len(kicked) != 1 || kicked[0] != bob {
		t.Fatalf("expected bob kicked, got %v", kicked)
	}
	if len(refunds) != 1 || refunds[0].To != alice || refunds[0].Amount != 1000000 {
		t.Fatalf("expected alice refunded in full, got %v", refunds)
	}
	if c.Status != "cancelled" {
		t.Fatalf("circle should be cancelled, got %s", c.Status)
	}
	mustPanic(t, "contribute to cancelled circle", func() {
		contribute(c, alice, 1000000, commitmentFor(alice, secrets[alice]), 1700)
	})
}

// TestAssertOnlyUgnot covers the foreign-denom fix: pure ugnot passes;
// any foreign coin in the envelope — alone or mixed — is rejected, so
// it can never be trapped in the realm.
func TestAssertOnlyUgnot(t *testing.T) {
	assertOnlyUgnot(chain.Coins{{Denom: "ugnot", Amount: 1000000}})
	assertOnlyUgnot(chain.Coins{})
	mustPanic(t, "foreign denom alone", func() {
		assertOnlyUgnot(chain.Coins{{Denom: "ufoo", Amount: 5}})
	})
	mustPanic(t, "foreign denom mixed with ugnot", func() {
		assertOnlyUgnot(chain.Coins{{Denom: "ugnot", Amount: 1000000}, {Denom: "ufoo", Amount: 5}})
	})
}
