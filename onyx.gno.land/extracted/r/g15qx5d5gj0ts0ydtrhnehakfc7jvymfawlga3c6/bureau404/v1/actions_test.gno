package bureau404

import (
	"chain/runtime"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
)

// T01: a first valid Apply is rejected under X-01 and recorded once.
func TestT01FirstApply(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	expectEq(t, "apply", "REJECTED:PRIOR_REJECTION_REQUIRED notice=1 appeals_left=8", Apply(cross(cur), "grass"))
	expectEq(t, "status", StatusRejected, GetApplicationStatus(s(alice), "grass"))
	if outcomeCount != 1 || rejectionCount != 1 || applicationCount != 1 || citizenCount != 1 {
		t.Fatalf("counters: out=%d rej=%d apps=%d cit=%d", outcomeCount, rejectionCount, applicationCount, citizenCount)
	}
	o := mustOutcome(t, 1)
	if o.Applicant != alice || o.Reason != ReasonPriorRejection || lawOf(o) != "G-01" || o.Action() != ActionApply || o.Status() != StatusRejected {
		t.Fatalf("bad outcome: %s", encodeOutcome(o))
	}
	if HasPermit(s(alice), "grass") {
		t.Fatalf("rejection must not grant a permit")
	}
}

// T02: applying again is idempotent.
func TestT02RepeatApply(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "grass")
	before := dumpState()
	expectEq(t, "repeat", "ALREADY_APPLIED:REJECTED notice=1 appeals_left=8", Apply(cross(cur), "grass"))
	expectUnchanged(t, "repeat apply", before)
}

// T03: unknown permits and malformed arguments change nothing.
func TestT03UnknownAndMalformed(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "grass")
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "grass")
	before := dumpState()

	for _, id := range []string{"", "nope", "GRASS", "grass ", "grass/x", strings.Repeat("g", 300)} {
		expectEq(t, "apply "+id, "ERROR:UNKNOWN_PERMIT", Apply(cross(cur), id))
		expectEq(t, "authorize "+id, "ERROR:UNKNOWN_PERMIT", AuthorizeWitness(cross(cur), id, s(bob)))
		expectEq(t, "revoke "+id, "ERROR:UNKNOWN_PERMIT", RevokeWitness(cross(cur), id, s(bob)))
		expectEq(t, "appeal "+id, "ERROR:UNKNOWN_PERMIT", Appeal(cross(cur), id, "FORM-404", "OUTDOORS", s(bob)))
	}
	upper := strings.ToUpper(s(bob))
	for _, bad := range []string{"", "bob", "g1", upper, s(bob) + "x", "g1zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz", "[x](javascript:alert(1))"} {
		expectEq(t, "authorize "+bad, "ERROR:MALFORMED_APPLICANT", AuthorizeWitness(cross(cur), "grass", bad))
		expectEq(t, "revoke "+bad, "ERROR:MALFORMED_APPLICANT", RevokeWitness(cross(cur), "grass", bad))
		if bad != "" {
			expectEq(t, "appeal witness "+bad, "ERROR:MALFORMED_WITNESS", Appeal(cross(cur), "grass", "FORM-404", "OUTDOORS", bad))
		}
	}
	expectEq(t, "long form", "ERROR:MALFORMED_FORM", Appeal(cross(cur), "grass", strings.Repeat("F", 33), "OUTDOORS", s(bob)))
	expectEq(t, "control form", "ERROR:MALFORMED_FORM", Appeal(cross(cur), "grass", "FORM-404\n", "OUTDOORS", s(bob)))
	expectEq(t, "unicode decl", "ERROR:MALFORMED_DECLARATION", Appeal(cross(cur), "grass", "FORM-404", "OUTDOORS™", s(bob)))
	expectEq(t, "long decl", "ERROR:MALFORMED_DECLARATION", Appeal(cross(cur), "grass", "FORM-404", strings.Repeat("D", 33), s(bob)))
	expectUnchanged(t, "malformed calls", before)
}

