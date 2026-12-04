package crucible

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	fuzz "gno.land/p/g1syk24nl866twj9kyu7f0wvt72jg4js692f2mj5/crucible"
)

func resetArenaForTest() {
	realms = nil
	realmIdx = make(map[string]int)
	reports = nil
	challenges = nil
	submissions = nil
	breakers = nil
	breakerIdx = make(map[address]int)
	escrowLockedUgnot = 0
	nextReportID = 0
	nextChallengeID = 0
	nextSubID = 0
}

func TestRegisterAndSubmitReport(cur realm, t *testing.T) {
	resetArenaForTest()

	alice := address("g1alice000000000000000000000000000000002")
	testing.SetRealm(testing.NewUserRealm(alice))

	pkg := "gno.land/r/demo/safe_vault"
	srcHash := "abcdef0123456789abcdef0123456789"
	RegisterRealm(cross(cur), pkg, srcHash, "https://github.com/example/safe_vault")

	if IsVerified(pkg) {
		t.Fatalf("newly registered realm must not be verified yet")
	}

	digest := ComputeCanonicalReportHash(pkg, 42, 1500, 4, 3, true, "")
	repID := SubmitReport(cross(cur), pkg, srcHash, 42, 1500, 4, 3, true, "", digest)
	if repID != 1 {
		t.Fatalf("expected report ID 1, got %d", repID)
	}
	if !IsVerified(pkg) {
		t.Fatalf("expected realm to be verified after passing report")
	}
	if score := GetTrustScore(pkg); score != 100 {
		t.Fatalf("expected trust score 100, got %d", score)
	}

	rendered := Render("realm/" + pkg)
	if !strings.Contains(rendered, "VERIFIED") || !strings.Contains(rendered, "100/100") {
		t.Fatalf("expected passport render to show VERIFIED and 100/100, got:\n%s", rendered)
	}
}

func TestCreateChallengeRejectsNonEOA(cur realm, t *testing.T) {
	resetArenaForTest()

	// Simulate an attacker code realm trying to call CreateChallenge (MsgRun / cross-realm).
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/attacker"))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 1000)))

	// GnoVM cross-realm panics cannot be caught by recover(); revive() is the
	// official GnoVM test builtin that catches and rolls back cross-realm panics.
	r := revive(func() {
		CreateChallenge(cross(cur), "gno.land/r/demo/vault", "solvency invariant holds", "42")
	})
	if r == nil {
		t.Fatalf("expected CreateChallenge to reject non-EOA caller")
	}
}

func TestChallengeEscrowLifecycleAndPayout(cur realm, t *testing.T) {
	resetArenaForTest()

	creator := address("g1creat000000000000000000000000000000001")
	hunter := address("g1huntr000000000000000000000000000000002")
	realmAddr := cur.Address()

	// Fund creator and realm balance to mirror MsgCall send transfer.
	b := banker.NewReadonlyBanker()
	beforeHunter := b.GetCoin(hunter, "ugnot")

	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin("ugnot", 500000)))
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 500000)))

	pkg := "gno.land/r/demo/vuln_vault"
	RegisterRealm(cross(cur), pkg, "1122334455667788", "")
	chID := CreateChallenge(cross(cur), pkg, "vault balance >= sum(user balances)", "seed=7")
	if chID != 1 {
		t.Fatalf("expected challenge ID 1, got %d", chID)
	}
	if EscrowTotal() != 500000 {
		t.Fatalf("expected escrow 500000, got %d", EscrowTotal())
	}

	// Hunter submits minimal counterexample.
	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(hunter))
	subID := SubmitBreak(cross(cur), chID, 7, "1.Withdraw(actor=4, arg1=-1)", "")
	if subID != 1 {
		t.Fatalf("expected submission ID 1, got %d", subID)
	}

	// Creator verifies and accepts break -> atomic payout + realm marked BROKEN.
	testing.SetRealm(testing.NewUserRealm(creator))
	AcceptBreak(cross(cur), chID, subID)

	if EscrowTotal() != 0 {
		t.Fatalf("expected escrow 0 after payout, got %d", EscrowTotal())
	}
	afterHunter := b.GetCoin(hunter, "ugnot")
	if afterHunter-beforeHunter != 500000 {
		t.Fatalf("expected hunter to receive 500000 ugnot, got delta %d", afterHunter-beforeHunter)
	}
	if IsVerified(pkg) {
		t.Fatalf("expected broken realm to no longer be verified")
	}
	rec, _ := GetRealmSummary(pkg)
	if rec.Status != StatusBroken || rec.TrustScore != 0 {
		t.Fatalf("expected BROKEN / score 0, got %s / %d", rec.Status, rec.TrustScore)
	}
}

