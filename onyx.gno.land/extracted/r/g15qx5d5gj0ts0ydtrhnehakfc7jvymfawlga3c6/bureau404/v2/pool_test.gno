package bureau404

import (
	"chain/runtime"
	"testing"

	"gno.land/p/nt/testutils/v0"
)

// pool_test.gno: the Witness Pool (DESIGN_V2 section 4) and PreviewAppeal.

func TestPoolOfferRequiresFile(cur realm, t *testing.T) {
	freshBureau(julyTime)
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "grass")
	before := dumpState()
	testing.SetRealm(testing.NewUserRealm(charlie))
	expectEq(t, "no file", "ERROR:WITNESS_NOT_REJECTED", OfferPoolWitness(cross(cur), "grass", 1))
	expectEq(t, "no file, other permit", "ERROR:WITNESS_NOT_REJECTED", OfferPoolWitness(cross(cur), "opinion", 1))
	expectEq(t, "revoke with no file", "REVOKED:NONE", RevokePoolWitness(cross(cur), "grass"))
	testing.SetRealm(testing.NewUserRealm(alice))
	expectEq(t, "file for another permit", "ERROR:WITNESS_NOT_REJECTED", OfferPoolWitness(cross(cur), "opinion", 1))
	expectUnchanged(t, "no file", before)
	expectEq(t, "with a file", "OFFERED permit=grass count=1 active=1 pool=1", OfferPoolWitness(cross(cur), "grass", 1))
	if poolSeq != 1 || poolCount[permitGrass] != 1 || len(getApplication(permitGrass, alice).PoolOffers) != 1 {
		t.Fatalf("pool state:\n%s", dumpState())
	}
}

func TestPoolOfferBounds(cur realm, t *testing.T) {
	freshBureau(julyTime)
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "grass")
	before := dumpState()
	for _, n := range []int{0, -1, MaxPoolCount + 1, 1000} {
		expectEq(t, "count "+itoa(n), "ERROR:BAD_COUNT", OfferPoolWitness(cross(cur), "grass", n))
	}
	expectUnchanged(t, "bad counts", before)
	expectEq(t, "three", "OFFERED permit=grass count=3 active=3 pool=3", OfferPoolWitness(cross(cur), "grass", 3))
	before = dumpState()
	expectEq(t, "sixth active", "ERROR:POOL_OFFER_LIMIT", OfferPoolWitness(cross(cur), "grass", 3))
	expectUnchanged(t, "offer limit", before)
	expectEq(t, "fifth", "OFFERED permit=grass count=2 active=5 pool=5", OfferPoolWitness(cross(cur), "grass", 2))
	expectEq(t, "full hand", "ERROR:POOL_OFFER_LIMIT", OfferPoolWitness(cross(cur), "grass", 1))

	// Fill the pool to MaxPoolSize with nine more witnesses.
	for i := 1; i < MaxPoolSize/MaxPoolCount; i++ {
		w := testutils.TestAddress("poolwitness" + itoa(i))
		testing.SetRealm(testing.NewUserRealm(w))
		Apply(cross(cur), "grass")
		expectPrefix(t, "fill "+itoa(i), "OFFERED permit=grass count=5 active=5", OfferPoolWitness(cross(cur), "grass", 5))
	}
	if PoolSize("grass") != MaxPoolSize {
		t.Fatalf("pool size %d", PoolSize("grass"))
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "grass")
	before = dumpState()
	expectEq(t, "51st entry", "ERROR:POOL_FULL", OfferPoolWitness(cross(cur), "grass", 1))
	expectUnchanged(t, "pool full", before)
	// Pools are per permit.
	Apply(cross(cur), "opinion")
	expectEq(t, "other permit", "OFFERED permit=opinion count=1 active=1 pool=1", OfferPoolWitness(cross(cur), "opinion", 1))
}