// T04: appealing before applying records nothing and grants nothing.
func TestT04AppealBeforeApply(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "grass")
	before := dumpState()
	testing.SetRealm(testing.NewUserRealm(alice))
	expectEq(t, "appeal", "ERROR:NOT_APPLIED", Appeal(cross(cur), "grass", "FORM-404", "OUTDOORS", s(bob)))
	expectEq(t, "authorize by non-applicant", "ERROR:WITNESS_NOT_REJECTED", AuthorizeWitness(cross(cur), "grass", s(bob)))
	expectUnchanged(t, "appeal before apply", before)
	if HasPermit(s(alice), "grass") || GetApplicationStatus(s(alice), "grass") != StatusNotApplied {
		t.Fatalf("no state expected for alice")
	}
}

// T05: a wrong form is recorded and counts as an appeal.
func TestT05WrongForm(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "grass")
	expectEq(t, "wrong form", "REJECTED:WRONG_FORM notice=2 appeals_left=7", Appeal(cross(cur), "grass", "FORM-1", "OUTDOORS", ""))
	app := getApplication(0, alice)
	if app.Appeals != 1 || len(app.Notices) != 2 || lawOf(mustOutcome(t, 2)) != "G-02" || rejectionCount != 2 {
		t.Fatalf("appeals=%d notices=%d", app.Appeals, len(app.Notices))
	}
	// Case sensitivity: the lowercase form is wrong.
	expectEq(t, "lowercase form", "REJECTED:WRONG_FORM notice=3 appeals_left=6", Appeal(cross(cur), "grass", "form-404", "OUTDOORS", ""))
}

// T06: a wrong declaration is recorded and counts as an appeal.
func TestT06WrongDeclaration(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "grass")
	expectEq(t, "wrong decl", "REJECTED:WRONG_DECLARATION notice=2 appeals_left=7", Appeal(cross(cur), "grass", "FORM-404", "INDOORS", ""))
	if getApplication(0, alice).Appeals != 1 || lawOf(mustOutcome(t, 2)) != "G-03" {
		t.Fatalf("wrong declaration not recorded")
	}
}

// T07: correct answers without a consenting witness are rejected.
func TestT07MissingWitnessConsent(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "grass")
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "grass")
	expectEq(t, "no witness", "REJECTED:MISSING_WITNESS notice=3 appeals_left=7", Appeal(cross(cur), "grass", "FORM-404", "OUTDOORS", ""))
	expectEq(t, "no consent", "REJECTED:NO_WITNESS_CONSENT notice=4 appeals_left=6", Appeal(cross(cur), "grass", "FORM-404", "OUTDOORS", s(bob)))
	if HasPermit(s(alice), "grass") || issuedCount != 0 || lawOf(mustOutcome(t, 4)) != "G-04" {
		t.Fatalf("no credential expected")
	}
}

// T08: nobody can witness for themselves.
func TestT08SelfWitness(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "grass")
	before := dumpState()
	expectEq(t, "self authorize", "ERROR:SELF_WITNESS", AuthorizeWitness(cross(cur), "grass", s(alice)))
	expectUnchanged(t, "self authorize", before)
	expectEq(t, "self appeal", "REJECTED:SELF_WITNESS notice=2 appeals_left=7", Appeal(cross(cur), "grass", "FORM-404", "OUTDOORS", s(alice)))
	if HasPermit(s(alice), "grass") || len(getApplication(0, alice).Given) != 0 || consentCount != 0 {
		t.Fatalf("self witness must not create consent or credential")
	}
}

// T09: a witness who was never rejected can neither authorize nor be named.
func TestT09WitnessWithoutRejection(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "grass")
	before := dumpState()
	testing.SetRealm(testing.NewUserRealm(charlie))
	expectEq(t, "authorize", "ERROR:WITNESS_NOT_REJECTED", AuthorizeWitness(cross(cur), "grass", s(alice)))
	expectUnchanged(t, "unrejected witness", before)
	testing.SetRealm(testing.NewUserRealm(alice))
	expectEq(t, "appeal", "REJECTED:WITNESS_NOT_REJECTED notice=2 appeals_left=7", Appeal(cross(cur), "grass", "FORM-404", "OUTDOORS", s(charlie)))
}