func TestCancelChallengeRefundsCreator(cur realm, t *testing.T) {
	resetArenaForTest()

	creator := address("g1refnd000000000000000000000000000000009")
	realmAddr := cur.Address()
	b := banker.NewReadonlyBanker()
	beforeCreator := b.GetCoin(creator, "ugnot")

	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin("ugnot", 250000)))
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 250000)))

	chID := CreateChallenge(cross(cur), "gno.land/r/demo/token", "totalSupply == sum(balances)", "")
	testing.SetOriginSend(chain.Coins{})

	CancelChallenge(cross(cur), chID)

	if EscrowTotal() != 0 {
		t.Fatalf("expected escrow 0 after cancel, got %d", EscrowTotal())
	}
	afterCreator := b.GetCoin(creator, "ugnot")
	if afterCreator-beforeCreator != 250000 {
		t.Fatalf("expected 250000 refund, got delta %d", afterCreator-beforeCreator)
	}
}

// TestEscrowConservationInvariant runs a deterministic 60-step multi-actor fuzz
// sequence directly against Arena and asserts that EscrowTotal() ALWAYS equals
// the exact sum of OPEN challenge rewards after every single state transition.
func TestEscrowConservationInvariant(cur realm, t *testing.T) {
	resetArenaForTest()

	creators := []address{
		address("g1fuzzc000000000000000000000000000000001"),
		address("g1fuzzc000000000000000000000000000000002"),
	}
	hunters := []address{
		address("g1fuzzh000000000000000000000000000000003"),
		address("g1fuzzh000000000000000000000000000000004"),
	}
	realmAddr := cur.Address()

	// Use Crucible's own pure-Gno SplitMix64 RNG to drive deterministic multi-actor fuzzing!
	rng := fuzz.NewRNG(0xCAFEBABE12345678)

	assertEscrowInvariant := func(step int) {
		var openSum int64
		for _, ch := range challenges {
			if ch.Status == ChallengeOpen {
				openSum += ch.RewardUgnot
			}
		}
		if EscrowTotal() != openSum {
			t.Fatalf("step %d: escrow conservation violated: tracked=%d openSum=%d", step, EscrowTotal(), openSum)
		}
	}

	for step := 1; step <= 60; step++ {
		op := rng.Intn(4)
		switch op {
		case 0: // CreateChallenge
			creator := rng.PickActor(creators)
			amt := rng.Int64Range(1000, 50000)
			testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin("ugnot", amt)))
			testing.SetRealm(testing.NewUserRealm(creator))
			testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", amt)))
			CreateChallenge(cross(cur), "gno.land/r/demo/fuzztarget", "conservation invariant holds", "auto")
			testing.SetOriginSend(chain.Coins{})
		case 1: // SubmitBreak on an open challenge
			if len(challenges) == 0 {
				break
			}
			ch := challenges[rng.Intn(len(challenges))]
			if ch.Status == ChallengeOpen {
				hunter := rng.PickActor(hunters)
				testing.SetRealm(testing.NewUserRealm(hunter))
				SubmitBreak(cross(cur), ch.ID, rng.NextUint64(), "1.Withdraw(arg1=-1)", "")
			}
		case 2: // AcceptBreak on a pending submission
			for _, sub := range submissions {
				ch := findChallenge(sub.ChallengeID)
				if ch != nil && ch.Status == ChallengeOpen && sub.Verdict == BreakPending {
					testing.SetRealm(testing.NewUserRealm(ch.Creator))
					AcceptBreak(cross(cur), ch.ID, sub.ID)
					break
				}
			}
		case 3: // Cancel an open challenge with no pending submissions
			for _, ch := range challenges {
				if ch.Status != ChallengeOpen {
					continue
				}
				hasPending := false
				for _, sub := range submissions {
					if sub.ChallengeID == ch.ID && sub.Verdict == BreakPending {
						hasPending = true
						break
					}
				}
				if !hasPending {
					testing.SetRealm(testing.NewUserRealm(ch.Creator))
					CancelChallenge(cross(cur), ch.ID)
					break
				}
			}
		}
		assertEscrowInvariant(step)
	}
}
