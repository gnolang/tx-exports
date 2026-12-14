package bureau404

import (
	"chain/runtime"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
)

// actions_test.gno: the V1 tests T01-T18 and T24, ported to per-citizen
// answers, and the DESIGN_V2 section 8 tests of the state-changing calls.

// T01: a first valid Apply is rejected under X-01, recorded once, and
// returns the file's Case Reference.
func TestT01FirstApply(cur realm, t *testing.T) {
	freshBureau(julyTime)
	testing.SetRealm(testing.NewUserRealm(alice))
	got := Apply(cross(cur), "grass")
	ref := refOf(alice, "grass")
	expectEq(t, "apply", "REJECTED:PRIOR_REJECTION_REQUIRED notice=1 case="+ref+" appeals_left=8", got)
	expectEq(t, "ref shape", "G-", ref[:2])
	expectEq(t, "status", StatusRejected, GetApplicationStatus(s(alice), "grass"))
	if outcomeCount != 1 || rejectionCount != 1 || applicationCount != 1 || citizenCount != 1 {
		t.Fatalf("counters: out=%d rej=%d apps=%d cit=%d", outcomeCount, rejectionCount, applicationCount, citizenCount)
	}
	o := mustOutcome(t, 1)
	if o.Applicant != alice || o.Reason != ReasonPriorRejection || lawOf(o) != "G-01" || o.Action() != ActionApply ||
		o.Status() != StatusRejected || o.Height != baseHeight || o.CaseHeight != baseHeight {
		t.Fatalf("bad outcome: %s", encodeOutcome(o))
	}
	if app := getApplication(permitGrass, alice); app.ApplyHeight != baseHeight {
		t.Fatalf("apply height %d", app.ApplyHeight)
	}
	if HasPermit(s(alice), "grass") {
		t.Fatalf("rejection must not grant a permit")
	}
}

// T02: applying again is idempotent.
func TestT02RepeatApply(cur realm, t *testing.T) {
	freshBureau(julyTime)
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "grass")
	before := dumpState()
	expectEq(t, "repeat", "ALREADY_APPLIED:REJECTED notice=1 case="+refOf(alice, "grass")+" appeals_left=8", Apply(cross(cur), "grass"))
	expectUnchanged(t, "repeat apply", before)
}

// T03: unknown permits and malformed arguments change nothing.
func TestT03UnknownAndMalformed(cur realm, t *testing.T) {
	freshBureau(julyTime)
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "grass")
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "grass")
	f, d := answers(alice, "grass")
	before := dumpState()

	for _, id := range []string{"", "nope", "GRASS", "grass ", "grass/x", "later", strings.Repeat("g", 300)} {
		expectEq(t, "apply "+id, "ERROR:UNKNOWN_PERMIT", Apply(cross(cur), id))
		expectEq(t, "authorize "+id, "ERROR:UNKNOWN_PERMIT", AuthorizeWitness(cross(cur), id, s(bob)))
		expectEq(t, "revoke "+id, "ERROR:UNKNOWN_PERMIT", RevokeWitness(cross(cur), id, s(bob)))
		expectEq(t, "appeal "+id, "ERROR:UNKNOWN_PERMIT", Appeal(cross(cur), id, f, d, s(bob)))
		expectEq(t, "offer "+id, "ERROR:UNKNOWN_PERMIT", OfferPoolWitness(cross(cur), id, 1))
		expectEq(t, "revoke pool "+id, "ERROR:UNKNOWN_PERMIT", RevokePoolWitness(cross(cur), id))
		expectEq(t, "reopen "+id, "ERROR:UNKNOWN_PERMIT", ReopenFile(cross(cur), id))
	}
	upper := strings.ToUpper(s(bob))
	for _, bad := range []string{"", "bob", "g1", "pool", upper, s(bob) + "x", "g1zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz", "[x](javascript:alert(1))"} {
		expectEq(t, "authorize "+bad, "ERROR:MALFORMED_APPLICANT", AuthorizeWitness(cross(cur), "grass", bad))
		expectEq(t, "revoke "+bad, "ERROR:MALFORMED_APPLICANT", RevokeWitness(cross(cur), "grass", bad))
		if bad != "" {
			expectEq(t, "appeal witness "+bad, "ERROR:MALFORMED_WITNESS", Appeal(cross(cur), "grass", f, d, bad))
		}
	}
	expectEq(t, "authorize POOL", "ERROR:MALFORMED_APPLICANT", AuthorizeWitness(cross(cur), "grass", PoolWitness))
	expectEq(t, "long form", "ERROR:MALFORMED_FORM", Appeal(cross(cur), "grass", strings.Repeat("F", 33), d, s(bob)))
	expectEq(t, "control form", "ERROR:MALFORMED_FORM", Appeal(cross(cur), "grass", f+"\n", d, s(bob)))
	expectEq(t, "unicode decl", "ERROR:MALFORMED_DECLARATION", Appeal(cross(cur), "grass", f, d+"™", s(bob)))
	expectEq(t, "long decl", "ERROR:MALFORMED_DECLARATION", Appeal(cross(cur), "grass", f, strings.Repeat("D", 33), s(bob)))
	expectUnchanged(t, "malformed calls", before)
}

// T04: appealing before applying records nothing and grants nothing.
func TestT04AppealBeforeApply(cur realm, t *testing.T) {
	freshBureau(julyTime)
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "grass")
	before := dumpState()
	testing.SetRealm(testing.NewUserRealm(alice))
	expectEq(t, "appeal", "ERROR:NOT_APPLIED", Appeal(cross(cur), "grass", "FORM-404", "OUTDOORS", s(bob)))
	expectEq(t, "pool appeal", "ERROR:NOT_APPLIED", Appeal(cross(cur), "grass", "FORM-404", "OUTDOORS", PoolWitness))
	expectEq(t, "authorize by non-applicant", "ERROR:WITNESS_NOT_REJECTED", AuthorizeWitness(cross(cur), "grass", s(bob)))
	expectEq(t, "reopen", "ERROR:NOT_APPLIED", ReopenFile(cross(cur), "grass"))
	expectUnchanged(t, "appeal before apply", before)
	if HasPermit(s(alice), "grass") || GetApplicationStatus(s(alice), "grass") != StatusNotApplied || GetCaseRef(s(alice), "grass") != "" {
		t.Fatalf("no state expected for alice")
	}
}