func TestPoolSoloApproval(cur realm, t *testing.T) {
	freshBureau(julyTime)
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "grass")
	OfferPoolWitness(cross(cur), "grass", 2)
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "grass")
	f, d := answers(alice, "grass")
	expectEq(t, "solo", "APPROVED:B404-V2-GRASS-1 notice=3", Appeal(cross(cur), "grass", f, d, PoolWitness))
	app := getApplication(permitGrass, alice)
	if !app.CredViaPool || app.CredWitness != bob || !app.CleanAppeal || app.Appeals != 1 {
		t.Fatalf("bad credential:\n%s", dumpState())
	}
	w := getApplication(permitGrass, bob)
	if PoolSize("grass") != 1 || len(w.PoolOffers) != 1 || w.PoolUsed != 1 || poolClaimed != 1 || w.PoolOffers[0] != poolKey(permitGrass, 2) {
		t.Fatalf("exactly one offer, the oldest, must be used:\n%s", dumpState())
	}
	if o := mustOutcome(t, 3); !o.ViaPool || o.Witness != bob || o.Status() != StatusApproved {
		t.Fatalf("bad outcome %s", encodeOutcome(o))
	}
	if open, claimed, _ := PoolStats(); open != 1 || claimed != 1 {
		t.Fatalf("pool stats %d %d", open, claimed)
	}
	// The pool witness's consents are untouched: none was ever given.
	if len(w.Given) != 0 || consentCount != 0 {
		t.Fatalf("a pool claim must not create a consent")
	}
}

func TestPoolWrongAnswerDoesNotConsume(cur realm, t *testing.T) {
	freshBureau(julyTime)
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "grass")
	OfferPoolWitness(cross(cur), "grass", 1)
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "grass")
	f, d := answers(alice, "grass")
	expectEq(t, "wrong form", "REJECTED:WRONG_FORM notice=3 appeals_left=7", Appeal(cross(cur), "grass", "WRONG", d, PoolWitness))
	expectEq(t, "wrong declaration", "REJECTED:WRONG_DECLARATION notice=4 appeals_left=6", Appeal(cross(cur), "grass", f, "WRONG", PoolWitness))
	if PoolSize("grass") != 1 || getApplication(permitGrass, bob).PoolUsed != 0 || poolClaimed != 0 {
		t.Fatalf("a wrong appeal must not consume an offer")
	}
	// A rejected pool appeal names no witness: no offer was touched.
	if o := mustOutcome(t, 3); !o.ViaPool || o.Witness != "" {
		t.Fatalf("bad outcome %s", encodeOutcome(o))
	}
	expectPrefix(t, "right", "APPROVED:", Appeal(cross(cur), "grass", f, d, PoolWitness))
}

func TestPoolSkipsSelf(cur realm, t *testing.T) {
	freshBureau(julyTime)
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "grass")
	OfferPoolWitness(cross(cur), "grass", MaxPoolCount)
	f, d := answers(alice, "grass")
	before := dumpState()
	// Only her own offers: the pool is empty for her.
	expectEq(t, "own offers only", "ERROR:POOL_EMPTY", Appeal(cross(cur), "grass", f, d, PoolWitness))
	expectEq(t, "preview own offers only", "ERROR:POOL_EMPTY", PreviewAppeal(s(alice), "grass", f, d, PoolWitness))
	expectUnchanged(t, "own offers", before)

	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "grass")
	OfferPoolWitness(cross(cur), "grass", 1)
	testing.SetRealm(testing.NewUserRealm(alice))
	expectEq(t, "skips her own five", "APPROVED:B404-V2-GRASS-1 notice=3", Appeal(cross(cur), "grass", f, d, PoolWitness))
	if a := getApplication(permitGrass, alice); a.CredWitness != bob || len(a.PoolOffers) != MaxPoolCount || PoolSize("grass") != MaxPoolCount {
		t.Fatalf("her own offers must stay:\n%s", dumpState())
	}
	// Her offers still serve others, oldest first.
	testing.SetRealm(testing.NewUserRealm(charlie))
	Apply(cross(cur), "grass")
	fc, dc := answers(charlie, "grass")
	expectPrefix(t, "charlie", "APPROVED:B404-V2-GRASS-2", Appeal(cross(cur), "grass", fc, dc, PoolWitness))
	if a := getApplication(permitGrass, charlie); a.CredWitness != alice {
		t.Fatalf("charlie's witness should be alice")
	}
	if a := getApplication(permitGrass, alice); a.PoolOffers[0] != poolKey(permitGrass, 2) || a.PoolUsed != 1 {
		t.Fatalf("the oldest offer must go first:\n%s", dumpState())
	}
}