// T10: a rejection for one permit does not qualify a witness for another.
func TestT10WitnessDifferentPermit(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "grass")
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "opinion")
	before := dumpState()
	expectEq(t, "cross-permit authorize", "ERROR:WITNESS_NOT_REJECTED", AuthorizeWitness(cross(cur), "grass", s(alice)))
	expectEq(t, "applicant not rejected for opinion", "ERROR:APPLICANT_NOT_REJECTED", AuthorizeWitness(cross(cur), "opinion", s(alice)))
	expectUnchanged(t, "cross-permit", before)
	testing.SetRealm(testing.NewUserRealm(alice))
	expectEq(t, "appeal", "REJECTED:WITNESS_NOT_REJECTED notice=3 appeals_left=7", Appeal(cross(cur), "grass", "FORM-404", "OUTDOORS", s(bob)))
}

// T11: correct answers and an authorized witness issue exactly one credential.
func TestT11Approval(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "grass")
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "grass")
	expectEq(t, "authorize", "AUTHORIZED permit=grass applicant="+s(alice)+" slots_left=19", AuthorizeWitness(cross(cur), "grass", s(alice)))
	if consentOf(0, alice, bob) != consentActive {
		t.Fatalf("consent should be active")
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	expectEq(t, "appeal", "APPROVED:B404-V1-GRASS-1 notice=3", Appeal(cross(cur), "grass", "FORM-404", "OUTDOORS", s(bob)))

	if consentOf(0, alice, bob) != consentUsed {
		t.Fatalf("consent must be used up")
	}
	if !HasPermit(s(alice), "grass") || GetCredentialID(s(alice), "grass") != "B404-V1-GRASS-1" ||
		GetApplicationStatus(s(alice), "grass") != StatusApproved || GetCredentialHolder("B404-V1-GRASS-1") != s(alice) {
		t.Fatalf("queries disagree with issuance")
	}
	app, idx := lookupCredential("B404-V1-GRASS-1")
	if app == nil || idx != 0 || app.Applicant != alice || app.CredWitness != bob || app.CredSeq != 1 || app.PermitID != "grass" || app.CredNotice != 3 {
		t.Fatalf("bad credential record:\n%s", dumpState())
	}
	if o := mustOutcome(t, 3); o.Status() != StatusApproved || o.Witness != bob || credentialOf(o) != "B404-V1-GRASS-1" {
		t.Fatalf("bad approval outcome %s", encodeOutcome(o))
	}
	if issuedCount != 1 || permitIssued[0] != 1 || rejectionCount != 2 || outcomeCount != 3 {
		t.Fatalf("counters issued=%d rej=%d out=%d", issuedCount, rejectionCount, outcomeCount)
	}
	if HasPermit(s(bob), "grass") {
		t.Fatalf("the witness gets nothing")
	}
	if getApplication(0, alice).Appeals != 1 || GetAppealsRemaining(s(alice), "grass") != 0 {
		t.Fatalf("appeal accounting")
	}
}

// T12: a repeated successful appeal returns the same credential and changes nothing.
func TestT12RepeatSuccessfulAppeal(cur realm, t *testing.T) {
	resetState()
	approve(cur, t, alice, bob, "grass")
	before := dumpState()
	testing.SetRealm(testing.NewUserRealm(alice))
	expectEq(t, "repeat appeal", "ALREADY_ISSUED:B404-V1-GRASS-1", Appeal(cross(cur), "grass", "FORM-404", "OUTDOORS", s(bob)))
	expectEq(t, "wrong answers after approval", "ALREADY_ISSUED:B404-V1-GRASS-1", Appeal(cross(cur), "grass", "x", "y", ""))
	expectEq(t, "apply after approval", "ALREADY_ISSUED:B404-V1-GRASS-1", Apply(cross(cur), "grass"))
	testing.SetRealm(testing.NewUserRealm(bob))
	expectEq(t, "authorize approved applicant", "ERROR:APPLICANT_ALREADY_APPROVED", AuthorizeWitness(cross(cur), "grass", s(alice)))
	expectUnchanged(t, "after approval", before)
}

