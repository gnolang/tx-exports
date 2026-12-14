package bureau404

import (
	"chain"
	"chain/runtime"
	"time"
)

// bureau.gno holds the state-changing entry points of the Bureau, besides
// the Witness Pool's (pool.gno).
//
// Identity policy: every action is attributed to cur.Previous(), the realm
// that crossed into the Bureau, and that realm must be a user. On gno.land
// this is true for a direct MsgCall from a wallet (empty package path) and
// for the signer's own MsgRun script (gno.land/e/<signer>/run, whose address
// is the signer's). Any code realm in between makes cur.Previous() that
// realm, and the action is refused. No function accepts the actor's address
// as an argument.
//
// Return values are fixed tokens. The first space-separated field is the
// result ("STATUS:CODE"), the rest is informational ("key=value"):
//
//	REJECTED:<REASON> notice=<id> [case=<ref>] appeals_left=<n>   rejection recorded
//	APPROVED:<CREDENTIAL_ID> notice=<id>                          credential issued now
//	REOPENED notice=<id> case=<ref> appeals_left=8                file reopened
//	ALREADY_ISSUED:<CREDENTIAL_ID>                                no change
//	ALREADY_APPLIED:REJECTED notice=<id> case=<ref> ...           no change
//	AUTHORIZED[:ALREADY_ACTIVE|:REACTIVATED] ...                  consent recorded
//	REVOKED[:ALREADY] ...                                         consent revoked
//	OFFERED ... / REVOKED count=<n> / REVOKED:NONE                pool (pool.gno)
//	ERROR:<CODE> [key=value]                                      nothing was changed
//
// Expected gameplay failures are returned, never panicked, so a rejection
// is a committed transaction and its notice really exists on chain.

// signer returns the address of the user who signed this action, or false
// if the Bureau was entered through another code realm.
func signer(cur realm) (address, bool) {
	prev := cur.Previous()
	if !prev.IsUser() {
		return "", false
	}
	return prev.Address(), true
}

// blockTime is the block time in unix seconds. Deterministic: every node
// reads the same block header.
func blockTime() int64 {
	return time.Now().Unix()
}

// blockMonth is the month of the block time, UTC, 1 to 12.
func blockMonth() int {
	return int(time.Now().UTC().Month())
}

// notYetOpen is the ERROR token for a department that has not opened.
func notYetOpen(p permitDef) string {
	return "ERROR:NOT_YET_OPEN opens_at=" + i64toa(p.OpensAt)
}

// Apply opens the caller's file for a permit. The first application is
// always rejected under law X-01 and the rejection is recorded, with the
// file's Case Reference. Applying again changes nothing and reports the
// existing status.
func Apply(cur realm, permitID string) string {
	caller, ok := signer(cur)
	if !ok {
		return "ERROR:USER_SIGNATURE_REQUIRED"
	}
	p, idx, ok := lookupPermit(permitID)
	if !ok {
		return "ERROR:UNKNOWN_PERMIT"
	}
	if !isOpen(p, blockTime()) {
		return notYetOpen(p)
	}

	if app := getApplication(idx, caller); app != nil {
		if app.Status == StatusApproved {
			return "ALREADY_ISSUED:" + app.CredentialID
		}
		return "ALREADY_APPLIED:REJECTED notice=" + itoa(app.FirstNotice) +
			" case=" + caseRef(p, caseOf(app)) + " appeals_left=" + itoa(MaxAppeals-app.Appeals)
	}

	if !hasAnyFile(caller) {
		citizenCount++
	}
	height := runtime.ChainHeight()
	app := &application{
		Applicant:   caller,
		PermitID:    p.ID,
		Status:      StatusRejected,
		ApplyHeight: height,
	}
	files.Set(fileKey(idx, caller), app)
	applicationCount++
	permitApplicants[idx]++
	id := recordOutcome(app, idx, ReasonPriorRejection, 0, "", false, height)
	app.FirstNotice = id
	ref := caseRef(p, caseOf(app))

	chain.Emit("BureauRejected",
		"permit", p.ID, "applicant", caller.String(),
		"reason", ReasonPriorRejection, "notice", itoa(id), "case", ref)
	return "REJECTED:" + ReasonPriorRejection + " notice=" + itoa(id) +
		" case=" + ref + " appeals_left=" + itoa(MaxAppeals)
}

