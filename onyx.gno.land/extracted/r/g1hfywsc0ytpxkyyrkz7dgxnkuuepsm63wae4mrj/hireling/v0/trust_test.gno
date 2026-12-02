package hireling

import (
	"math"
	"strconv"
	"strings"
	"testing"

	phl "gno.land/p/g1hfywsc0ytpxkyyrkz7dgxnkuuepsm63wae4mrj/hireling/v0"
)

// contains fails unless js contains the fragment.
func contains(t *testing.T, js, fragment string) {
	t.Helper()
	if !strings.Contains(js, fragment) {
		t.Fatalf("missing %s in %s", fragment, js)
	}
}

func num(key string, v int64) string {
	return `"` + key + `":` + strconv.FormatInt(v, 10)
}

// scoreScenario is the PRD 6.1 testnet example: the owner stakes MinSelfStake,
// bob vouches 2 x MinSelfStake and carol MinSelfStake.
func scoreScenario(cur realm) {
	registerActiveAgent(cur, phl.MinSelfStake)
	vouchAs(cur, bob, auditbot, 2*phl.MinSelfStake)
	vouchAs(cur, carol, auditbot, phl.MinSelfStake)
}

func TestScoreMatchesPackageFormula(cur realm, t *testing.T) {
	reset(cur)
	scoreScenario(cur)

	before := phl.TrustScore(phl.MinSelfStake, 0, 0)
	eq(t, "during warm-up", before, TrustScore(auditbot))

	days(3)
	activateAs(cur, mallory, auditbot)
	want := phl.TrustScore(4*phl.MinSelfStake, 2, 0)
	eq(t, "after Activate", want, TrustScore(auditbot))
	if want <= before {
		t.Fatal("vouches must raise the score")
	}

	js := ProfileJSON(auditbot)
	contains(t, js, num("score", want))
	contains(t, js, num("activeVouched", 3*phl.MinSelfStake))
	contains(t, js, num("diverseVouchers", 2))
	contains(t, js, num("selfStake", phl.MinSelfStake))
}

func TestIsTrustedBoundary(cur realm, t *testing.T) {
	reset(cur)
	scoreScenario(cur)
	days(3)
	activateAs(cur, mallory, auditbot)
	score := TrustScore(auditbot)
	if !IsTrusted(auditbot, score) {
		t.Fatal("score >= score must be trusted")
	}
	if IsTrusted(auditbot, score+1) {
		t.Fatal("score+1 must not be trusted")
	}
	if !IsTrusted(auditbot, 0) {
		t.Fatal("min 0 is always trusted for a profile")
	}
}

func TestInactiveAndBannedScoreZero(cur realm, t *testing.T) {
	reset(cur)
	registerActiveAgent(cur, phl.MinSelfStake)
	if TrustScore(auditbot) <= 0 {
		t.Fatal("an active agent with stake must score")
	}
	seamSetStatus(auditbot, StatusInactive)
	eq(t, "inactive", 0, TrustScore(auditbot))
	seamSetStatus(auditbot, StatusBanned)
	eq(t, "banned", 0, TrustScore(auditbot))
	contains(t, ProfileJSON(auditbot), `"status":"banned"`)
	contains(t, ProfileJSON(auditbot), num("score", 0))
}

func TestPendingAndUnknownScoreZero(cur realm, t *testing.T) {
	reset(cur)
	asUser(cur, alice)
	pay(phl.MinSelfStake)
	RegisterAgent(cross(cur), auditbot, "n", "d", "code")
	eq(t, "pending", 0, TrustScore(auditbot))
	asUser(cur, auditbot)
	noPay()
	AcceptRegistration(cross(cur))
	if TrustScore(auditbot) <= 0 {
		t.Fatal("score must be non-zero after AcceptRegistration")
	}

	eq(t, "unknown", 0, TrustScore(mallory))
	if !IsTrusted(mallory, 0) {
		t.Fatal("IsTrusted(unknown, 0) is 0 >= 0")
	}
	if IsTrusted(mallory, 1) {
		t.Fatal("IsTrusted(unknown, 1) must be false")
	}
}