// T13: a revoked consent cannot approve and is not consumed; it can be reactivated.
func TestT13RevokedConsent(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "grass")
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "grass")
	AuthorizeWitness(cross(cur), "grass", s(alice))
	expectEq(t, "revoke", "REVOKED permit=grass applicant="+s(alice), RevokeWitness(cross(cur), "grass", s(alice)))
	expectEq(t, "revoke again", "REVOKED:ALREADY permit=grass applicant="+s(alice), RevokeWitness(cross(cur), "grass", s(alice)))

	testing.SetRealm(testing.NewUserRealm(alice))
	expectEq(t, "appeal", "REJECTED:WITNESS_CONSENT_REVOKED notice=3 appeals_left=7", Appeal(cross(cur), "grass", "FORM-404", "OUTDOORS", s(bob)))
	if consentOf(0, alice, bob) != consentRevoked || HasPermit(s(alice), "grass") {
		t.Fatalf("revoked consent must not be used up or grant anything")
	}

	testing.SetRealm(testing.NewUserRealm(bob))
	expectEq(t, "reactivate", "AUTHORIZED:REACTIVATED permit=grass applicant="+s(alice), AuthorizeWitness(cross(cur), "grass", s(alice)))
	if len(getApplication(0, bob).Given) != 1 || consentCount != 1 {
		t.Fatalf("reactivation must reuse the same slot")
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	expectEq(t, "appeal", "APPROVED:B404-V1-GRASS-1 notice=4", Appeal(cross(cur), "grass", "FORM-404", "OUTDOORS", s(bob)))
}

// T14: only the witness can revoke; used consents cannot be revoked or reissued;
// a realm in the middle cannot act for anyone.
func TestT14UnauthorizedRevocationAndSpoofing(cur realm, t *testing.T) {
	resetState()
	for _, a := range []address{alice, bob, charlie} {
		testing.SetRealm(testing.NewUserRealm(a))
		Apply(cross(cur), "grass")
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	AuthorizeWitness(cross(cur), "grass", s(alice))
	before := dumpState()

	// Charlie tries to revoke Bob's consent for Alice: he has no consent of his own.
	testing.SetRealm(testing.NewUserRealm(charlie))
	expectEq(t, "charlie revokes", "ERROR:NO_CONSENT", RevokeWitness(cross(cur), "grass", s(alice)))
	// Alice tries to revoke the consent she received: only the witness can.
	testing.SetRealm(testing.NewUserRealm(alice))
	expectEq(t, "applicant revokes", "ERROR:NO_CONSENT", RevokeWitness(cross(cur), "grass", s(bob)))
	expectUnchanged(t, "unauthorized revocation", before)
	if consentOf(0, alice, bob) != consentActive {
		t.Fatalf("bob's consent must still be active")
	}

	// A code realm relaying calls is refused for every action.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/proxy"))
	expectEq(t, "proxy apply", "ERROR:USER_SIGNATURE_REQUIRED", Apply(cross(cur), "grass"))
	expectEq(t, "proxy authorize", "ERROR:USER_SIGNATURE_REQUIRED", AuthorizeWitness(cross(cur), "grass", s(alice)))
	expectEq(t, "proxy revoke", "ERROR:USER_SIGNATURE_REQUIRED", RevokeWitness(cross(cur), "grass", s(alice)))
	expectEq(t, "proxy appeal", "ERROR:USER_SIGNATURE_REQUIRED", Appeal(cross(cur), "grass", "FORM-404", "OUTDOORS", s(bob)))
	expectUnchanged(t, "proxy calls", before)

	// Once used, a consent cannot be revoked or reissued.
	testing.SetRealm(testing.NewUserRealm(alice))
	expectPrefix(t, "approve", "APPROVED:", Appeal(cross(cur), "grass", "FORM-404", "OUTDOORS", s(bob)))
	testing.SetRealm(testing.NewUserRealm(bob))
	expectEq(t, "revoke used", "ERROR:CONSENT_ALREADY_USED", RevokeWitness(cross(cur), "grass", s(alice)))
}

// T15: at most MaxAppeals appeals per permit; the limit cannot be bypassed.
func TestT15AttemptCap(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "grass")
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "grass")
	for i := 1; i <= MaxAppeals; i++ {
		got := Appeal(cross(cur), "grass", "WRONG", "OUTDOORS", "")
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
	expectEq(t, "over cap", "ERROR:ATTEMPT_LIMIT appeals_left=0", Appeal(cross(cur), "grass", "WRONG", "OUTDOORS", ""))
	expectEq(t, "correct but over cap", "ERROR:ATTEMPT_LIMIT appeals_left=0", Appeal(cross(cur), "grass", "FORM-404", "OUTDOORS", s(bob)))
	expectEq(t, "apply again", "ALREADY_APPLIED:REJECTED notice=2 appeals_left=0", Apply(cross(cur), "grass"))
	expectUnchanged(t, "over cap", before)
	if len(getApplication(0, alice).Notices) != 1+MaxAppeals {
		t.Fatalf("outcome list must stay bounded")
	}
	// The capped citizen can still witness for others.
	testing.SetRealm(testing.NewUserRealm(alice))
	expectPrefix(t, "capped citizen witnesses", "AUTHORIZED ", AuthorizeWitness(cross(cur), "grass", s(bob)))

	// The final allowed appeal may still succeed.
	resetState()
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "grass")
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "grass")
	for i := 1; i < MaxAppeals; i++ {
		Appeal(cross(cur), "grass", "WRONG", "OUTDOORS", "")
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	AuthorizeWitness(cross(cur), "grass", s(alice))
	testing.SetRealm(testing.NewUserRealm(alice))
	expectPrefix(t, "last appeal", "APPROVED:B404-V1-GRASS-1", Appeal(cross(cur), "grass", "FORM-404", "OUTDOORS", s(bob)))
}