// AuthorizeWitness records the caller's consent to witness the appeal of a
// specific applicant for a specific permit. Both must hold a file for that
// permit.
func AuthorizeWitness(cur realm, permitID string, applicant string) string {
	caller, ok := signer(cur)
	if !ok {
		return "ERROR:USER_SIGNATURE_REQUIRED"
	}
	p, idx, ok := lookupPermit(permitID)
	if !ok {
		return "ERROR:UNKNOWN_PERMIT"
	}
	if !isOpen(p, blockTime()) {
		return notYetOpen(p)
	}
	if !isCanonicalAddress(applicant) {
		return "ERROR:MALFORMED_APPLICANT"
	}
	target := address(applicant)
	if target == caller {
		return "ERROR:SELF_WITNESS"
	}
	witnessApp := getApplication(idx, caller)
	if witnessApp == nil {
		return "ERROR:WITNESS_NOT_REJECTED"
	}
	targetApp := getApplication(idx, target)
	if targetApp == nil {
		return "ERROR:APPLICANT_NOT_REJECTED"
	}
	if targetApp.Status == StatusApproved {
		return "ERROR:APPLICANT_ALREADY_APPROVED"
	}

	pos, state := findGiven(witnessApp, target)
	switch state {
	case consentUsed:
		return "ERROR:CONSENT_ALREADY_USED"
	case consentActive:
		return "AUTHORIZED:ALREADY_ACTIVE permit=" + p.ID + " applicant=" + applicant
	case consentRevoked:
		witnessApp.Given[pos] = givenEntry(target, consentActive)
		chain.Emit("BureauWitnessAuthorized",
			"permit", p.ID, "witness", caller.String(), "applicant", applicant)
		return "AUTHORIZED:REACTIVATED permit=" + p.ID + " applicant=" + applicant
	}

	if len(witnessApp.Given) >= MaxWitnessSlots {
		return "ERROR:WITNESS_LIMIT"
	}
	witnessApp.Given = append(witnessApp.Given, givenEntry(target, consentActive))
	if len(targetApp.Received) < MaxReceivedShown {
		targetApp.Received = append(targetApp.Received, caller)
	}
	consentCount++
	chain.Emit("BureauWitnessAuthorized",
		"permit", p.ID, "witness", caller.String(), "applicant", applicant)
	return "AUTHORIZED permit=" + p.ID + " applicant=" + applicant +
		" slots_left=" + itoa(MaxWitnessSlots-len(witnessApp.Given))
}

// RevokeWitness withdraws the caller's unused consent for an applicant.
// Only the witness who signed it can revoke it, and a consent that was
// already used for an approval cannot be revoked.
func RevokeWitness(cur realm, permitID string, applicant string) string {
	caller, ok := signer(cur)
	if !ok {
		return "ERROR:USER_SIGNATURE_REQUIRED"
	}
	p, idx, ok := lookupPermit(permitID)
	if !ok {
		return "ERROR:UNKNOWN_PERMIT"
	}
	if !isOpen(p, blockTime()) {
		return notYetOpen(p)
	}
	if !isCanonicalAddress(applicant) {
		return "ERROR:MALFORMED_APPLICANT"
	}
	target := address(applicant)
	witnessApp := getApplication(idx, caller)
	if witnessApp == nil {
		return "ERROR:NO_CONSENT"
	}
	pos, state := findGiven(witnessApp, target)
	switch state {
	case "":
		return "ERROR:NO_CONSENT"
	case consentUsed:
		return "ERROR:CONSENT_ALREADY_USED"
	case consentRevoked:
		return "REVOKED:ALREADY permit=" + p.ID + " applicant=" + applicant
	}
	witnessApp.Given[pos] = givenEntry(target, consentRevoked)
	chain.Emit("BureauWitnessRevoked",
		"permit", p.ID, "witness", caller.String(), "applicant", applicant)
	return "REVOKED permit=" + p.ID + " applicant=" + applicant
}

// appealCase is what precheck found: the permit, the file, the case
// context, and the pool offer an appeal with POOL would claim.
type appealCase struct {
	P           permitDef
	Idx         int
	App         *application
	Ctx         caseCtx
	PoolKey     string
	PoolWitness address
}

