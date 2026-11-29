package bureau404

// queries.gno is the stable read-only interface of the Bureau. These
// functions are non-crossing: MsgCall refuses them, so they can only be
// read through vm/qeval, MsgRun, or a static import from another realm.
// They never write state and never return pointers into it. Unknown or
// malformed inputs return the zero answer instead of panicking.

// GetPolicyVersion returns the policy version this realm enforces.
func GetPolicyVersion() string {
	return PolicyVersion
}

// GetRealmPath returns this realm's package path, the issuing authority
// printed on every certificate.
func GetRealmPath() string {
	return selfPath
}

// HasPermit reports whether holder has been issued permitID.
// It is false for unknown permits, malformed addresses and unissued files.
func HasPermit(holder string, permitID string) bool {
	return GetCredentialID(holder, permitID) != ""
}

// GetCredentialID returns the canonical credential ID held by holder for
// permitID (for example "B404-V1-GRASS-1"), or "" if there is none.
func GetCredentialID(holder string, permitID string) string {
	_, idx, ok := lookupPermit(permitID)
	if !ok || !isCanonicalAddress(holder) {
		return ""
	}
	app := getApplication(idx, address(holder))
	if app == nil || app.Status != StatusApproved {
		return ""
	}
	return app.CredentialID
}

// GetApplicationStatus returns NOT_APPLIED, REJECTED or APPROVED.
// The appeal limit is reported separately by GetAppealsRemaining.
func GetApplicationStatus(holder string, permitID string) string {
	_, idx, ok := lookupPermit(permitID)
	if !ok || !isCanonicalAddress(holder) {
		return StatusNotApplied
	}
	app := getApplication(idx, address(holder))
	if app == nil {
		return StatusNotApplied
	}
	return app.Status
}

// GetAppealsRemaining returns how many appeals holder may still file for
// permitID: MaxAppeals before applying, 0 once approved or exhausted, and
// 0 for unknown permits or malformed addresses.
func GetAppealsRemaining(holder string, permitID string) int {
	_, idx, ok := lookupPermit(permitID)
	if !ok || !isCanonicalAddress(holder) {
		return 0
	}
	app := getApplication(idx, address(holder))
	if app == nil {
		return MaxAppeals
	}
	if app.Status == StatusApproved {
		return 0
	}
	return MaxAppeals - app.Appeals
}

// GetCredentialHolder returns the holder address of a credential ID, or ""
// if no such credential was issued by this realm.
func GetCredentialHolder(credentialID string) string {
	app, _ := lookupCredential(credentialID)
	if app == nil {
		return ""
	}
	return app.Applicant.String()
}

// PreviewAppeal returns what Appeal would return for applicant right now,
// without recording anything, so a player can check an appeal for free
// before spending an attempt. It uses the same evaluator as Appeal. The
// result can differ from a later Appeal if state changes in between
// (for example, the witness revokes).
func PreviewAppeal(applicant, permitID, form, declaration, witness string) string {
	if !isCanonicalAddress(applicant) {
		return "ERROR:MALFORMED_APPLICANT"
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
	p, idx, ok := lookupPermit(permitID)
	if !ok {
		return "ERROR:UNKNOWN_PERMIT"
	}
	who := address(applicant)
	app := getApplication(idx, who)
	if app == nil {
		return "ERROR:NOT_APPLIED"
	}
	if app.Status == StatusApproved {
		return "ALREADY_ISSUED:" + app.CredentialID
	}
	if app.Appeals >= MaxAppeals {
		return "ERROR:ATTEMPT_LIMIT appeals_left=0"
	}
	view, _, _ := witnessFor(idx, who, witness)
	reason := evaluateAppeal(p, form, declaration, view)
	if reason == ReasonApproved {
		return "WOULD_APPROVE:" + credentialID(p, permitIssued[idx]+1)
	}
	return "WOULD_REJECT:" + reason + " appeals_left_after=" + itoa(MaxAppeals-app.Appeals-1)
}

// Stats returns the aggregate counters, in this order: application files
// opened, distinct citizens, recorded outcomes, rejections, credentials
// issued, witness consents opened.
func Stats() (applications, citizensSeen, outcomesRecorded, rejections, issued, consents int) {
	return applicationCount, citizenCount, outcomeCount, rejectionCount, issuedCount, consentCount
}
