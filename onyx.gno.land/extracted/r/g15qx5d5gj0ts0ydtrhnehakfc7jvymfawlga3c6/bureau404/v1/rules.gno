package bureau404

// rules.gno holds the fixed, published V1 policy of Bureau 404: the three
// permits, their laws, and the pure predicates that evaluate an appeal.
//
// Nothing here is secret. The correct answers are printed in the lawbook
// (Render "laws") and in this file. Reading the law is the loophole.
//
// Nothing in this file mutates state. Every value is a constant or is
// returned by copy, so callers cannot alter the policy.

const (
	PolicyVersion = "V1"

	// MaxAppeals is the number of appeals a citizen may file per permit,
	// in addition to the initial application.
	MaxAppeals = 8

	// MaxWitnessSlots is the number of distinct applicants a single witness
	// may authorize per permit (revoked and consumed slots included).
	MaxWitnessSlots = 20

	// MaxAnswerLen bounds the form and declaration arguments, in bytes.
	MaxAnswerLen = 32

	// MaxRouteLen bounds Render paths, in bytes.
	MaxRouteLen = 200

	// PageSize is the number of records per archive page.
	PageSize = 20
)

// Reason codes. These are the only values ever stored as a reason.
const (
	ReasonPriorRejection   = "PRIOR_REJECTION_REQUIRED"
	ReasonWrongForm        = "WRONG_FORM"
	ReasonWrongDeclaration = "WRONG_DECLARATION"
	ReasonMissingWitness   = "MISSING_WITNESS"
	ReasonSelfWitness      = "SELF_WITNESS"
	ReasonWitnessUnknown   = "WITNESS_NOT_REJECTED"
	ReasonNoConsent        = "NO_WITNESS_CONSENT"
	ReasonConsentRevoked   = "WITNESS_CONSENT_REVOKED"
	ReasonApproved         = "APPROVED"
)

// Outcome statuses and actions.
const (
	StatusNotApplied = "NOT_APPLIED"
	StatusRejected   = "REJECTED"
	StatusApproved   = "APPROVED"

	ActionApply  = "APPLY"
	ActionAppeal = "APPEAL"
)

// permitDef is one department's permit and its published law.
type permitDef struct {
	ID          string // route and argument value, e.g. "grass"
	Code        string // used in credential IDs, e.g. "GRASS"
	LawPrefix   string // e.g. "G"
	Department  string
	Title       string
	Form        string // the correct form (law X-02)
	Declaration string // the correct declaration (law X-03)
	Motto       string

	// Law texts, X-01 to X-05.
	Laws [5]string

	// Rejection copy keyed by reason, written in the department's voice.
	Initial          string
	WrongForm        string
	WrongDeclaration string
	MissingWitness   string
	SelfWitness      string
	WitnessUnknown   string
	NoConsent        string
	ConsentRevoked   string
	Approved         string

	// A hint shown on the permit page for players who skip the lawbook.
	Hint string
}

// permitIDs lists the permits in display order.
var permitIDs = [3]string{"grass", "opinion", "busy"}