// precheck runs every check that comes before judging the answers, for both
// Appeal and PreviewAppeal: argument shapes, the permit and its opening
// date, the file, the appeal limit, the department's hours (busy lunch,
// procrastinate's delay and opening hours), the Exit Visa's prerequisites
// and, for POOL, an offer from someone else. It returns "" and the case, or
// a token: ERROR:* (nothing recorded, no appeal used) or ALREADY_ISSUED:*.
// It never writes state.
func precheck(who address, permitID, form, declaration, witness string) (appealCase, string) {
	var pc appealCase
	if !isAnswerShape(form) {
		return pc, "ERROR:MALFORMED_FORM"
	}
	if !isAnswerShape(declaration) {
		return pc, "ERROR:MALFORMED_DECLARATION"
	}
	if !isWitnessArg(witness) {
		return pc, "ERROR:MALFORMED_WITNESS"
	}
	p, idx, ok := lookupPermit(permitID)
	if !ok {
		return pc, "ERROR:UNKNOWN_PERMIT"
	}
	if !isOpen(p, blockTime()) {
		return pc, notYetOpen(p)
	}
	app := getApplication(idx, who)
	if app == nil {
		return pc, "ERROR:NOT_APPLIED"
	}
	if app.Status == StatusApproved {
		return pc, "ALREADY_ISSUED:" + app.CredentialID
	}
	if app.Appeals >= MaxAppeals {
		return pc, "ERROR:ATTEMPT_LIMIT appeals_left=0"
	}

	height := runtime.ChainHeight()
	c := caseCtx{Digits: caseOf(app), Attempt: app.Appeals + 1, Height: height, Month: blockMonth()}
	switch idx {
	case permitBusy:
		if shiftAt(height) == digit(c.Digits, 7) { // B-07
			return pc, "ERROR:OFFICE_CLOSED_FOR_LUNCH reopens_at=" + i64toa(nextShiftStart(height))
		}
	case permitProcrastinate:
		if earliest := app.ApplyHeight + MinimumDelayBlocks; height < earliest { // P-02
			return pc, "ERROR:TOO_EARLY earliest=" + i64toa(earliest)
		}
		if lunch := digit(c.Digits, 7); shiftAt(height) != lunch { // P-03
			return pc, "ERROR:OFFICE_OPEN opens_at=" + i64toa(nextHeightWithShift(height, lunch))
		}
	case permitExit:
		creds, _ := heldPermits(who)
		held := 0
		for i := 0; i < permitExit; i++ {
			if creds[i] != "" {
				held++
			}
		}
		if held < ExitPrerequisite { // X-02
			return pc, "ERROR:PREREQUISITES_MISSING held=" + itoa(held)
		}
		c.Credentials = creds
	}

	pc = appealCase{P: p, Idx: idx, App: app, Ctx: c}
	if witness == PoolWitness {
		key, w := findPoolOffer(idx, who)
		if key == "" {
			return appealCase{}, "ERROR:POOL_EMPTY"
		}
		pc.PoolKey, pc.PoolWitness = key, w
	}
	return pc, ""
}

