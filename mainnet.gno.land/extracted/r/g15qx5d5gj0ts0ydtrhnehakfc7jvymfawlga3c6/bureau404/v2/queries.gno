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
// permitID (for example "B404-V2-GRASS-1"), or "" if there is none.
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

// GetCaseRef returns the Case Reference of holder's file for permitID (for
// example "G-4719-8203"), or "" if there is no file. It is also printed on
// every notice and on the citizen page.
func GetCaseRef(holder string, permitID string) string {
	p, idx, ok := lookupPermit(permitID)
	if !ok || !isCanonicalAddress(holder) {
		return ""
	}
	app := getApplication(idx, address(holder))
	if app == nil {
		return ""
	}
	return caseRef(p, caseOf(app))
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

// PoolSize returns the number of open offers in a permit's Witness Pool,
// or 0 for an unknown permit.
func PoolSize(permitID string) int {
	_, idx, ok := lookupPermit(permitID)
	if !ok {
		return 0
	}
	return poolCount[idx]
}

// PreviewAppeal checks an appeal for free, without recording anything. It
// does not judge the form or the declaration: it runs the same precheck as
// Appeal (shapes, file, opening date, hours, prerequisites, pool) and
// returns that ERROR, or READY_TO_FILE with the appeals left after filing.
// For a named witness or none, it adds " witness=<REASON>" when the witness
// would be refused (General Provision §7). The result can differ from a
// later Appeal if state, the block or the hour changes in between.
func PreviewAppeal(applicant, permitID, form, declaration, witness string) string {
	if !isCanonicalAddress(applicant) {
		return "ERROR:MALFORMED_APPLICANT"
	}
	who := address(applicant)
	pc, res := precheck(who, permitID, form, declaration, witness)
	if res != "" {
		return res
	}
	out := "READY_TO_FILE appeals_left_after=" + itoa(MaxAppeals-pc.App.Appeals-1)
	if witness != PoolWitness {
		view, _, _ := witnessFor(pc.Idx, who, witness)
		if r := witnessReason(view); r != "" {
			out += " witness=" + r
		}
	}
	return out
}

// Stats returns the aggregate counters, in this order: application files
// opened, distinct citizens, recorded outcomes, rejections, credentials
// issued, witness consents opened.
func Stats() (applications, citizensSeen, outcomesRecorded, rejections, issued, consents int) {
	return applicationCount, citizenCount, outcomeCount, rejectionCount, issuedCount, consentCount
}

// PoolStats returns the Witness Pool counters: open offers in all pools,
// offers ever claimed, and files reopened.
func PoolStats() (open, claimed, reopened int) {
	for _, n := range poolCount {
		open += n
	}
	return open, poolClaimed, reopenCount
}