// T05: a wrong form is recorded and counts as an appeal.
func TestT05WrongForm(cur realm, t *testing.T) {
	freshBureau(julyTime)
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "grass")
	f, d := answers(alice, "grass")
	expectEq(t, "wrong form", "REJECTED:WRONG_FORM notice=2 appeals_left=7", Appeal(cross(cur), "grass", "FORM-1", d, ""))
	app := getApplication(permitGrass, alice)
	if app.Appeals != 1 || len(app.Notices) != 2 || lawOf(mustOutcome(t, 2)) != "G-02" || rejectionCount != 2 || app.LastAppealHeight != baseHeight {
		t.Fatalf("appeals=%d notices=%d", app.Appeals, len(app.Notices))
	}
	// Case sensitivity: the lowercase form is wrong.
	expectEq(t, "lowercase form", "REJECTED:WRONG_FORM notice=3 appeals_left=6", Appeal(cross(cur), "grass", strings.ToLower(f), d, ""))
}

// T06: a wrong declaration is recorded and counts as an appeal.
func TestT06WrongDeclaration(cur realm, t *testing.T) {
	freshBureau(julyTime)
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "grass")
	f, _ := answers(alice, "grass")
	expectEq(t, "wrong decl", "REJECTED:WRONG_DECLARATION notice=2 appeals_left=7", Appeal(cross(cur), "grass", f, "INDOORS", ""))
	if getApplication(permitGrass, alice).Appeals != 1 || lawOf(mustOutcome(t, 2)) != "G-03" {
		t.Fatalf("wrong declaration not recorded")
	}
}

// T07: correct answers without a consenting witness are rejected.
func TestT07MissingWitnessConsent(cur realm, t *testing.T) {
	freshBureau(julyTime)
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "grass")
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "grass")
	f, d := answers(alice, "grass")
	expectEq(t, "no witness", "REJECTED:MISSING_WITNESS notice=3 appeals_left=7", Appeal(cross(cur), "grass", f, d, ""))
	expectEq(t, "no consent", "REJECTED:NO_WITNESS_CONSENT notice=4 appeals_left=6", Appeal(cross(cur), "grass", f, d, s(bob)))
	if HasPermit(s(alice), "grass") || issuedCount != 0 || lawOf(mustOutcome(t, 4)) != "G-04" {
		t.Fatalf("no credential expected")
	}
}

// T08: nobody can witness for themselves.
func TestT08SelfWitness(cur realm, t *testing.T) {
	freshBureau(julyTime)
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "grass")
	f, d := answers(alice, "grass")
	before := dumpState()
	expectEq(t, "self authorize", "ERROR:SELF_WITNESS", AuthorizeWitness(cross(cur), "grass", s(alice)))
	expectUnchanged(t, "self authorize", before)
	expectEq(t, "self appeal", "REJECTED:SELF_WITNESS notice=2 appeals_left=7", Appeal(cross(cur), "grass", f, d, s(alice)))
	if HasPermit(s(alice), "grass") || len(getApplication(permitGrass, alice).Given) != 0 || consentCount != 0 {
		t.Fatalf("self witness must not create consent or credential")
	}
}

// T09: a witness who was never rejected can neither authorize nor be named.
func TestT09WitnessWithoutRejection(cur realm, t *testing.T) {
	freshBureau(julyTime)
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "grass")
	f, d := answers(alice, "grass")
	before := dumpState()
	testing.SetRealm(testing.NewUserRealm(charlie))
	expectEq(t, "authorize", "ERROR:WITNESS_NOT_REJECTED", AuthorizeWitness(cross(cur), "grass", s(alice)))
	expectUnchanged(t, "unrejected witness", before)
	testing.SetRealm(testing.NewUserRealm(alice))
	expectEq(t, "appeal", "REJECTED:WITNESS_NOT_REJECTED notice=2 appeals_left=7", Appeal(cross(cur), "grass", f, d, s(charlie)))
}

// T10: a rejection for one permit does not qualify a witness for another.
func TestT10WitnessDifferentPermit(cur realm, t *testing.T) {
	freshBureau(julyTime)
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "grass")
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "opinion")
	before := dumpState()
	expectEq(t, "cross-permit authorize", "ERROR:WITNESS_NOT_REJECTED", AuthorizeWitness(cross(cur), "grass", s(alice)))
	expectEq(t, "applicant not rejected for opinion", "ERROR:APPLICANT_NOT_REJECTED", AuthorizeWitness(cross(cur), "opinion", s(alice)))
	expectUnchanged(t, "cross-permit", before)
	testing.SetRealm(testing.NewUserRealm(alice))
	f, d := answers(alice, "grass")
	expectEq(t, "appeal", "REJECTED:WITNESS_NOT_REJECTED notice=3 appeals_left=7", Appeal(cross(cur), "grass", f, d, s(bob)))
}

// T11: correct answers and an authorized witness issue exactly one credential.
func TestT11Approval(cur realm, t *testing.T) {
	freshBureau(julyTime)
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "grass")
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "grass")
	expectEq(t, "authorize", "AUTHORIZED permit=grass applicant="+s(alice)+" slots_left=19", AuthorizeWitness(cross(cur), "grass", s(alice)))
	if consentOf(permitGrass, alice, bob) != consentActive {
		t.Fatalf("consent should be active")
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	f, d := answers(alice, "grass")
	expectEq(t, "appeal", "APPROVED:B404-V2-GRASS-1 notice=3", Appeal(cross(cur), "grass", f, d, s(bob)))

	if consentOf(permitGrass, alice, bob) != consentUsed {
		t.Fatalf("consent must be used up")
	}
	if !HasPermit(s(alice), "grass") || GetCredentialID(s(alice), "grass") != "B404-V2-GRASS-1" ||
		GetApplicationStatus(s(alice), "grass") != StatusApproved || GetCredentialHolder("B404-V2-GRASS-1") != s(alice) {
		t.Fatalf("queries disagree with issuance")
	}
	app, idx := lookupCredential("B404-V2-GRASS-1")
	if app == nil || idx != permitGrass || app.Applicant != alice || app.CredWitness != bob || app.CredSeq != 1 ||
		app.PermitID != "grass" || app.CredNotice != 3 || app.CredViaPool || !app.CleanAppeal || app.CredHeight != baseHeight {
		t.Fatalf("bad credential record:\n%s", dumpState())
	}
	if o := mustOutcome(t, 3); o.Status() != StatusApproved || o.Witness != bob || o.ViaPool || o.Attempt != 1 || credentialOf(o) != "B404-V2-GRASS-1" {
		t.Fatalf("bad approval outcome %s", encodeOutcome(o))
	}
	if issuedCount != 1 || permitIssued[permitGrass] != 1 || rejectionCount != 2 || outcomeCount != 3 {
		t.Fatalf("counters issued=%d rej=%d out=%d", issuedCount, rejectionCount, outcomeCount)
	}
	if HasPermit(s(bob), "grass") {
		t.Fatalf("the witness gets nothing")
	}
	if getApplication(permitGrass, alice).Appeals != 1 || GetAppealsRemaining(s(alice), "grass") != 0 {
		t.Fatalf("appeal accounting")
	}
	rows := hallRows(HallSize)
	if len(rows) != 1 || rows[0].Address != alice || rows[0].Held != 1 || rows[0].Height != baseHeight {
		t.Fatalf("hall of records: %v", hall)
	}
}

