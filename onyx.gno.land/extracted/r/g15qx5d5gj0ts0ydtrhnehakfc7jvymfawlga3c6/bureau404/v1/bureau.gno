package bureau404

import (
	"chain"
	"chain/runtime"
)

// bureau.gno holds the only state-changing entry points of the Bureau.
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
//	REJECTED:<REASON> notice=<id> appeals_left=<n>   rejection recorded
//	APPROVED:<CREDENTIAL_ID> notice=<id>             credential issued now
//	ALREADY_ISSUED:<CREDENTIAL_ID>                   no change
//	ALREADY_APPLIED:REJECTED notice=<id>             no change
//	AUTHORIZED[:ALREADY_ACTIVE|:REACTIVATED] ...     consent recorded
//	REVOKED[:ALREADY] ...                            consent revoked
//	ERROR:<CODE>                                     nothing was changed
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

// Apply opens the caller's file for a permit. The first application is
// always rejected under law X-01 and the rejection is recorded. Applying
// again changes nothing and reports the existing status.
func Apply(cur realm, permitID string) string {
	caller, ok := signer(cur)
	if !ok {
		return "ERROR:USER_SIGNATURE_REQUIRED"
	}
	p, idx, ok := lookupPermit(permitID)
	if !ok {
		return "ERROR:UNKNOWN_PERMIT"
	}

	if app := getApplication(idx, caller); app != nil {
		if app.Status == StatusApproved {
			return "ALREADY_ISSUED:" + app.CredentialID
		}
		return "ALREADY_APPLIED:REJECTED notice=" + itoa(app.FirstNotice) +
			" appeals_left=" + itoa(MaxAppeals-app.Appeals)
	}

	if !hasAnyFile(caller) {
		citizenCount++
	}
	app := &application{
		Applicant: caller,
		PermitID:  p.ID,
		Status:    StatusRejected,
	}
	files.Set(fileKey(idx, caller), app)
	applicationCount++
	permitApplicants[idx]++
	id := recordOutcome(app, idx, ReasonPriorRejection, 0, "", runtime.ChainHeight())
	app.FirstNotice = id

	chain.Emit("BureauRejected",
		"permit", p.ID, "applicant", caller.String(),
		"reason", ReasonPriorRejection, "notice", itoa(id))
	return "REJECTED:" + ReasonPriorRejection + " notice=" + itoa(id) +
		" appeals_left=" + itoa(MaxAppeals)
}

// AuthorizeWitness records the caller's consent to witness the appeal of a
// specific rejected applicant for a specific permit. The caller must have
// been rejected for that permit too.
func AuthorizeWitness(cur realm, permitID string, applicant string) string {
	caller, ok := signer(cur)
	if !ok {
		return "ERROR:USER_SIGNATURE_REQUIRED"
	}
	p, idx, ok := lookupPermit(permitID)
	if !ok {
		return "ERROR:UNKNOWN_PERMIT"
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

// Appeal asks the Bureau to reconsider the caller's rejection. A conforming
// appeal (correct form, correct declaration, and an eligible witness with an
// active consent naming the caller) issues the credential and uses up the
// consent, in one transaction. Any other appeal records a rejection with a
// deterministic reason and counts against the caller's appeals.
func Appeal(cur realm, permitID, form, declaration, witness string) string {
	// 1. Caller and argument shapes. Nothing is changed on failure.
	caller, ok := signer(cur)
	if !ok {
		return "ERROR:USER_SIGNATURE_REQUIRED"
	}
	if !isAnswerShape(form) {
		return "ERROR:MALFORMED_FORM"
	}
	if !isAnswerShape(declaration) {
		return "ERROR:MALFORMED_DECLARATION"
	}
	if witness != "" && !isCanonicalAddress(witness) {
		return "ERROR:MALFORMED_WITNESS"
	}
	// 2. Known permit and an existing file.
	p, idx, ok := lookupPermit(permitID)
	if !ok {
		return "ERROR:UNKNOWN_PERMIT"
	}
	app := getApplication(idx, caller)
	if app == nil {
		return "ERROR:NOT_APPLIED"
	}
	// 3. Already issued: report the existing credential, change nothing.
	if app.Status == StatusApproved {
		return "ALREADY_ISSUED:" + app.CredentialID
	}
	// 4. Attempt limit.
	if app.Appeals >= MaxAppeals {
		return "ERROR:ATTEMPT_LIMIT appeals_left=0"
	}

	// 5-7. Form, declaration, witness.
	view, witnessApp, pos := witnessFor(idx, caller, witness)
	reason := evaluateAppeal(p, form, declaration, view)

	app.Appeals++
	height := runtime.ChainHeight()
	w := address(witness)

	if reason != ReasonApproved {
		id := recordOutcome(app, idx, reason, app.Appeals, w, height)
		chain.Emit("BureauRejected",
			"permit", p.ID, "applicant", caller.String(),
			"reason", reason, "notice", itoa(id))
		return "REJECTED:" + reason + " notice=" + itoa(id) +
			" appeals_left=" + itoa(MaxAppeals-app.Appeals)
	}

	// 8. Issue exactly once, use up the consent, record the approval.
	seq := permitIssued[idx] + 1
	credID := credentialID(p, seq)
	if credentials.Has(credID) || app.CredentialID != "" {
		panic("invariant violated: duplicate credential") // aborts the whole transaction
	}
	witnessApp.Given[pos] = givenEntry(caller, consentUsed)
	id := recordOutcome(app, idx, ReasonApproved, app.Appeals, w, height)
	app.Status = StatusApproved
	app.CredentialID = credID
	app.CredSeq = seq
	app.CredWitness = w
	app.CredHeight = height
	app.CredNotice = id
	credentials.Set(credID, fileKey(idx, caller))
	permitIssued[idx] = seq
	issuedCount++

	chain.Emit("BureauApproved",
		"permit", p.ID, "holder", caller.String(),
		"credential", credID, "witness", witness, "notice", itoa(id))
	return "APPROVED:" + credID + " notice=" + itoa(id)
}

// witnessFor gathers what the evaluator needs to know about the named
// witness: their file and the position of their consent for applicant.
// witness has already been shape-checked by the caller.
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