// Appeal asks the Bureau to reconsider the caller's rejection. witness is a
// citizen's address, or "POOL" to be matched with the oldest open offer in
// the permit's Witness Pool. A conforming appeal issues the credential and
// uses up the consent or the pool offer, in one transaction. Any other
// appeal that passes precheck records a rejection with a deterministic
// reason and counts against the file's appeals.
func Appeal(cur realm, permitID, form, declaration, witness string) string {
	caller, ok := signer(cur)
	if !ok {
		return "ERROR:USER_SIGNATURE_REQUIRED"
	}
	pc, res := precheck(caller, permitID, form, declaration, witness)
	if res != "" {
		return res
	}
	p, idx, app, c := pc.P, pc.Idx, pc.App, pc.Ctx

	viaPool := witness == PoolWitness
	var view witnessView
	var witnessApp *application
	pos := -1
	var w address
	if viaPool {
		view = poolView()
		w = pc.PoolWitness
		witnessApp = getApplication(idx, w)
	} else {
		view, witnessApp, pos = witnessFor(idx, caller, witness)
		w = address(witness)
	}
	reason := evaluateAppeal(p, c, form, declaration, view)

	app.Appeals++
	app.LastAppealHeight = c.Height

	if reason != ReasonApproved {
		// A rejected appeal never touches the pool, so no witness is
		// recorded for it.
		recorded := w
		if viaPool {
			recorded = ""
		}
		id := recordOutcome(app, idx, reason, app.Appeals, recorded, viaPool, c.Height)
		chain.Emit("BureauRejected",
			"permit", p.ID, "applicant", caller.String(),
			"reason", reason, "notice", itoa(id))
		out := "REJECTED:" + reason + " notice=" + itoa(id) +
			" appeals_left=" + itoa(MaxAppeals-app.Appeals)
		if reason == ReasonSelfDoubt {
			// Only in the return value: typed text is never stored.
			out += " claimed=" + selfDoubtClaim(c, form) + " actual=" + itoa(len(form))
		}
		return out
	}

	// Issue exactly once, use up the consent or the offer, record it.
	seq := permitIssued[idx] + 1
	credID := credentialID(p, seq)
	if credentials.Has(credID) || app.CredentialID != "" || witnessApp == nil {
		panic("invariant violated: duplicate credential or missing witness file") // aborts the whole transaction
	}
	if viaPool {
		removePoolOffer(idx, pc.PoolKey, witnessApp)
		witnessApp.PoolUsed++
		poolClaimed++
	} else {
		witnessApp.Given[pos] = givenEntry(caller, consentUsed)
	}
	id := recordOutcome(app, idx, ReasonApproved, app.Appeals, w, viaPool, c.Height)
	app.Status = StatusApproved
	app.CredentialID = credID
	app.CredSeq = seq
	app.CredWitness = w
	app.CredViaPool = viaPool
	app.CleanAppeal = app.Appeals == 1
	app.CredHeight = c.Height
	app.CredNotice = id
	credentials.Set(credID, fileKey(idx, caller))
	permitIssued[idx] = seq
	issuedCount++
	_, held := heldPermits(caller)
	updateHall(caller, held, c.Height)

	chain.Emit("BureauApproved",
		"permit", p.ID, "holder", caller.String(),
		"credential", credID, "witness", w.String(), "notice", itoa(id))
	return "APPROVED:" + credID + " notice=" + itoa(id)
}

// ReopenFile reopens a file whose appeals are exhausted, once the
// cooling-off period has passed (General Provision §8): the appeals reset,
// and the file gets a new apply height, so a new Case Reference and new
// answers.
func ReopenFile(cur realm, permitID string) string {
	caller, ok := signer(cur)
	if !ok {
		return "ERROR:USER_SIGNATURE_REQUIRED"
	}
	p, idx, ok := lookupPermit(permitID)
	if !ok {
		return "ERROR:UNKNOWN_PERMIT"
	}
	if !isOpen(p, blockTime()) {
		return notYetOpen(p)
	}
	app := getApplication(idx, caller)
	if app == nil {
		return "ERROR:NOT_APPLIED"
	}
	if app.Status == StatusApproved {
		return "ALREADY_ISSUED:" + app.CredentialID
	}
	if app.Appeals < MaxAppeals {
		return "ERROR:APPEALS_REMAINING appeals_left=" + itoa(MaxAppeals-app.Appeals)
	}
	height := runtime.ChainHeight()
	if reopensAt := app.LastAppealHeight + CoolingOffBlocks; height < reopensAt {
		return "ERROR:COOLING_OFF reopens_at=" + i64toa(reopensAt)
	}
	app.Appeals = 0
	app.ApplyHeight = height
	app.Reopened++
	reopenCount++
	id := recordOutcome(app, idx, ReasonReopened, 0, "", false, height)
	ref := caseRef(p, caseOf(app))
	chain.Emit("BureauReopened",
		"permit", p.ID, "applicant", caller.String(), "notice", itoa(id), "case", ref)
	return "REOPENED notice=" + itoa(id) + " case=" + ref + " appeals_left=" + itoa(MaxAppeals)
}

// witnessFor gathers what the evaluator needs to know about a named
// witness: their file and the position of their consent for applicant.
// witness has already been shape-checked and is not POOL.
func witnessFor(idx int, applicant address, witness string) (witnessView, *application, int) {
	var v witnessView
	if witness == "" {
		return v, nil, -1
	}
	v.Named = true
	w := address(witness)
	if w == applicant {
		v.Self = true
		return v, nil, -1
	}
	wApp := getApplication(idx, w)
	if wApp == nil {
		return v, nil, -1
	}
	v.HasRejection = true
	pos, state := findGiven(wApp, applicant)
	if pos >= 0 {
		v.HasConsent = true
		v.Active = state == consentActive
		v.Revoked = state == consentRevoked
	}
	return v, wApp, pos
}