// T12: a repeated successful appeal returns the same credential and changes nothing.
func TestT12RepeatSuccessfulAppeal(cur realm, t *testing.T) {
	freshBureau(julyTime)
	approve(cur, t, alice, bob, "grass")
	f, d := answers(alice, "grass")
	before := dumpState()
	testing.SetRealm(testing.NewUserRealm(alice))
	expectEq(t, "repeat appeal", "ALREADY_ISSUED:B404-V2-GRASS-1", Appeal(cross(cur), "grass", f, d, s(bob)))
	expectEq(t, "wrong answers after approval", "ALREADY_ISSUED:B404-V2-GRASS-1", Appeal(cross(cur), "grass", "x", "y", ""))
	expectEq(t, "apply after approval", "ALREADY_ISSUED:B404-V2-GRASS-1", Apply(cross(cur), "grass"))
	expectEq(t, "reopen after approval", "ALREADY_ISSUED:B404-V2-GRASS-1", ReopenFile(cross(cur), "grass"))
	testing.SetRealm(testing.NewUserRealm(bob))
	expectEq(t, "authorize approved applicant", "ERROR:APPLICANT_ALREADY_APPROVED", AuthorizeWitness(cross(cur), "grass", s(alice)))
	expectUnchanged(t, "after approval", before)
}

// T13: a revoked consent cannot approve and is not consumed; it can be reactivated.
func TestT13RevokedConsent(cur realm, t *testing.T) {
	freshBureau(julyTime)
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "grass")
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "grass")
	AuthorizeWitness(cross(cur), "grass", s(alice))
	expectEq(t, "revoke", "REVOKED permit=grass applicant="+s(alice), RevokeWitness(cross(cur), "grass", s(alice)))
	expectEq(t, "revoke again", "REVOKED:ALREADY permit=grass applicant="+s(alice), RevokeWitness(cross(cur), "grass", s(alice)))

	testing.SetRealm(testing.NewUserRealm(alice))
	f, d := answers(alice, "grass")
	expectEq(t, "appeal", "REJECTED:WITNESS_CONSENT_REVOKED notice=3 appeals_left=7", Appeal(cross(cur), "grass", f, d, s(bob)))
	if consentOf(permitGrass, alice, bob) != consentRevoked || HasPermit(s(alice), "grass") {
		t.Fatalf("revoked consent must not be used up or grant anything")
	}

	testing.SetRealm(testing.NewUserRealm(bob))
	expectEq(t, "reactivate", "AUTHORIZED:REACTIVATED permit=grass applicant="+s(alice), AuthorizeWitness(cross(cur), "grass", s(alice)))
	if len(getApplication(permitGrass, bob).Given) != 1 || consentCount != 1 {
		t.Fatalf("reactivation must reuse the same slot")
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	f, d = answers(alice, "grass")
	expectEq(t, "appeal", "APPROVED:B404-V2-GRASS-1 notice=4", Appeal(cross(cur), "grass", f, d, s(bob)))
	if getApplication(permitGrass, alice).CleanAppeal {
		t.Fatalf("approved on the second appeal: not a clean appeal")
	}
}

// T14: only the witness can revoke; used consents cannot be revoked or reissued;
// a realm in the middle cannot act for anyone.
func TestT14UnauthorizedRevocationAndSpoofing(cur realm, t *testing.T) {
	freshBureau(julyTime)
	for _, a := range []address{alice, bob, charlie} {
		testing.SetRealm(testing.NewUserRealm(a))
		Apply(cross(cur), "grass")
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	AuthorizeWitness(cross(cur), "grass", s(alice))
	OfferPoolWitness(cross(cur), "grass", 2)
	f, d := answers(alice, "grass")
	before := dumpState()

	// Charlie tries to revoke Bob's consent for Alice: he has no consent of his own.
	testing.SetRealm(testing.NewUserRealm(charlie))
	expectEq(t, "charlie revokes", "ERROR:NO_CONSENT", RevokeWitness(cross(cur), "grass", s(alice)))
	expectEq(t, "charlie revokes pool", "REVOKED:NONE", RevokePoolWitness(cross(cur), "grass"))
	// Alice tries to revoke the consent she received: only the witness can.
	testing.SetRealm(testing.NewUserRealm(alice))
	expectEq(t, "applicant revokes", "ERROR:NO_CONSENT", RevokeWitness(cross(cur), "grass", s(bob)))
	expectUnchanged(t, "unauthorized revocation", before)
	if consentOf(permitGrass, alice, bob) != consentActive || PoolSize("grass") != 2 {
		t.Fatalf("bob's consent and offers must still be active")
	}

	// A code realm relaying calls is refused for every action.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/proxy"))
	expectEq(t, "proxy apply", "ERROR:USER_SIGNATURE_REQUIRED", Apply(cross(cur), "grass"))
	expectEq(t, "proxy authorize", "ERROR:USER_SIGNATURE_REQUIRED", AuthorizeWitness(cross(cur), "grass", s(alice)))
	expectEq(t, "proxy revoke", "ERROR:USER_SIGNATURE_REQUIRED", RevokeWitness(cross(cur), "grass", s(alice)))
	expectEq(t, "proxy appeal", "ERROR:USER_SIGNATURE_REQUIRED", Appeal(cross(cur), "grass", f, d, s(bob)))
	expectEq(t, "proxy pool appeal", "ERROR:USER_SIGNATURE_REQUIRED", Appeal(cross(cur), "grass", f, d, PoolWitness))
	expectEq(t, "proxy offer", "ERROR:USER_SIGNATURE_REQUIRED", OfferPoolWitness(cross(cur), "grass", 1))
	expectEq(t, "proxy revoke pool", "ERROR:USER_SIGNATURE_REQUIRED", RevokePoolWitness(cross(cur), "grass"))
	expectEq(t, "proxy reopen", "ERROR:USER_SIGNATURE_REQUIRED", ReopenFile(cross(cur), "grass"))
	expectUnchanged(t, "proxy calls", before)

	// Once used, a consent cannot be revoked or reissued.
	testing.SetRealm(testing.NewUserRealm(alice))
	expectPrefix(t, "approve", "APPROVED:", Appeal(cross(cur), "grass", f, d, s(bob)))
	testing.SetRealm(testing.NewUserRealm(bob))
	expectEq(t, "revoke used", "ERROR:CONSENT_ALREADY_USED", RevokeWitness(cross(cur), "grass", s(alice)))
}

// T15: at most MaxAppeals appeals per file; the limit cannot be bypassed.
func TestT15AttemptCap(cur realm, t *testing.T) {
	freshBureau(julyTime)
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "grass")
	OfferPoolWitness(cross(cur), "grass", 1)
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "grass")
	f, d := answers(alice, "grass")
	for i := 1; i <= MaxAppeals; i++ {
		got := Appeal(cross(cur), "grass", "WRONG", d, "")
		want := "REJECTED:WRONG_FORM notice=" + itoa(i+2) + " appeals_left=" + itoa(MaxAppeals-i)
		expectEq(t, "appeal "+itoa(i), want, got)
	}
	if GetAppealsRemaining(s(alice), "grass") != 0 {
		t.Fatalf("no appeals should remain")
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	AuthorizeWitness(cross(cur), "grass", s(alice))
	before := dumpState()
	testing.SetRealm(testing.NewUserRealm(alice))
	expectEq(t, "over cap", "ERROR:ATTEMPT_LIMIT appeals_left=0", Appeal(cross(cur), "grass", "WRONG", d, ""))
	expectEq(t, "correct but over cap", "ERROR:ATTEMPT_LIMIT appeals_left=0", Appeal(cross(cur), "grass", f, d, s(bob)))
	expectEq(t, "pool over cap", "ERROR:ATTEMPT_LIMIT appeals_left=0", Appeal(cross(cur), "grass", f, d, PoolWitness))
	expectEq(t, "apply again", "ALREADY_APPLIED:REJECTED notice=2 case="+refOf(alice, "grass")+" appeals_left=0", Apply(cross(cur), "grass"))
	expectUnchanged(t, "over cap", before)
	if len(getApplication(permitGrass, alice).Notices) != 1+MaxAppeals {
		t.Fatalf("outcome list must stay bounded")
	}
	// The capped citizen can still witness for others.
	testing.SetRealm(testing.NewUserRealm(alice))
	expectPrefix(t, "capped citizen witnesses", "AUTHORIZED ", AuthorizeWitness(cross(cur), "grass", s(bob)))

	// The final allowed appeal may still succeed.
	freshBureau(julyTime)
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "grass")
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "grass")
	for i := 1; i < MaxAppeals; i++ {
		Appeal(cross(cur), "grass", "WRONG", "WRONG", "")
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	AuthorizeWitness(cross(cur), "grass", s(alice))
	testing.SetRealm(testing.NewUserRealm(alice))
	f, d = answers(alice, "grass")
	expectPrefix(t, "last appeal", "APPROVED:B404-V2-GRASS-1", Appeal(cross(cur), "grass", f, d, s(bob)))
}