func permitByIndex(i int) permitDef {
	switch i {
	case 0:
		return permitDef{
			ID:          "grass",
			Code:        "GRASS",
			LawPrefix:   "G",
			Department:  "Department of Outdoor Affairs",
			Title:       "Permit to Touch Grass",
			Form:        "FORM-404",
			Declaration: "OUTDOORS",
			Motto:       "Nature is open. Your application is not.",
			Laws: [5]string{
				"Prior Rejection. No citizen shall be approved to touch grass who has not first been rejected for touching grass. Rejection is required before approval.",
				"Correct Form. Every appeal shall be filed on FORM-404, the form that could not be found, now found.",
				"Declaration of Location. The appellant shall declare the intended location of the touching as OUTDOORS, in capital letters, so the indoors can hear.",
				"Witness. Every appeal shall name a witness: a different citizen who has also been rejected for this permit, and who has signed an authorization naming the appellant. A witness may not vouch for themselves, and an authorization may be revoked by its signer until it is used.",
				"Issuance. A conforming appeal results in exactly one Permit to Touch Grass per citizen. It cannot be transferred, sold, renewed, or revoked, and it confers no rights whatsoever over any actual grass.",
			},
			Initial:          "You have not yet been rejected by this department. Rejection is required before approval. Congratulations: you have now been rejected.",
			WrongForm:        "Your appeal was filed on the wrong form. The Department only accepts the form that cannot be found. Have you looked in the law?",
			WrongDeclaration: "Your declaration of location was not recognised. Grass is generally found in one place. Please declare it.",
			MissingWitness:   "Your appeal names no witness. Touching grass alone is not supported at this time.",
			SelfWitness:      "You named yourself as your own witness. The Department admires the confidence and rejects the appeal.",
			WitnessUnknown:   "Your witness has never been rejected for this permit and is therefore insufficiently qualified to vouch for anyone.",
			NoConsent:        "Your witness has not signed an authorization naming you. Witnesses must consent. Ask nicely.",
			ConsentRevoked:   "Your witness signed an authorization and then revoked it. The Department notes the relationship is complicated.",
			Approved:         "Against all procedure, your appeal conforms. You may now touch grass. Please touch responsibly.",
			Hint:             "The form that cannot be found has a famous number. The location is not indoors.",
		}
	case 1:
		return permitDef{
			ID:          "opinion",
			Code:        "OPINION",
			LawPrefix:   "O",
			Department:  "Department of Public Discourse",
			Title:       "License to Have an Opinion",
			Form:        "FORM-1984",
			Declaration: "SUBJECTIVE",
			Motto:       "All opinions are equal. Some are pending review.",
			Laws: [5]string{
				"Prior Denial. An opinion cannot be expressed without first being officially denied. Every applicant is denied once, on principle.",
				"Correct Form. Appeals shall be filed on FORM-1984, the Department's most-watched form.",
				"Declaration of Nature. The appellant shall declare the nature of their opinion as SUBJECTIVE. Objective opinions are handled by a different department that does not exist.",
				"Witness. Every appeal shall name a witness: a different citizen who has also been denied this license, and who has signed an authorization naming the appellant. Self-endorsement is a separate offence. Authorizations may be revoked by their signer until used.",
				"Issuance. A conforming appeal results in exactly one License to Have an Opinion per citizen. The license does not make the opinion correct.",
			},
			Initial:          "An opinion cannot be expressed without first being officially denied. Your opinion has been officially denied.",
			WrongForm:        "Your appeal was filed on an unapproved form. The correct form is watched closely by the Department and numbered accordingly.",
			WrongDeclaration: "Your opinion was declared as something other than what opinions are. Please declare its true nature.",
			MissingWitness:   "Your appeal names no witness. An opinion with no one to agree with it is a monologue, which requires a different license.",
			SelfWitness:      "You cannot agree with yourself for licensing purposes.",
			WitnessUnknown:   "Your witness has never been denied this license. Their agreement carries no official weight.",
			NoConsent:        "Your witness has not signed an authorization naming you. Agreement must be expressed, not assumed.",
			ConsentRevoked:   "Your witness changed their mind. This is permitted, and in fact encouraged, by the Department.",
			Approved:         "Your appeal conforms. You are now licensed to have an opinion. The Department does not share it.",
			Hint:             "The form is named for a year that kept watching. Opinions are, by nature, not objective.",
		}
	case 2:
		return permitDef{
			ID:          "busy",
			Code:        "BUSY",
			LawPrefix:   "B",
			Department:  "Department of Employment & Leisure",
			Title:       "Certificate of Being Unemployed but Busy",
			Form:        "FORM-9TO5",
			Declaration: "OCCUPIED",
			Motto:       "Your time is important to us. Please hold.",
			Laws: [5]string{
				"Mandatory Delay. Your unemployment status has not yet been sufficiently delayed. Every applicant is delayed once by rejection before the matter is considered.",
				"Correct Form. Appeals shall be filed on FORM-9TO5, which must be completed during hours the applicant does not keep.",
				"Declaration of Status. The appellant shall declare their status as OCCUPIED. Being busy is a state of mind, and the Department requires it in writing.",
				"Witness. Every appeal shall name a witness: a different citizen who has also been rejected for this certificate, and who has signed an authorization naming the appellant. One may not supervise oneself. Authorizations may be revoked by their signer until used.",
				"Issuance. A conforming appeal results in exactly one Certificate of Being Unemployed but Busy per citizen. It is not a job offer. Please stop asking.",
			},
			Initial:          "Your unemployment status has not yet been sufficiently delayed. It has now been delayed. Please continue being busy.",
			WrongForm:        "Your appeal was filed on the wrong form. The correct form is named after the hours you are not working.",
			WrongDeclaration: "Your declared status was not recognised. The Department needs to know that you are, in some sense, taken.",
			MissingWitness:   "Your appeal names no witness. Someone must confirm that you have been busy, ideally someone equally busy.",
			SelfWitness:      "You may not be your own reference. The Department has checked, and you are always available.",
			WitnessUnknown:   "Your witness has never been rejected for this certificate. Their schedule is suspiciously clear.",
			NoConsent:        "Your witness has not signed an authorization naming you. They are probably busy.",
			ConsentRevoked:   "Your witness revoked their authorization. Something came up.",
			Approved:         "Your appeal conforms. You are hereby certified as unemployed but busy. Please hold this certificate for the rest of your career.",
			Hint:             "The form is named after a working day. Your status should suggest the line is engaged.",
		}
	}
	panic("permit index out of range")
}