func TestPoolEmptyIsError(cur realm, t *testing.T) {
	freshBureau(julyTime)
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "opinion")
	OfferPoolWitness(cross(cur), "opinion", 5)
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "grass")
	f, d := answers(alice, "grass")
	before := dumpState()
	expectEq(t, "empty", "ERROR:POOL_EMPTY", Appeal(cross(cur), "grass", f, d, PoolWitness))
	expectEq(t, "empty, wrong answers", "ERROR:POOL_EMPTY", Appeal(cross(cur), "grass", "X", "Y", PoolWitness))
	expectEq(t, "preview", "ERROR:POOL_EMPTY", PreviewAppeal(s(alice), "grass", f, d, PoolWitness))
	expectUnchanged(t, "pool empty", before)
	if GetAppealsRemaining(s(alice), "grass") != MaxAppeals {
		t.Fatalf("an empty pool must not use an appeal")
	}
}

func TestPoolRevoke(cur realm, t *testing.T) {
	freshBureau(julyTime)
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "grass")
	OfferPoolWitness(cross(cur), "grass", 2)
	testing.SetRealm(testing.NewUserRealm(charlie))
	Apply(cross(cur), "grass")
	OfferPoolWitness(cross(cur), "grass", 1)
	testing.SetRealm(testing.NewUserRealm(bob))
	expectEq(t, "revoke", "REVOKED count=2", RevokePoolWitness(cross(cur), "grass"))
	before := dumpState()
	expectEq(t, "revoke again", "REVOKED:NONE", RevokePoolWitness(cross(cur), "grass"))
	expectUnchanged(t, "revoke again", before)
	if PoolSize("grass") != 1 || len(getApplication(permitGrass, bob).PoolOffers) != 0 {
		t.Fatalf("bob's offers must be gone:\n%s", dumpState())
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "grass")
	f, d := answers(alice, "grass")
	expectPrefix(t, "next witness", "APPROVED:B404-V2-GRASS-1", Appeal(cross(cur), "grass", f, d, PoolWitness))
	if a := getApplication(permitGrass, alice); a.CredWitness != charlie {
		t.Fatalf("the claim must use charlie's offer")
	}
	if PoolSize("grass") != 0 {
		t.Fatalf("pool should be empty")
	}
	// Bob may offer again after revoking.
	testing.SetRealm(testing.NewUserRealm(bob))
	expectEq(t, "offer again", "OFFERED permit=grass count=5 active=5 pool=5", OfferPoolWitness(cross(cur), "grass", 5))
}

func TestPoolApprovedWitnessMayOffer(cur realm, t *testing.T) {
	freshBureau(julyTime)
	approve(cur, t, bob, charlie, "grass")
	testing.SetRealm(testing.NewUserRealm(bob))
	expectEq(t, "approved citizen offers", "OFFERED permit=grass count=3 active=3 pool=3", OfferPoolWitness(cross(cur), "grass", 3))
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "grass")
	f, d := answers(alice, "grass")
	expectEq(t, "approved witness", "APPROVED:B404-V2-GRASS-2 notice=5", Appeal(cross(cur), "grass", f, d, PoolWitness))
}

// ---------------------------------------------------------------------------
// PreviewAppeal shares precheck with Appeal and does not judge answers.