// T16: authorizing is idempotent and a witness has MaxWitnessSlots slots.
func TestT16ConsentCap(cur realm, t *testing.T) {
	freshBureau(julyTime)
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "grass")
	applicants := []address{}
	for i := 0; i < MaxWitnessSlots+1; i++ {
		a := testutils.TestAddress("applicant" + itoa(i))
		applicants = append(applicants, a)
		testing.SetRealm(testing.NewUserRealm(a))
		Apply(cross(cur), "grass")
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	expectPrefix(t, "first", "AUTHORIZED permit=grass", AuthorizeWitness(cross(cur), "grass", s(applicants[0])))
	before := dumpState()
	expectEq(t, "idempotent", "AUTHORIZED:ALREADY_ACTIVE permit=grass applicant="+s(applicants[0]), AuthorizeWitness(cross(cur), "grass", s(applicants[0])))
	expectUnchanged(t, "idempotent authorize", before)

	for i := 1; i < MaxWitnessSlots; i++ {
		expectPrefix(t, "slot "+itoa(i), "AUTHORIZED permit=grass", AuthorizeWitness(cross(cur), "grass", s(applicants[i])))
	}
	// Revoke one: the slot stays used.
	RevokeWitness(cross(cur), "grass", s(applicants[3]))
	before = dumpState()
	expectEq(t, "over cap", "ERROR:WITNESS_LIMIT", AuthorizeWitness(cross(cur), "grass", s(applicants[MaxWitnessSlots])))
	expectUnchanged(t, "over cap", before)
	// Reactivating an existing slot is allowed at the cap.
	expectPrefix(t, "reactivate at cap", "AUTHORIZED:REACTIVATED", AuthorizeWitness(cross(cur), "grass", s(applicants[3])))
	if len(getApplication(permitGrass, bob).Given) != MaxWitnessSlots || consentCount != MaxWitnessSlots {
		t.Fatalf("slots must be capped at %d", MaxWitnessSlots)
	}
	// Slots are per permit: Bob can still witness for another permit.
	Apply(cross(cur), "opinion")
	testing.SetRealm(testing.NewUserRealm(applicants[MaxWitnessSlots]))
	Apply(cross(cur), "opinion")
	testing.SetRealm(testing.NewUserRealm(bob))
	expectPrefix(t, "other permit", "AUTHORIZED permit=opinion", AuthorizeWitness(cross(cur), "opinion", s(applicants[MaxWitnessSlots])))
}

// T17: two citizens can witness for each other and both get distinct permits.
func TestT17CrossAuthorize(cur realm, t *testing.T) {
	freshBureau(julyTime)
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "grass")
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "grass")
	AuthorizeWitness(cross(cur), "grass", s(alice))
	testing.SetRealm(testing.NewUserRealm(alice))
	AuthorizeWitness(cross(cur), "grass", s(bob))
	fa, da := answers(alice, "grass")
	expectEq(t, "alice", "APPROVED:B404-V2-GRASS-1 notice=3", Appeal(cross(cur), "grass", fa, da, s(bob)))
	// Alice, now approved, still qualifies as a witness for Bob.
	testing.SetRealm(testing.NewUserRealm(bob))
	fb, db := answers(bob, "grass")
	expectEq(t, "bob", "APPROVED:B404-V2-GRASS-2 notice=4", Appeal(cross(cur), "grass", fb, db, s(alice)))
	if GetCredentialHolder("B404-V2-GRASS-1") != s(alice) || GetCredentialHolder("B404-V2-GRASS-2") != s(bob) || issuedCount != 2 {
		t.Fatalf("distinct credentials expected")
	}
	// One witness may help several citizens.
	testing.SetRealm(testing.NewUserRealm(charlie))
	Apply(cross(cur), "grass")
	testing.SetRealm(testing.NewUserRealm(alice))
	AuthorizeWitness(cross(cur), "grass", s(charlie))
	testing.SetRealm(testing.NewUserRealm(charlie))
	fc, dc := answers(charlie, "grass")
	expectPrefix(t, "charlie", "APPROVED:B404-V2-GRASS-3", Appeal(cross(cur), "grass", fc, dc, s(alice)))
}