// T16: authorizing is idempotent and a witness has MaxWitnessSlots slots.
func TestT16ConsentCap(cur realm, t *testing.T) {
	resetState()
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
	if len(getApplication(0, bob).Given) != MaxWitnessSlots || consentCount != MaxWitnessSlots {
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
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "grass")
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "grass")
	AuthorizeWitness(cross(cur), "grass", s(alice))
	testing.SetRealm(testing.NewUserRealm(alice))
	AuthorizeWitness(cross(cur), "grass", s(bob))
	expectEq(t, "alice", "APPROVED:B404-V1-GRASS-1 notice=3", Appeal(cross(cur), "grass", "FORM-404", "OUTDOORS", s(bob)))
	// Alice, now approved, still qualifies as a witness for Bob.
	testing.SetRealm(testing.NewUserRealm(bob))
	expectEq(t, "bob", "APPROVED:B404-V1-GRASS-2 notice=4", Appeal(cross(cur), "grass", "FORM-404", "OUTDOORS", s(alice)))
	if GetCredentialHolder("B404-V1-GRASS-1") != s(alice) || GetCredentialHolder("B404-V1-GRASS-2") != s(bob) || issuedCount != 2 {
		t.Fatalf("distinct credentials expected")
	}
	// One witness may help several citizens.
	testing.SetRealm(testing.NewUserRealm(charlie))
	Apply(cross(cur), "grass")
	testing.SetRealm(testing.NewUserRealm(alice))
	AuthorizeWitness(cross(cur), "grass", s(charlie))
	testing.SetRealm(testing.NewUserRealm(charlie))
	expectPrefix(t, "charlie", "APPROVED:B404-V1-GRASS-3", Appeal(cross(cur), "grass", "FORM-404", "OUTDOORS", s(alice)))
}