func TestPreviewDoesNotJudgeAnswers(cur realm, t *testing.T) {
	freshBureau(julyTime)
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "grass")
	OfferPoolWitness(cross(cur), "grass", 1)
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "grass")
	testing.SetRealm(testing.NewUserRealm(bob))
	AuthorizeWitness(cross(cur), "grass", s(alice))
	f, d := answers(alice, "grass")
	before := dumpState()
	ready := "READY_TO_FILE appeals_left_after=7"
	expectEq(t, "right answers", ready, PreviewAppeal(s(alice), "grass", f, d, s(bob)))
	expectEq(t, "wrong answers", ready, PreviewAppeal(s(alice), "grass", "WRONG", "WRONG", s(bob)))
	expectEq(t, "borrowed form", ready, PreviewAppeal(s(alice), "grass", "FORM-404", d, s(bob)))
	expectEq(t, "pool", ready, PreviewAppeal(s(alice), "grass", "WRONG", "WRONG", PoolWitness))
	// The witness check reveals nothing about the answers, so it is shown.
	expectEq(t, "no witness", ready+" witness=MISSING_WITNESS", PreviewAppeal(s(alice), "grass", f, d, ""))
	expectEq(t, "self", ready+" witness=SELF_WITNESS", PreviewAppeal(s(alice), "grass", f, d, s(alice)))
	expectEq(t, "unknown", ready+" witness=WITNESS_NOT_REJECTED", PreviewAppeal(s(alice), "grass", f, d, s(dave)))
	expectUnchanged(t, "preview", before)
}

func TestPreviewPrechecks(cur realm, t *testing.T) {
	freshBureau(julyTime)
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "grass")
	Apply(cross(cur), "busy")
	before := dumpState()
	expectEq(t, "malformed applicant", "ERROR:MALFORMED_APPLICANT", PreviewAppeal("bob", "grass", "F", "D", ""))
	expectEq(t, "not applied", "ERROR:NOT_APPLIED", PreviewAppeal(s(bob), "grass", "F", "D", ""))
	expectEq(t, "unknown permit", "ERROR:UNKNOWN_PERMIT", PreviewAppeal(s(alice), "nope", "F", "D", ""))
	expectEq(t, "not open", "ERROR:NOT_YET_OPEN opens_at=1797206400", PreviewAppeal(s(alice), "procrastinate", "F", "D", ""))
	expectEq(t, "pool empty", "ERROR:POOL_EMPTY", PreviewAppeal(s(alice), "grass", "F", "D", PoolWitness))
	expectEq(t, "malformed form", "ERROR:MALFORMED_FORM", PreviewAppeal(s(alice), "grass", "F\x00", "D", ""))

	// Lunch: the same token as Appeal.
	lunch := digit(caseOf(getApplication(permitBusy, alice)), 7)
	h := runtime.ChainHeight()
	if shiftAt(h) != lunch {
		h = nextHeightWithShift(h, lunch)
	}
	testing.SetHeight(h)
	expectEq(t, "lunch", Appeal(cross(cur), "busy", "F", "D", ""), PreviewAppeal(s(alice), "busy", "F", "D", ""))
	expectPrefix(t, "lunch token", "ERROR:OFFICE_CLOSED_FOR_LUNCH", PreviewAppeal(s(alice), "busy", "F", "D", ""))
	expectUnchanged(t, "prechecks", before)

	// Attempt limit.
	for i := 0; i < MaxAppeals; i++ {
		Appeal(cross(cur), "grass", "F", "D", "")
	}
	before = dumpState()
	expectEq(t, "attempt limit", "ERROR:ATTEMPT_LIMIT appeals_left=0", PreviewAppeal(s(alice), "grass", "F", "D", ""))
	expectEq(t, "same as appeal", Appeal(cross(cur), "grass", "F", "D", ""), PreviewAppeal(s(alice), "grass", "F", "D", ""))
	expectUnchanged(t, "attempt limit", before)
}