// T18: permits are independent: a grass credential or consent does nothing for opinion.
func TestT18PermitSeparation(cur realm, t *testing.T) {
	freshBureau(julyTime)
	approve(cur, t, alice, bob, "grass")
	if HasPermit(s(alice), "opinion") || HasPermit(s(alice), "busy") || GetCredentialID(s(alice), "opinion") != "" {
		t.Fatalf("grass must not grant other permits")
	}
	expectEq(t, "opinion status", StatusNotApplied, GetApplicationStatus(s(alice), "opinion"))
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "opinion")
	gf, gd := answers(alice, "grass")
	of, od := answers(alice, "opinion")
	// Grass answers do not work for opinion.
	expectEq(t, "grass answers", "REJECTED:WRONG_FORM notice=5 appeals_left=7", Appeal(cross(cur), "opinion", gf, gd, s(bob)))
	expectEq(t, "witness not rejected for opinion", "REJECTED:WITNESS_NOT_REJECTED notice=6 appeals_left=6", Appeal(cross(cur), "opinion", of, od, s(bob)))
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "opinion")
	testing.SetRealm(testing.NewUserRealm(alice))
	expectEq(t, "grass consent not valid for opinion", "REJECTED:NO_WITNESS_CONSENT notice=8 appeals_left=5", Appeal(cross(cur), "opinion", of, od, s(bob)))
	testing.SetRealm(testing.NewUserRealm(bob))
	AuthorizeWitness(cross(cur), "opinion", s(alice))
	testing.SetRealm(testing.NewUserRealm(alice))
	expectEq(t, "opinion", "APPROVED:B404-V2-OPINION-1 notice=9", Appeal(cross(cur), "opinion", of, od, s(bob)))
	expectEq(t, "busy", "APPROVED:B404-V2-BUSY-1 notice=12", approve(cur, t, alice, bob, "busy"))
	if citizenCount != 2 || applicationCount != 6 {
		t.Fatalf("citizens=%d apps=%d", citizenCount, applicationCount)
	}
	if rows := hallRows(HallSize); len(rows) != 1 || rows[0].Held != 3 {
		t.Fatalf("hall: %v", hall)
	}
}

// T24: identity policy. Direct user calls and the signer's own MsgRun are
// accepted and attributed to the signer; any code realm in between is refused.
func TestT24CallerPolicy(cur realm, t *testing.T) {
	freshBureau(julyTime)
	// The signer's own ephemeral run package carries the signer's address.
	runPath := "gno.land/e/" + s(alice) + "/run"
	testing.SetRealm(runtime.NewRealm(alice, runPath))
	got := Apply(cross(cur), "grass")
	expectEq(t, "msgrun apply", "REJECTED:PRIOR_REJECTION_REQUIRED notice=1 case="+refOf(alice, "grass")+" appeals_left=8", got)
	if getApplication(permitGrass, alice) == nil {
		t.Fatalf("MsgRun action must be attributed to the signer")
	}
	before := dumpState()
	for _, path := range []string{
		"gno.land/r/evil/proxy",
		"gno.land/r/evil/e/" + s(alice) + "/run", // a realm path that merely looks like a run path
		"gno.land/r/g15qx5d5gj0ts0ydtrhnehakfc7jvymfawlga3c6/grassclub/v2",
	} {
		testing.SetRealm(testing.NewCodeRealm(path))
		expectEq(t, "apply via "+path, "ERROR:USER_SIGNATURE_REQUIRED", Apply(cross(cur), "grass"))
		expectEq(t, "appeal via "+path, "ERROR:USER_SIGNATURE_REQUIRED", Appeal(cross(cur), "grass", "FORM-404", "OUTDOORS", ""))
		expectEq(t, "offer via "+path, "ERROR:USER_SIGNATURE_REQUIRED", OfferPoolWitness(cross(cur), "grass", 1))
	}
	expectUnchanged(t, "code realm callers", before)
}

// ---------------------------------------------------------------------------
// Case Reference: per-citizen answers (§1).

func TestTwoCitizensDiffer(cur realm, t *testing.T) {
	freshBureau(julyTime)
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "grass")
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "grass")
	fa, da := answers(alice, "grass")
	fb, db := answers(bob, "grass")
	if refOf(alice, "grass") == refOf(bob, "grass") {
		t.Fatalf("same Case Reference for two citizens")
	}
	// The fixtures (alice, bob, height 5000) are chosen so that both the
	// form and the declaration differ.
	if fa == fb || da == db {
		t.Fatalf("fixtures give overlapping answers: %s %s / %s %s", fa, da, fb, db)
	}
}

func TestBorrowedPaperwork(cur realm, t *testing.T) {
	freshBureau(julyTime)
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "grass")
	testing.SetRealm(testing.NewUserRealm(charlie))
	Apply(cross(cur), "grass")
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "grass")
	testing.SetRealm(testing.NewUserRealm(charlie))
	AuthorizeWitness(cross(cur), "grass", s(alice))
	fa, da := answers(alice, "grass")
	fb, db := answers(bob, "grass")
	testing.SetRealm(testing.NewUserRealm(alice))
	expectEq(t, "borrowed form", "REJECTED:BORROWED_PAPERWORK notice=4 appeals_left=7", Appeal(cross(cur), "grass", fb, da, s(charlie)))
	if o := mustOutcome(t, 4); lawOf(o) != "§1" || o.Reason != ReasonBorrowedPaperwork {
		t.Fatalf("bad outcome %s", encodeOutcome(o))
	}
	// A borrowed declaration is simply wrong.
	expectEq(t, "borrowed declaration", "REJECTED:WRONG_DECLARATION notice=5 appeals_left=6", Appeal(cross(cur), "grass", fa, db, s(charlie)))
	expectEq(t, "own answers", "APPROVED:B404-V2-GRASS-1 notice=6", Appeal(cross(cur), "grass", fa, da, s(charlie)))
}

// ---------------------------------------------------------------------------
// Grass: the block clock (G-06, D-5).