// T18: permits are independent: a grass credential or consent does nothing for opinion.
func TestT18PermitSeparation(cur realm, t *testing.T) {
	resetState()
	approve(cur, t, alice, bob, "grass")
	if HasPermit(s(alice), "opinion") || HasPermit(s(alice), "busy") || GetCredentialID(s(alice), "opinion") != "" {
		t.Fatalf("grass must not grant other permits")
	}
	expectEq(t, "opinion status", StatusNotApplied, GetApplicationStatus(s(alice), "opinion"))
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "opinion")
	// Grass answers do not work for opinion.
	expectEq(t, "grass answers", "REJECTED:WRONG_FORM notice=5 appeals_left=7", Appeal(cross(cur), "opinion", "FORM-404", "OUTDOORS", s(bob)))
	expectEq(t, "witness not rejected for opinion", "REJECTED:WITNESS_NOT_REJECTED notice=6 appeals_left=6", Appeal(cross(cur), "opinion", "FORM-1984", "SUBJECTIVE", s(bob)))
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "opinion")
	testing.SetRealm(testing.NewUserRealm(alice))
	expectEq(t, "grass consent not valid for opinion", "REJECTED:NO_WITNESS_CONSENT notice=8 appeals_left=5", Appeal(cross(cur), "opinion", "FORM-1984", "SUBJECTIVE", s(bob)))
	testing.SetRealm(testing.NewUserRealm(bob))
	AuthorizeWitness(cross(cur), "opinion", s(alice))
	testing.SetRealm(testing.NewUserRealm(alice))
	expectEq(t, "opinion", "APPROVED:B404-V1-OPINION-1 notice=9", Appeal(cross(cur), "opinion", "FORM-1984", "SUBJECTIVE", s(bob)))
	// Third department answers.
	Apply(cross(cur), "busy")
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "busy")
	AuthorizeWitness(cross(cur), "busy", s(alice))
	testing.SetRealm(testing.NewUserRealm(alice))
	expectEq(t, "busy", "APPROVED:B404-V1-BUSY-1 notice=12", Appeal(cross(cur), "busy", "FORM-9TO5", "OCCUPIED", s(bob)))
	if citizenCount != 2 || applicationCount != 6 {
		t.Fatalf("citizens=%d apps=%d", citizenCount, applicationCount)
	}
}

// T24: identity policy. Direct user calls and the signer's own MsgRun are
// accepted and attributed to the signer; any code realm in between is refused.
func TestT24CallerPolicy(cur realm, t *testing.T) {
	resetState()
	// The signer's own ephemeral run package carries the signer's address.
	runPath := "gno.land/e/" + s(alice) + "/run"
	testing.SetRealm(runtime.NewRealm(alice, runPath))
	expectEq(t, "msgrun apply", "REJECTED:PRIOR_REJECTION_REQUIRED notice=1 appeals_left=8", Apply(cross(cur), "grass"))
	if getApplication(0, alice) == nil {
		t.Fatalf("MsgRun action must be attributed to the signer")
	}
	before := dumpState()
	for _, path := range []string{
		"gno.land/r/evil/proxy",
		"gno.land/r/evil/e/" + s(alice) + "/run", // a realm path that merely looks like a run path
		"gno.land/r/g15qx5d5gj0ts0ydtrhnehakfc7jvymfawlga3c6/grassclub/v1",
	} {
		testing.SetRealm(testing.NewCodeRealm(path))
		expectEq(t, "apply via "+path, "ERROR:USER_SIGNATURE_REQUIRED", Apply(cross(cur), "grass"))
		expectEq(t, "appeal via "+path, "ERROR:USER_SIGNATURE_REQUIRED", Appeal(cross(cur), "grass", "FORM-404", "OUTDOORS", ""))
	}
	expectUnchanged(t, "code realm callers", before)
}

// approve runs the full happy path for applicant with witness.
func approve(cur realm, t *testing.T, applicant, witness address, permitID string) string {
	p, _, _ := lookupPermit(permitID)
	testing.SetRealm(testing.NewUserRealm(applicant))
	Apply(cross(cur), permitID)
	testing.SetRealm(testing.NewUserRealm(witness))
	Apply(cross(cur), permitID)
	AuthorizeWitness(cross(cur), permitID, s(applicant))
	testing.SetRealm(testing.NewUserRealm(applicant))
	r := Appeal(cross(cur), permitID, p.Form, p.Declaration, s(witness))
	if !strings.HasPrefix(r, "APPROVED:") {
		t.Fatalf("approve %s: %s", permitID, r)
	}
	return r
}