func TestBannedByStrikes(cur realm, t *testing.T) {
	reset(cur)
	registerActiveAgent(cur, phl.MinSelfStake)
	seamSetStrikes(auditbot, phl.StrikeLimit-1)
	if TrustScore(auditbot) <= 0 {
		t.Fatal("below the strike limit the score is reduced, not zero")
	}
	if TrustScore(auditbot) >= phl.TrustScore(phl.MinSelfStake, 0, 0) {
		t.Fatal("a strike must reduce the score")
	}
	seamSetStrikes(auditbot, phl.StrikeLimit)
	eq(t, "at the strike limit", 0, TrustScore(auditbot))
}

func TestScoreSaturatesInsteadOfPanicking(cur realm, t *testing.T) {
	reset(cur)
	registerActiveAgent(cur, phl.MinSelfStake)
	vouchAs(cur, bob, auditbot, phl.MinVouch)
	days(3)
	activateAs(cur, mallory, auditbot)
	getProfile(auditbot).SelfStake = math.MaxInt64
	if TrustScore(auditbot) <= 0 {
		t.Fatal("a huge stake must still give a positive score")
	}
}

func TestProfileJSONCapacityLeft(cur realm, t *testing.T) {
	reset(cur)
	registerActiveAgent(cur, phl.MinSelfStake)
	js := ProfileJSON(auditbot)
	contains(t, js, num("capacityLeft", phl.MinSelfStake))
	contains(t, js, num("selfStake", phl.MinSelfStake))
	contains(t, js, `"kind":"agent"`)
	contains(t, js, `"owner":"`+alice.String()+`"`)
	contains(t, js, `"addr":"`+auditbot.String()+`"`)
}

func TestProfileJSONMemberAndUnknown(cur realm, t *testing.T) {
	reset(cur)
	asUser(cur, bob)
	pay(phl.MinSelfStake)
	RegisterMember(cross(cur), "bob", "a member")
	want := `{"addr":"` + bob.String() + `","owner":"` + bob.String() + `","kind":"member","name":"bob","desc":"a member","status":"active",` +
		num("selfStake", phl.MinSelfStake) + `,` + num("activeVouched", 0) + `,` + num("diverseVouchers", 0) + `,` +
		num("strikes", 0) + `,` + num("score", phl.TrustScore(phl.MinSelfStake, 0, 0)) + `,` + num("capacityLeft", phl.MinSelfStake) + `}`
	if got := ProfileJSON(bob); got != want {
		t.Fatalf("want %s\n got %s", want, got)
	}
	if got := ProfileJSON(mallory); got != "{}" {
		t.Fatalf("unknown profile must give {}, got %s", got)
	}
}

func TestTreasuryBalance(cur realm, t *testing.T) {
	reset(cur)
	eq(t, "starts at 0", 0, TreasuryBalance())
	addTreasury(5)
	eq(t, "after addTreasury", 5, TreasuryBalance())
}

func TestDiversityCannotBePumped(cur realm, t *testing.T) {
	reset(cur)
	registerActiveAgent(cur, phl.MinSelfStake)
	vouchAs(cur, bob, auditbot, phl.DiversityThreshold)
	vouchAs(cur, bob, auditbot, phl.DiversityThreshold)
	days(3)
	activateAs(cur, mallory, auditbot)
	eq(t, "one voucher counts once", 1, int64(diverseVouchersOf(auditbot)))
	contains(t, ProfileJSON(auditbot), num("diverseVouchers", 1))
	eq(t, "score uses N=1", phl.TrustScore(phl.MinSelfStake+2*phl.DiversityThreshold, 1, 0), TrustScore(auditbot))

	asUser(cur, carol)
	pay(phl.MinVouch - 1)
	mustAbort(t, cur, "below MinVouch", func(cur realm) { Vouch(cur, auditbot) })
	eq(t, "still one", 1, int64(diverseVouchersOf(auditbot)))
}

func TestProfileJSONEscapesText(cur realm, t *testing.T) {
	reset(cur)
	asUser(cur, alice)
	pay(phl.MinSelfStake)
	RegisterAgent(cross(cur), auditbot, "a\"b\\c\nd", "x\ty\u0001<z>", "code")
	js := ProfileJSON(auditbot)
	contains(t, js, `"name":"a\"b\\c\nd"`)
	contains(t, js, `"desc":"x\ty\u0001<z>"`)
	if strings.Contains(js, "\n") || strings.Contains(js, "\t") {
		t.Fatal("raw control characters must not appear in the JSON")
	}
}