func TestGrassWinterIntegration(cur realm, t *testing.T) {
	freshBureau(januaryTime)
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "grass")
	OfferPoolWitness(cross(cur), "grass", 1)
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "grass")
	d0 := digit(caseOf(getApplication(permitGrass, alice)), 1)
	_, decl := answers(alice, "grass")
	expectEq(t, "superseded", "REJECTED:SUPERSEDED_FORM notice=3 appeals_left=7", Appeal(cross(cur), "grass", scheduleA[d0], decl, PoolWitness))
	if lawOf(mustOutcome(t, 3)) != "G-06" || PoolSize("grass") != 1 {
		t.Fatalf("superseded form: law or pool wrong")
	}
	expectEq(t, "schedule B", "APPROVED:B404-V2-GRASS-1 notice=4", Appeal(cross(cur), "grass", scheduleB[d0], decl, PoolWitness))
}

func TestGrassSummerIntegration(cur realm, t *testing.T) {
	freshBureau(julyTime)
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "grass")
	OfferPoolWitness(cross(cur), "grass", 1)
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "grass")
	d0 := digit(caseOf(getApplication(permitGrass, alice)), 1)
	_, decl := answers(alice, "grass")
	expectEq(t, "winter form in July", "REJECTED:BORROWED_PAPERWORK notice=3 appeals_left=7", Appeal(cross(cur), "grass", scheduleB[d0], decl, PoolWitness))
	expectEq(t, "schedule A", "APPROVED:B404-V2-GRASS-1 notice=4", Appeal(cross(cur), "grass", scheduleA[d0], decl, PoolWitness))
}

// ---------------------------------------------------------------------------
// Busy: the block-height window and Lunch (B-03, B-06, B-07).

// busyLunch is the Shift during which a busy file's department is at Lunch.
func busyLunch(app *application) int { return digit(caseOf(app), 7) }

func TestBusyCurrentShiftAccepted(cur realm, t *testing.T) {
	freshBureau(julyTime)
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "busy")
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "busy")
	testing.SetRealm(testing.NewUserRealm(bob))
	AuthorizeWitness(cross(cur), "busy", s(alice))
	testing.SetRealm(testing.NewUserRealm(alice))
	readyHeight(alice, "busy")
	f, _ := answers(alice, "busy")
	shift := shiftAt(runtime.ChainHeight())
	expectEq(t, "current shift", "APPROVED:B404-V2-BUSY-1 notice=3", Appeal(cross(cur), "busy", f, scheduleR[shift], s(bob)))
}

func TestBusyPreviousShiftAccepted(cur realm, t *testing.T) {
	freshBureau(julyTime)
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "busy")
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "busy")
	testing.SetRealm(testing.NewUserRealm(bob))
	AuthorizeWitness(cross(cur), "busy", s(alice))
	testing.SetRealm(testing.NewUserRealm(alice))
	readyHeight(alice, "busy")
	f, _ := answers(alice, "busy")
	prev := (shiftAt(runtime.ChainHeight()) + 9) % 10
	expectEq(t, "previous shift", "APPROVED:B404-V2-BUSY-1 notice=3", Appeal(cross(cur), "busy", f, scheduleR[prev], s(bob)))
}

func TestBusyStaleShift(cur realm, t *testing.T) {
	freshBureau(julyTime)
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "busy")
	readyHeight(alice, "busy")
	f, _ := answers(alice, "busy")
	shift := shiftAt(runtime.ChainHeight())
	for i, k := range []int{2, 5, 8} {
		got := Appeal(cross(cur), "busy", f, scheduleR[(shift+10-k)%10], "")
		expectEq(t, "stale "+itoa(k), "REJECTED:STALE_SHIFT notice="+itoa(i+2)+" appeals_left="+itoa(7-i), got)
	}
	// The next shift is not accepted early either.
	expectPrefix(t, "next shift", "REJECTED:STALE_SHIFT", Appeal(cross(cur), "busy", f, scheduleR[(shift+1)%10], ""))
	expectPrefix(t, "not on the roster", "REJECTED:WRONG_DECLARATION", Appeal(cross(cur), "busy", f, "BUSY", ""))
	if lawOf(mustOutcome(t, 2)) != "B-03" {
		t.Fatalf("stale shift law")
	}
}

func TestBusyLunchIsErrorAndNotCounted(cur realm, t *testing.T) {
	freshBureau(julyTime)
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "busy")
	OfferPoolWitness(cross(cur), "busy", 1)
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "busy")
	lunch := busyLunch(getApplication(permitBusy, alice))
	h := runtime.ChainHeight()
	if shiftAt(h) != lunch {
		h = nextHeightWithShift(h, lunch)
	}
	testing.SetHeight(h + 42)
	f, d := answers(alice, "busy")
	before := dumpState()
	want := "ERROR:OFFICE_CLOSED_FOR_LUNCH reopens_at=" + i64toa(nextShiftStart(h))
	expectEq(t, "lunch", want, Appeal(cross(cur), "busy", f, d, PoolWitness))
	expectEq(t, "lunch wrong answers", want, Appeal(cross(cur), "busy", "X", "Y", ""))
	expectEq(t, "lunch preview", want, PreviewAppeal(s(alice), "busy", f, d, PoolWitness))
	expectUnchanged(t, "lunch", before)
	if GetAppealsRemaining(s(alice), "busy") != MaxAppeals {
		t.Fatalf("lunch must not use an appeal")
	}
	// The next hundred blocks, the office is open again.
	testing.SetHeight(nextShiftStart(h))
	f, d = answers(alice, "busy")
	expectEq(t, "after lunch", "APPROVED:B404-V2-BUSY-1 notice=3", Appeal(cross(cur), "busy", f, d, PoolWitness))
}

// ---------------------------------------------------------------------------
// Forms: self-reference (F-02, F-03).

func TestFormsSelfDoubt(cur realm, t *testing.T) {
	freshBureau(julyTime)
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "forms")
	f, d := answers(alice, "forms")
	word := f[len("FORM-"):strings.LastIndexByte(f, '-')]
	wrong := "FORM-" + word + "-99"
	got := Appeal(cross(cur), "forms", wrong, d, "")
	expectEq(t, "self doubt", "REJECTED:SELF_DOUBT notice=2 appeals_left=7 claimed=99 actual="+itoa(len(wrong)), got)
	if lawOf(mustOutcome(t, 2)) != "F-02" {
		t.Fatalf("self doubt law")
	}
	// The claimed number appears only in the return value: no typed text
	// is stored.
	expectNotContains(t, "stored state", dumpState(), "|99|")
	expectPrefix(t, "right form, appeal two", "REJECTED:OFF_BY_ONE", Appeal(cross(cur), "forms", f, "ONE", ""))
}