// lookupPermit returns the permit definition and its index for a known ID.
func lookupPermit(id string) (permitDef, int, bool) {
	for i, pid := range permitIDs {
		if pid == id {
			return permitByIndex(i), i, true
		}
	}
	return permitDef{}, -1, false
}

// lawCode returns the code of law n (1-based) for a permit, e.g. "G-04".
func lawCode(p permitDef, n int) string {
	return p.LawPrefix + "-0" + itoa(n)
}

// reasonLaw maps a reason code to the law it is grounded in.
func reasonLaw(p permitDef, reason string) string {
	switch reason {
	case ReasonPriorRejection:
		return lawCode(p, 1)
	case ReasonWrongForm:
		return lawCode(p, 2)
	case ReasonWrongDeclaration:
		return lawCode(p, 3)
	case ReasonMissingWitness, ReasonSelfWitness, ReasonWitnessUnknown, ReasonNoConsent, ReasonConsentRevoked:
		return lawCode(p, 4)
	case ReasonApproved:
		return lawCode(p, 5)
	}
	return lawCode(p, 1)
}

// reasonText returns the department's copy for a reason code.
func reasonText(p permitDef, reason string) string {
	switch reason {
	case ReasonPriorRejection:
		return p.Initial
	case ReasonWrongForm:
		return p.WrongForm
	case ReasonWrongDeclaration:
		return p.WrongDeclaration
	case ReasonMissingWitness:
		return p.MissingWitness
	case ReasonSelfWitness:
		return p.SelfWitness
	case ReasonWitnessUnknown:
		return p.WitnessUnknown
	case ReasonNoConsent:
		return p.NoConsent
	case ReasonConsentRevoked:
		return p.ConsentRevoked
	case ReasonApproved:
		return p.Approved
	}
	return ""
}

// nextStep is the plain-language advice printed under a notice.
func nextStep(p permitDef, reason string) string {
	switch reason {
	case ReasonPriorRejection:
		return "Read laws " + lawCode(p, 2) + " to " + lawCode(p, 4) + ". Then find another rejected applicant and ask them to authorize you as a witness."
	case ReasonWrongForm:
		return "Consult law " + lawCode(p, 2) + " for the correct form."
	case ReasonWrongDeclaration:
		return "Consult law " + lawCode(p, 3) + " for the correct declaration."
	case ReasonMissingWitness, ReasonWitnessUnknown:
		return "Name a witness who has also been rejected for this permit (law " + lawCode(p, 4) + ")."
	case ReasonSelfWitness:
		return "Name a different citizen as your witness."
	case ReasonNoConsent:
		return "Your witness must first sign AuthorizeWitness naming your address."
	case ReasonConsentRevoked:
		return "Ask your witness to sign AuthorizeWitness again, or find another witness."
	case ReasonApproved:
		return "Present this certificate wherever touching, opining or being busy is regulated."
	}
	return ""
}

// witnessView is the minimum the evaluator needs to know about a witness.
type witnessView struct {
	Named        bool // a witness address was supplied
	Self         bool // the witness is the appellant
	HasRejection bool // the witness has a recorded rejection for this permit
	HasConsent   bool // a consent record exists for (appellant, witness)
	Active       bool // that consent is active (not revoked, not consumed)
	Revoked      bool // that consent was revoked
}

// evaluateAppeal applies laws X-02 to X-04 in the published precedence and
// returns the resulting reason code. It is pure: the caller decides what to
// persist. Both Appeal and PreviewAppeal use this single implementation.
func evaluateAppeal(p permitDef, form, declaration string, w witnessView) string {
	if form != p.Form {
		return ReasonWrongForm
	}
	if declaration != p.Declaration {
		return ReasonWrongDeclaration
	}
	if !w.Named {
		return ReasonMissingWitness
	}
	if w.Self {
		return ReasonSelfWitness
	}
	if !w.HasRejection {
		return ReasonWitnessUnknown
	}
	if !w.HasConsent {
		return ReasonNoConsent
	}
	if !w.Active {
		if w.Revoked {
			return ReasonConsentRevoked
		}
		return ReasonNoConsent
	}
	return ReasonApproved
}

// isAnswerShape reports whether s is an acceptable form/declaration value:
// at most MaxAnswerLen bytes of printable ASCII. Shape only, not correctness.
func isAnswerShape(s string) bool {
	if len(s) > MaxAnswerLen {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c < 0x20 || c > 0x7e {
			return false
		}
	}
	return true
}

// isCanonicalAddress reports whether s is a valid, lowercase g1 address.
// Requiring the canonical lowercase form keeps one key per account.
func isCanonicalAddress(s string) bool {
	if len(s) < 3 || len(s) > 64 || s[0] != 'g' || s[1] != '1' {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')) {
			return false
		}
	}
	return address(s).IsValid()
}