func TestFormsDeclarationCountsThisAppeal(cur realm, t *testing.T) {
	freshBureau(julyTime)
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "forms")
	OfferPoolWitness(cross(cur), "forms", 1)
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "forms")
	f, _ := answers(alice, "forms")
	// Appeal 1 needs ONE: with no witness it fails on the witness only.
	expectEq(t, "one", "REJECTED:MISSING_WITNESS notice=3 appeals_left=7", Appeal(cross(cur), "forms", f, "ONE", ""))
	// Appeal 2 needs TWO.
	expectEq(t, "one again", "REJECTED:OFF_BY_ONE notice=4 appeals_left=6", Appeal(cross(cur), "forms", f, "ONE", PoolWitness))
	expectEq(t, "four at three", "REJECTED:OFF_BY_ONE notice=5 appeals_left=5", Appeal(cross(cur), "forms", f, "FOUR", PoolWitness))
	expectEq(t, "two at four", "REJECTED:WRONG_DECLARATION notice=6 appeals_left=4", Appeal(cross(cur), "forms", f, "TWO", PoolWitness))
	if lawOf(mustOutcome(t, 4)) != "F-03" || PoolSize("forms") != 1 {
		t.Fatalf("off by one law or pool")
	}
	expectEq(t, "five", "APPROVED:B404-V2-FORMS-1 notice=7", Appeal(cross(cur), "forms", f, "FIVE", PoolWitness))
}

// ---------------------------------------------------------------------------
// Weekly permits: opening dates, procrastinate and exit.

func TestWeeklyNotYetOpen(cur realm, t *testing.T) {
	freshBureau(beforeWeek1)
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "grass")
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "grass")
	before := dumpState()
	for _, id := range []string{"procrastinate", "exit"} {
		p, _, _ := lookupPermit(id)
		want := "ERROR:NOT_YET_OPEN opens_at=" + i64toa(p.OpensAt)
		expectEq(t, "apply "+id, want, Apply(cross(cur), id))
		expectEq(t, "appeal "+id, want, Appeal(cross(cur), id, "FORM-SNOOZE", "MONDAY", PoolWitness))
		expectEq(t, "preview "+id, want, PreviewAppeal(s(alice), id, "FORM-SNOOZE", "MONDAY", PoolWitness))
		expectEq(t, "offer "+id, want, OfferPoolWitness(cross(cur), id, 5))
		expectEq(t, "revoke pool "+id, want, RevokePoolWitness(cross(cur), id))
		expectEq(t, "authorize "+id, want, AuthorizeWitness(cross(cur), id, s(bob)))
		expectEq(t, "revoke "+id, want, RevokeWitness(cross(cur), id, s(bob)))
		expectEq(t, "reopen "+id, want, ReopenFile(cross(cur), id))
	}
	expectUnchanged(t, "not yet open", before)

	// At its opening time procrastinate opens; exit does not.
	p, _, _ := lookupPermit("procrastinate")
	ctx := testing.GetContext()
	ctx.Time = time.Unix(p.OpensAt, 0)
	testing.SetContext(ctx)
	testing.SetRealm(testing.NewUserRealm(alice))
	expectPrefix(t, "procrastinate opens", "REJECTED:PRIOR_REJECTION_REQUIRED notice=3 case=P-", Apply(cross(cur), "procrastinate"))
	expectPrefix(t, "exit still closed", "ERROR:NOT_YET_OPEN", Apply(cross(cur), "exit"))
}

func TestProcrastinateTooEarly(cur realm, t *testing.T) {
	freshBureau(afterWeek2)
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "procrastinate")
	OfferPoolWitness(cross(cur), "procrastinate", 1)
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "procrastinate")
	f, d := answers(alice, "procrastinate")
	before := dumpState()
	want := "ERROR:TOO_EARLY earliest=" + i64toa(baseHeight+MinimumDelayBlocks)
	expectEq(t, "at once", want, Appeal(cross(cur), "procrastinate", f, d, PoolWitness))
	testing.SetHeight(baseHeight + MinimumDelayBlocks - 1)
	expectEq(t, "one block early", want, Appeal(cross(cur), "procrastinate", f, d, PoolWitness))
	expectEq(t, "preview", want, PreviewAppeal(s(alice), "procrastinate", f, d, PoolWitness))
	expectUnchanged(t, "too early", before)
}

func TestProcrastinateOnlyAtLunch(cur realm, t *testing.T) {
	freshBureau(afterWeek2)
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "procrastinate")
	OfferPoolWitness(cross(cur), "procrastinate", 1)
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "procrastinate")
	lunch := digit(caseOf(getApplication(permitProcrastinate, alice)), 7)
	h := int64(baseHeight + MinimumDelayBlocks)
	if shiftAt(h) == lunch {
		h = nextShiftStart(h)
	}
	testing.SetHeight(h)
	f, d := answers(alice, "procrastinate")
	before := dumpState()
	opens := nextHeightWithShift(h, lunch)
	expectEq(t, "office open", "ERROR:OFFICE_OPEN opens_at="+i64toa(opens), Appeal(cross(cur), "procrastinate", f, d, PoolWitness))
	expectUnchanged(t, "office open", before)
	testing.SetHeight(opens)
	expectEq(t, "at lunch", "APPROVED:B404-V2-LATER-1 notice=3", Appeal(cross(cur), "procrastinate", f, d, PoolWitness))
	if lawOf(mustOutcome(t, 3)) != "P-07" {
		t.Fatalf("issuance law")
	}
}

func TestProcrastinateErratum(cur realm, t *testing.T) {
	freshBureau(afterWeek2)
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "procrastinate")
	OfferPoolWitness(cross(cur), "procrastinate", 1)
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "procrastinate")
	readyHeight(alice, "procrastinate")
	f, _ := answers(alice, "procrastinate")
	expectEq(t, "as printed", "REJECTED:UNCORRECTED_TEXT notice=3 appeals_left=7", Appeal(cross(cur), "procrastinate", f, "TOMORROW", PoolWitness))
	if lawOf(mustOutcome(t, 3)) != "P-05" || PoolSize("procrastinate") != 1 {
		t.Fatalf("erratum law or pool")
	}
	expectEq(t, "erratum", "APPROVED:B404-V2-LATER-1 notice=4", Appeal(cross(cur), "procrastinate", f, "MONDAY", PoolWitness))
}

func TestExitPrerequisites(cur realm, t *testing.T) {
	freshBureau(afterWeek2)
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "exit")
	OfferPoolWitness(cross(cur), "exit", 1)
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "exit")
	f, d := answers(alice, "exit")
	before := dumpState()
	expectEq(t, "held 0", "ERROR:PREREQUISITES_MISSING held=0", Appeal(cross(cur), "exit", f, d, PoolWitness))
	expectEq(t, "preview held 0", "ERROR:PREREQUISITES_MISSING held=0", PreviewAppeal(s(alice), "exit", f, d, PoolWitness))
	expectUnchanged(t, "held 0", before)

	approve(cur, t, alice, bob, "grass")
	approve(cur, t, alice, bob, "opinion")
	testing.SetRealm(testing.NewUserRealm(alice))
	f, d = answers(alice, "exit")
	before = dumpState()
	expectEq(t, "held 2", "ERROR:PREREQUISITES_MISSING held=2", Appeal(cross(cur), "exit", f, d, PoolWitness))
	expectUnchanged(t, "held 2", before)

	approve(cur, t, alice, bob, "forms")
	testing.SetRealm(testing.NewUserRealm(alice))
	f, d = answers(alice, "exit")
	expectPrefix(t, "held 3, wrong form", "REJECTED:WRONG_FORM", Appeal(cross(cur), "exit", "EXIT", d, PoolWitness))
	expectPrefix(t, "held 3", "APPROVED:B404-V2-EXIT-1", Appeal(cross(cur), "exit", f, d, PoolWitness))
	if rows := hallRows(1); len(rows) != 1 || rows[0].Address != alice || rows[0].Held != 4 {
		t.Fatalf("hall: %v", hall)
	}
}

func TestExitFormFromGrassCredential(cur realm, t *testing.T) {
	freshBureau(afterWeek2)
	// Charlie takes Grass credential 1, so Alice's is number 2.
	approve(cur, t, charlie, bob, "grass")
	for _, id := range []string{"opinion", "busy", "forms"} {
		approve(cur, t, alice, bob, id)
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "exit")
	OfferPoolWitness(cross(cur), "exit", 2)
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "exit")
	_, d := answers(alice, "exit")
	// Three permits but no Permit to Touch Grass: no form can be right.
	expectPrefix(t, "no grass", "REJECTED:WRONG_FORM", Appeal(cross(cur), "exit", "EXIT-V2-GRASS-1", d, PoolWitness))
	approve(cur, t, alice, bob, "grass")
	expectEq(t, "grass id", "B404-V2-GRASS-2", GetCredentialID(s(alice), "grass"))
	testing.SetRealm(testing.NewUserRealm(alice))
	_, d = answers(alice, "exit")
	expectPrefix(t, "someone else's", "REJECTED:WRONG_FORM", Appeal(cross(cur), "exit", "EXIT-V2-GRASS-1", d, PoolWitness))
	expectPrefix(t, "unreplaced", "REJECTED:WRONG_FORM", Appeal(cross(cur), "exit", "B404-V2-GRASS-2", d, PoolWitness))
	expectPrefix(t, "x-03", "APPROVED:B404-V2-EXIT-1", Appeal(cross(cur), "exit", "EXIT-V2-GRASS-2", d, PoolWitness))
}

func TestExitMoodDigitSum(cur realm, t *testing.T) {
	freshBureau(afterWeek2)
	for _, id := range []string{"grass", "opinion", "busy"} {
		approve(cur, t, alice, bob, id)
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "exit")
	OfferPoolWitness(cross(cur), "exit", 1)
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "exit")
	f, _ := answers(alice, "exit")
	mood := scheduleX[digitSum(caseOf(getApplication(permitExit, alice)))%10]
	other := scheduleX[(digitSum(caseOf(getApplication(permitExit, alice)))+1)%10]
	expectPrefix(t, "other mood", "REJECTED:WRONG_DECLARATION", Appeal(cross(cur), "exit", f, other, PoolWitness))
	expectPrefix(t, "mood", "APPROVED:B404-V2-EXIT-1", Appeal(cross(cur), "exit", f, mood, PoolWitness))
}

// ---------------------------------------------------------------------------
// Reopen (§8).

func TestReopenAfterCoolingOff(cur realm, t *testing.T) {
	freshBureau(julyTime)
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "grass")
	OfferPoolWitness(cross(cur), "grass", 1)
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "grass")
	oldRef := refOf(alice, "grass")
	before := dumpState()
	expectEq(t, "appeals remaining", "ERROR:APPEALS_REMAINING appeals_left=8", ReopenFile(cross(cur), "grass"))
	expectUnchanged(t, "appeals remaining", before)
	for i := 0; i < MaxAppeals; i++ {
		testing.SkipHeights(1)
		testing.SetRealm(testing.NewUserRealm(alice))
		Appeal(cross(cur), "grass", "WRONG", "WRONG", PoolWitness)
	}
	last := runtime.ChainHeight()
	before = dumpState()
	expectEq(t, "cooling off", "ERROR:COOLING_OFF reopens_at="+i64toa(last+CoolingOffBlocks), ReopenFile(cross(cur), "grass"))
	testing.SetHeight(last + CoolingOffBlocks - 1)
	expectEq(t, "one block early", "ERROR:COOLING_OFF reopens_at="+i64toa(last+CoolingOffBlocks), ReopenFile(cross(cur), "grass"))
	expectUnchanged(t, "cooling off", before)

	testing.SetHeight(last + CoolingOffBlocks)
	got := ReopenFile(cross(cur), "grass")
	newRef := refOf(alice, "grass")
	expectEq(t, "reopened", "REOPENED notice=11 case="+newRef+" appeals_left=8", got)
	if newRef == oldRef {
		t.Fatalf("the Case Reference must change")
	}
	app := getApplication(permitGrass, alice)
	if app.Appeals != 0 || app.Reopened != 1 || app.ApplyHeight != last+CoolingOffBlocks || reopenCount != 1 ||
		GetAppealsRemaining(s(alice), "grass") != MaxAppeals || app.FirstNotice != 2 {
		t.Fatalf("bad reopened file:\n%s", dumpState())
	}
	o := mustOutcome(t, 11)
	if o.Status() != StatusReopened || o.Action() != ActionReopen || lawOf(o) != "§8" || o.CaseHeight != last+CoolingOffBlocks {
		t.Fatalf("bad reopen outcome %s", encodeOutcome(o))
	}
	if rejectionCount != 10 {
		t.Fatalf("a reopening is not a rejection: %d", rejectionCount)
	}
	expectEq(t, "apply after reopen", "ALREADY_APPLIED:REJECTED notice=2 case="+newRef+" appeals_left=8", Apply(cross(cur), "grass"))

	// The old answers no longer count; the new ones do, on the first try.
	f, d := answers(alice, "grass")
	expectEq(t, "new answers", "APPROVED:B404-V2-GRASS-1 notice=12", Appeal(cross(cur), "grass", f, d, PoolWitness))
	if a := getApplication(permitGrass, alice); !a.CleanAppeal || !a.CredViaPool {
		t.Fatalf("approved on the first appeal after reopening")
	}
	if b := citizenBadges(alice); len(b) != 2 || b[0] != "Clean Record" || b[1] != "Frequent Filer" {
		t.Fatalf("badges: %v", b)
	}
}
