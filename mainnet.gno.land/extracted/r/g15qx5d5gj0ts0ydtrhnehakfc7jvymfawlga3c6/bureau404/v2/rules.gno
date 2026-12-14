package bureau404

import (
	"crypto/sha256"
	"strconv"
	"strings"
)

// rules.gno holds the fixed, published V2 policy of Bureau 404: the general
// provisions, the six permits and their laws, the reasons, and the pure
// evaluator that judges an appeal.
//
// Nothing here is secret. The laws are rendered in the lawbook; the
// schedules, definitions and errata they refer to are in schedules.gno,
// definitions.gno and errata.gno, the Official Gazette. Every citizen's
// answers are computed from their own Case Reference, so reading the law is
// the loophole and copying a neighbour's answer is not.
//
// Nothing in this file mutates state. Every value is a constant or is
// returned by copy, so callers cannot alter the policy.

const (
	PolicyVersion = "V2"

	// NumPermits is the number of permits in this source, the unopened
	// ones included.
	NumPermits = 6

	// MaxAppeals is the number of appeals a citizen may file per file,
	// in addition to the initial application (General Provision §8).
	MaxAppeals = 8

	// CoolingOffBlocks is the wait before an exhausted file may be reopened
	// (General Provision §8).
	CoolingOffBlocks = 1000

	// MaxWitnessSlots is the number of distinct applicants a single witness
	// may authorize per permit (revoked and consumed slots included).
	MaxWitnessSlots = 20

	// MaxAnswerLen bounds the form and declaration arguments, in bytes.
	MaxAnswerLen = 32

	// MaxRouteLen bounds Render paths, in bytes.
	MaxRouteLen = 200

	// PageSize is the number of records per archive page.
	PageSize = 20

	// PoolWitness is the witness argument that claims an offer from the
	// permit's Witness Pool instead of naming a witness.
	PoolWitness = "POOL"

	// MaxPoolCount bounds the count of one OfferPoolWitness call, and the
	// active offers of one witness for one permit.
	MaxPoolCount = 5
	// MaxPoolSize bounds the entries of one permit's pool.
	MaxPoolSize = 50
	// PoolScanLimit bounds the entries a claim examines. A caller has at
	// most MaxPoolCount own entries, so this many always include a usable
	// one if the pool holds any.
	PoolScanLimit = MaxPoolCount + 1

	// MinimumDelayBlocks is the delay of law P-02.
	MinimumDelayBlocks = 1000

	// ExitPrerequisite is the number of other permits law X-02 requires.
	ExitPrerequisite = 3
)

// Reason codes. These are the only values ever stored as a reason.
const (
	ReasonPriorRejection    = "PRIOR_REJECTION_REQUIRED"
	ReasonWrongForm         = "WRONG_FORM"
	ReasonWrongDeclaration  = "WRONG_DECLARATION"
	ReasonBorrowedPaperwork = "BORROWED_PAPERWORK"
	ReasonSupersededForm    = "SUPERSEDED_FORM"
	ReasonUncorrectedText   = "UNCORRECTED_TEXT"
	ReasonPersonalChoice    = "PERSONAL_CHOICE"
	ReasonStaleShift        = "STALE_SHIFT"
	ReasonSelfDoubt         = "SELF_DOUBT"
	ReasonOffByOne          = "OFF_BY_ONE"
	ReasonMissingWitness    = "MISSING_WITNESS"
	ReasonSelfWitness       = "SELF_WITNESS"
	ReasonWitnessUnknown    = "WITNESS_NOT_REJECTED"
	ReasonNoConsent         = "NO_WITNESS_CONSENT"
	ReasonConsentRevoked    = "WITNESS_CONSENT_REVOKED"
	ReasonApproved          = "APPROVED"
	ReasonReopened          = "REOPENED"
)

// Outcome statuses and actions.
const (
	StatusNotApplied = "NOT_APPLIED"
	StatusRejected   = "REJECTED"
	StatusApproved   = "APPROVED"
	StatusReopened   = "REOPENED"

	ActionApply  = "APPLY"
	ActionAppeal = "APPEAL"
	ActionReopen = "REOPEN"
)

// Permit indexes.
const (
	permitGrass         = 0
	permitOpinion       = 1
	permitBusy          = 2
	permitForms         = 3
	permitProcrastinate = 4
	permitExit          = 5
)

// generalProvisions are rendered verbatim at ":laws".
var generalProvisions = [9]string{
	"**§1 Personal Jurisdiction.** Every file is personal. The answers to your appeal are yours alone and are computed from your Case Reference. Paperwork borrowed from another citizen is void, and so, briefly, is the citizen.",
	"**§2 Rejection is a record.** A rejection is not an error. It is a public notice, numbered, dated by block height, and kept forever. The Bureau is proud of every one of them.",
	"**§3 Signature.** Every act must be signed by the citizen performing it, directly from their wallet. Acts relayed through another realm are refused. Nobody can act in another citizen's name, including the Bureau.",
	"**§4 Lex Posterior.** Where two laws of the same department conflict, the law bearing the higher number prevails, and the lower law shall be read as if it had said nothing, which is how most people read it anyway.",
	"**§5 Definitions.** Words defined in the Definitions (published in the Official Gazette, file `definitions.gno`) carry their defined meaning, however unreasonable.",
	"**§6 Errata.** Errata published in the Official Gazette (file `errata.gno`) prevail over the text they correct. The Bureau does not make mistakes. It publishes errata.",
	"**§7 Witnesses.** Every appeal requires a witness who holds a file in the same department: either a citizen who has signed an authorization naming you, or a stranger from the Witness Pool. A witness may not be the appellant.",
	"**§8 Limits.** Eight appeals per file. A file whose appeals are exhausted may be reopened after a cooling-off period of 1,000 blocks, with a new Case Reference, because the Bureau believes in second chances, administratively.",
	"**§9 No Administrator.** There is no administrator, no amendment procedure, and no appeal of an appeal. New departments open only on dates fixed in this source at deployment. The Bureau cannot change its mind. It does not have one.",
}

// permitDef is one department's permit and its published law.
type permitDef struct {
	ID         string // route and argument value, e.g. "grass"
	Code       string // used in credential IDs, e.g. "GRASS"
	LawPrefix  string // e.g. "G"
	Department string
	Title      string
	Motto      string
	Trick      string // what the department teaches, without answers
	OpensAt    int64  // unix seconds, block time; 0 means open at deployment

	// Law texts, X-01 onwards, and the numbers of the laws that govern
	// each part of an appeal.
	Laws       []string
	FormLaw    int
	DeclLaw    int
	WitnessLaw int
	IssueLaw   int
	// LawNote is rendered under the laws, if set.
	LawNote string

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
}

// permitIDs lists the permits in display order.
var permitIDs = [NumPermits]string{"grass", "opinion", "busy", "forms", "procrastinate", "exit"}

func permitByIndex(i int) permitDef {
	switch i {
	case permitGrass:
		return permitDef{
			ID:         "grass",
			Code:       "GRASS",
			LawPrefix:  "G",
			Department: "Department of Outdoor Affairs",
			Title:      "Permit to Touch Grass",
			Motto:      "Nature is open. Your application is not.",
			Trick:      "conflict of laws (lex posterior)",
			Laws: []string{
				"Prior Rejection. No citizen shall be approved to touch grass who has not first been rejected for touching grass. Rejection is required before approval.",
				"Correct Form. Every appeal shall be filed on the form listed in Schedule A against the first digit of the appellant's Case Reference.",
				"Declaration of Location. The appellant shall declare the intended location of the touching, being the entry in Schedule L against the second digit of the Case Reference, in capital letters, so the indoors can hear.",
				"Witness. Every appeal shall name a witness under General Provision §7. Touching grass alone is not supported at this time.",
				"Issuance. A conforming appeal results in exactly one Permit to Touch Grass per citizen. It cannot be transferred, sold, renewed, or revoked, and it confers no rights whatsoever over any actual grass.",
				"Winter Filing Season. During December, January and February, as reckoned by the block clock, appeals shall be filed on the form listed in Schedule B against the first digit of the Case Reference. The Department has observed that it is cold.",
			},
			FormLaw: 2, DeclLaw: 3, WitnessLaw: 4, IssueLaw: 5,
			Initial:          "You have not yet been rejected by this department. Rejection is required before approval. Congratulations: you have now been rejected.",
			WrongForm:        "Your appeal was filed on the wrong form. The Department only accepts the form the law assigns to you. Have you looked in the law?",
			WrongDeclaration: "Your declaration of location was not recognised. Grass is generally found in one place. Please declare it.",
			MissingWitness:   "Your appeal names no witness. Touching grass alone is not supported at this time.",
			SelfWitness:      "You named yourself as your own witness. The Department admires the confidence and rejects the appeal.",
			WitnessUnknown:   "Your witness holds no file with this department and is therefore insufficiently qualified to vouch for anyone.",
			NoConsent:        "Your witness has not signed an authorization naming you. Witnesses must consent. Ask nicely.",
			ConsentRevoked:   "Your witness signed an authorization and then revoked it. The Department notes the relationship is complicated.",
			Approved:         "Against all procedure, your appeal conforms. You may now touch grass. Please touch responsibly.",
		}
	case permitOpinion:
		return permitDef{
			ID:         "opinion",
			Code:       "OPINION",
			LawPrefix:  "O",
			Department: "Department of Public Discourse",
			Title:      "License to Have an Opinion",
			Motto:      "All opinions are equal. Some are pending review.",
			Trick:      "definitions trap and errata",
			Laws: []string{
				"Prior Denial. An opinion cannot be expressed without first being officially denied. Every applicant is denied once, on principle.",
				"Correct Form. Appeals shall be filed on the Form of Choice.",
				"Declaration of Nature. The appellant shall declare the nature of their opinion Truthfully.",
				"Witness. As General Provision §7. Self-endorsement is a separate offence.",
				"Issuance. One License to Have an Opinion per citizen. The license does not make the opinion correct.",
			},
			FormLaw: 2, DeclLaw: 3, WitnessLaw: 4, IssueLaw: 5,
			LawNote:          "*Capitalised terms are defined in the Definitions, published in the Official Gazette (`definitions.gno`). See General Provisions §5 and §6.*",
			Initial:          "An opinion cannot be expressed without first being officially denied. Your opinion has been officially denied.",
			WrongForm:        "Your appeal was filed on an unapproved form. The Department chooses the form. You do not.",
			WrongDeclaration: "Your opinion was declared as something other than what opinions are, as defined.",
			MissingWitness:   "Your appeal names no witness. An opinion with no one to agree with it is a monologue, which requires a different license.",
			SelfWitness:      "You cannot agree with yourself for licensing purposes.",
			WitnessUnknown:   "Your witness holds no file with this department. Their agreement carries no official weight.",
			NoConsent:        "Your witness has not signed an authorization naming you. Agreement must be expressed, not assumed.",
			ConsentRevoked:   "Your witness changed their mind. This is permitted, and in fact encouraged, by the Department.",
			Approved:         "Your appeal conforms. You are now licensed to have an opinion. The Department does not share it.",
		}
	case permitBusy:
		return permitDef{
			ID:         "busy",
			Code:       "BUSY",
			LawPrefix:  "B",
			Department: "Department of Employment & Leisure",
			Title:      "Certificate of Being Unemployed but Busy",
			Motto:      "Your time is important to us. Please hold.",
			Trick:      "block-height window and lunch closure",
			Laws: []string{
				"Mandatory Delay. Every applicant is delayed once by rejection before the matter is considered.",
				"Correct Form. Appeals shall be filed on the form listed in Schedule D against the sixth digit of the Case Reference.",
				"Declaration of Status. The appellant shall declare the Shift in effect at the block in which the appeal is filed, as set out in the Duty Roster (Schedule R). The Shift changes every one hundred blocks. The Shift number is the hundreds digit of the block height.",
				"Witness. As General Provision §7. One may not supervise oneself.",
				"Issuance. One Certificate per citizen. It is not a job offer. Please stop asking.",
				"Grace. An appeal declaring the Shift of the immediately preceding hundred blocks shall also be accepted, the Department itself being always one shift behind.",
				"Lunch. The Department is closed for Lunch during any hundred blocks whose Shift number equals the seventh digit of the appellant's Case Reference. Appeals filed during Lunch are returned unopened and are not counted, because Lunch is sacred.",
			},
			FormLaw: 2, DeclLaw: 3, WitnessLaw: 4, IssueLaw: 5,
			Initial:          "Your unemployment status has not yet been sufficiently delayed. It has now been delayed. Please continue being busy.",
			WrongForm:        "Your appeal was filed on the wrong form. The correct form is listed against your Case Reference, between meetings.",
			WrongDeclaration: "Your declared status was not recognised. The Department needs to know what you are doing, and when.",
			MissingWitness:   "Your appeal names no witness. Someone must confirm that you have been busy, ideally someone equally busy.",
			SelfWitness:      "You may not be your own reference. The Department has checked, and you are always available.",
			WitnessUnknown:   "Your witness holds no file with this department. Their schedule is suspiciously clear.",
			NoConsent:        "Your witness has not signed an authorization naming you. They are probably busy.",
			ConsentRevoked:   "Your witness revoked their authorization. Something came up.",
			Approved:         "Your appeal conforms. You are hereby certified as unemployed but busy. Please hold this certificate for the rest of your career.",
		}
	case permitForms:
		return permitDef{
			ID:         "forms",
			Code:       "FORMS",
			LawPrefix:  "F",
			Department: "Department of Forms and Formality",
			Title:      "Permit to Fill Out Forms",
			Motto:      "Please complete this form to request the form.",
			Trick:      "self-referential form and declaration",
			Laws: []string{
				"Prior Rejection. The Department cannot accept a request for a form without a form. Your request has been rejected on a form, which you may keep.",
				"Correct Form. Appeals shall be filed on form FORM-*WORD*-*N*, where *WORD* is the entry in Schedule W against the eighth digit of the Case Reference, and *N* is the total number of characters in the name of this form, *N* included.",
				"Declaration of Count. The appellant shall declare, in capital letters and in words, the number of the appeal being filed, this one included.",
				"Witness. As General Provision §7.",
				"Issuance. One Permit to Fill Out Forms per citizen. It authorises the holder to fill out forms, which they were already doing.",
			},
			FormLaw: 2, DeclLaw: 3, WitnessLaw: 4, IssueLaw: 5,
			Initial:          "Your request for permission to fill out forms was not submitted on a form. It has been rejected on one.",
			WrongForm:        "Your appeal was filed on a form the Department does not recognise as yours.",
			WrongDeclaration: "Your declaration did not state the number of this appeal, in words, in capital letters.",
			MissingWitness:   "Your appeal names no witness. Someone must watch you fill out the form.",
			SelfWitness:      "You may not witness your own paperwork. You would only approve of it.",
			WitnessUnknown:   "Your witness holds no file with this department and cannot be trusted near a form.",
			NoConsent:        "Your witness has not signed an authorization naming you. There is a form for that.",
			ConsentRevoked:   "Your witness revoked their authorization, in writing, on a form.",
			Approved:         "Your appeal conforms. You may now fill out forms, which you were already doing.",
		}
	case permitProcrastinate:
		return permitDef{
			ID:         "procrastinate",
			Code:       "LATER",
			LawPrefix:  "P",
			Department: "Department of Deferred Matters",
			Title:      "Licence to Procrastinate",
			Motto:      "We will get back to you.",
			Trick:      "inverse window, minimum delay and errata",
			OpensAt:    1797206400, // 2026-12-14 00:00 UTC
			Laws: []string{
				"Prior Postponement. Every application is postponed once, by rejection, before it is considered at a later date to be confirmed.",
				"Minimum Delay. No appeal shall be filed sooner than 1,000 blocks after the application. Filing early is evidence of not procrastinating.",
				"Opening Hours. The Licence to Procrastinate is issued only while the Department of Deferred Matters is at Lunch, under the lunch rule of B-07 applied to this file's Case Reference. At all other times the Department is too busy.",
				"Correct Form. Appeals shall be filed on the form listed in Schedule P against the second digit of the Case Reference.",
				"Declaration. The appellant shall declare the word `TOMORROW`.",
				"Witness. As General Provision §7.",
				"Issuance. One Licence per citizen, issued eventually.",
			},
			FormLaw: 4, DeclLaw: 5, WitnessLaw: 6, IssueLaw: 7,
			Initial:          "Your application has been postponed. A decision will be taken at a later date, to be confirmed.",
			WrongForm:        "Your appeal was filed on the wrong form. The Department will get back to you about which one.",
			WrongDeclaration: "Your declaration was not recognised. The Department has been meaning to tell you the right one.",
			MissingWitness:   "Your appeal names no witness. They are probably running late.",
			SelfWitness:      "You cannot vouch for your own delays.",
			WitnessUnknown:   "Your witness holds no file with this department. Their punctuality is suspicious.",
			NoConsent:        "Your witness has not signed an authorization naming you. They said they would get round to it.",
			ConsentRevoked:   "Your witness revoked their authorization. They will reconsider later.",
			Approved:         "Your appeal conforms. Your Licence to Procrastinate is issued, eventually, which is now.",
		}
	case permitExit:
		return permitDef{
			ID:         "exit",
			Code:       "EXIT",
			LawPrefix:  "X",
			Department: "Department of Departures",
			Title:      "Exit Visa",
			Motto:      "Leaving is permitted. Arriving was a mistake.",
			Trick:      "composition: your own credentials and notices are the inputs",
			OpensAt:    1797555600, // 2026-12-18 01:00 UTC
			Laws: []string{
				"Prior Refusal. Every request to leave is refused once, so that the citizen may reflect on what they are leaving.",
				"Eligibility. Only a citizen holding at least three other permits of this Bureau may appeal. The Bureau does not let strangers leave.",
				"Correct Form. The form is the credential ID of the appellant's own Permit to Touch Grass, with the word `B404` replaced by `EXIT`.",
				"Declaration of Mood. The appellant shall declare the entry in Schedule X against the sum of all eight digits of the Case Reference, keeping only the last digit of that sum.",
				"Witness. As General Provision §7.",
				"Issuance. One Exit Visa per citizen. It does not permit leaving.",
			},
			FormLaw: 3, DeclLaw: 4, WitnessLaw: 5, IssueLaw: 6,
			Initial:          "Your request to leave has been refused, so that you may reflect on what you are leaving.",
			WrongForm:        "Your appeal was not filed on the form law X-03 describes.",
			WrongDeclaration: "Your declared mood is not the one your Case Reference adds up to.",
			MissingWitness:   "Your appeal names no witness. Nobody leaves without being seen leaving.",
			SelfWitness:      "You may not see yourself out.",
			WitnessUnknown:   "Your witness holds no file with this department. They have clearly never tried to leave.",
			NoConsent:        "Your witness has not signed an authorization naming you. They may want you to stay.",
			ConsentRevoked:   "Your witness revoked their authorization. They will miss you.",
			Approved:         "Your appeal conforms. Your Exit Visa is issued. It does not permit leaving.",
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

// isOpen reports whether a permit's department is open at block time now
// (unix seconds).
func isOpen(p permitDef, now int64) bool {
	return now >= p.OpensAt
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
	case ReasonWrongForm, ReasonPersonalChoice, ReasonSelfDoubt:
		return lawCode(p, p.FormLaw)
	case ReasonSupersededForm:
		return lawCode(p, len(p.Laws))
	case ReasonBorrowedPaperwork:
		return "§1"
	case ReasonWrongDeclaration, ReasonUncorrectedText, ReasonStaleShift, ReasonOffByOne:
		return lawCode(p, p.DeclLaw)
	case ReasonMissingWitness, ReasonSelfWitness, ReasonWitnessUnknown, ReasonNoConsent, ReasonConsentRevoked:
		return lawCode(p, p.WitnessLaw)
	case ReasonApproved:
		return lawCode(p, p.IssueLaw)
	case ReasonReopened:
		return "§8"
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
	case ReasonBorrowedPaperwork:
		return "Paperwork borrowed from another citizen is void (General Provision §1)."
	case ReasonSupersededForm:
		return "Your appeal was filed on a form that was correct until a later law said otherwise."
	case ReasonUncorrectedText:
		return "Your declaration follows the text as printed. The text as printed has been corrected."
	case ReasonPersonalChoice:
		return "Your form reflects a personal choice. The Department does not accept personal choices."
	case ReasonStaleShift:
		return "Your declared shift is not the one in effect, nor the one before it."
	case ReasonSelfDoubt:
		return "Your form misstates its own length."
	case ReasonOffByOne:
		return "Your declaration miscounts this appeal."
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
	case ReasonReopened:
		return "Your file has been reopened under General Provision §8, with a new Case Reference and eight new appeals."
	}
	return ""
}

// nextStep is the plain-language advice printed under a notice.
func nextStep(p permitDef, reason string) string {
	switch reason {
	case ReasonPriorRejection, ReasonReopened:
		return "Read laws " + lawCode(p, 2) + " to " + lawCode(p, len(p.Laws)) + " and the General Provisions. " +
			"Then appeal with your own answers, naming a witness who authorized you or the Witness Pool (witness `POOL`)."
	case ReasonWrongForm, ReasonBorrowedPaperwork, ReasonSupersededForm, ReasonPersonalChoice, ReasonSelfDoubt:
		return "Consult law " + lawCode(p, p.FormLaw) + " and your Case Reference."
	case ReasonWrongDeclaration, ReasonUncorrectedText, ReasonStaleShift, ReasonOffByOne:
		return "Consult law " + lawCode(p, p.DeclLaw) + " and your Case Reference."
	case ReasonMissingWitness, ReasonWitnessUnknown:
		return "Name a witness who holds a file with this department (law " + lawCode(p, p.WitnessLaw) +
			"), or write `POOL` to be matched with a stranger from the Witness Pool."
	case ReasonSelfWitness:
		return "Name a different citizen as your witness, or write `POOL`."
	case ReasonNoConsent:
		return "Your witness must first sign AuthorizeWitness naming your address. Or write `POOL`."
	case ReasonConsentRevoked:
		return "Ask your witness to sign AuthorizeWitness again, find another witness, or write `POOL`."
	case ReasonApproved:
		return "Pay it forward: offer yourself to the Witness Pool, so a stranger can be approved."
	}
	return ""
}

// ---------------------------------------------------------------------------
// The Case Reference (General Provision §1).

// PolicySalt is mixed into every Case Reference. It is public, like
// everything else here: anyone can compute anyone's Case Reference, and the
// Bureau prints it on every notice anyway.
const PolicySalt = "B404-V2-THE-STAMP-IS-THE-POINT"

// caseDigits returns the eight digits of a citizen's Case Reference for a
// permit: the first eight bytes of
// sha256("<applicant>|<permitID>|<applyHeight>|<PolicySalt>"), each taken
// modulo 10. d[0] is the "first digit" of Definition D-3, d[7] the eighth.
// The digits are never stored: they are recomputed from the file's
// ApplyHeight.
func caseDigits(applicant address, permitID string, applyHeight int64) [8]int {
	h := sha256.Sum256([]byte(applicant.String() + "|" + permitID + "|" +
		strconv.FormatInt(applyHeight, 10) + "|" + PolicySalt))
	var d [8]int
	for i := 0; i < 8; i++ {
		d[i] = int(h[i]) % 10
	}
	return d
}

// caseRef renders the digits as a Case Reference, e.g. "G-4719-8203".
func caseRef(p permitDef, d [8]int) string {
	b := make([]byte, 0, 12)
	b = append(b, p.LawPrefix...)
	b = append(b, '-')
	for i := 0; i < 8; i++ {
		if i == 4 {
			b = append(b, '-')
		}
		b = append(b, byte('0'+d[i]))
	}
	return string(b)
}

// digit returns the n-th digit of a Case Reference, counted from one as
// Definition D-3 requires.
func digit(d [8]int, n int) int {
	return d[n-1]
}

// selfReferentialForm is the only form law F-02 accepts for a word:
// "FORM-<WORD>-<N>", where N is the length of the whole name, N included.
// "FORM-" is 5 characters and "-" one more, so with a two-digit N the
// length is 8 + len(word). Every word in Schedule W has at least 3 letters,
// so N always has two digits and the fixed point is unique.
func selfReferentialForm(word string) string {
	return "FORM-" + word + "-" + strconv.Itoa(8+len(word))
}

// shiftAt is the Shift number of law B-03 at a block height: its hundreds
// digit.
func shiftAt(height int64) int {
	return int((height / lunchBlocks) % 10)
}

// nextShiftStart is the first height of the next hundred blocks.
func nextShiftStart(height int64) int64 {
	return (height/lunchBlocks + 1) * lunchBlocks
}

// nextHeightWithShift is the first height after the current hundred blocks
// whose Shift number is s.
func nextHeightWithShift(height int64, s int) int64 {
	block := height / lunchBlocks
	ahead := int64((s - int(block%10) + 10) % 10)
	if ahead == 0 {
		ahead = 10
	}
	return (block + ahead) * lunchBlocks
}

// ---------------------------------------------------------------------------
// The evaluator.

// caseCtx is everything about an appeal, besides its answers and witness,
// that the evaluator needs. It is built by precheck.
type caseCtx struct {
	Digits  [8]int
	Attempt int   // number of this appeal, 1..MaxAppeals
	Height  int64 // block height of the appeal
	Month   int   // month of the block time, UTC, 1 to 12
	// Credentials holds the caller's credential ID per permit, "" where
	// none. Filled only for the Exit Visa, the only permit that reads it.
	Credentials [NumPermits]string
}

// witnessView is the minimum the evaluator needs to know about a witness.
type witnessView struct {
	Named        bool // a witness address, or POOL, was supplied
	Pool         bool // the witness comes from the Witness Pool
	Self         bool // the witness is the appellant
	HasRejection bool // the witness holds a file for this permit
	HasConsent   bool // a consent record exists for (appellant, witness)
	Active       bool // that consent is active (not revoked, not consumed)
	Revoked      bool // that consent was revoked
}

// poolView is the witness view of a usable pool offer. precheck only lets
// an appeal reach the evaluator with POOL when such an offer exists.
func poolView() witnessView {
	return witnessView{Named: true, Pool: true, HasRejection: true, HasConsent: true, Active: true}
}

// evaluateAppeal judges an appeal: the form, then the declaration, then the
// witness (V1 order); the first defect is the reason. It is pure: the
// caller decides what to persist. Only Appeal calls it; PreviewAppeal
// shares precheck and does not judge answers.
func evaluateAppeal(p permitDef, c caseCtx, form, declaration string, w witnessView) string {
	if r := checkForm(p, c, form); r != "" {
		return r
	}
	if r := checkDeclaration(p, c, declaration); r != "" {
		return r
	}
	if r := witnessReason(w); r != "" {
		return r
	}
	return ReasonApproved
}

// witnessReason returns the witness defect of an appeal, or "" if the
// witness is in order (General Provision §7). PreviewAppeal reports it too,
// since it reveals nothing about the answers.
func witnessReason(w witnessView) string {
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
	return ""
}

// expectedForm returns the form the law assigns to this case, or "" when
// no form can be correct (an Exit Visa without a Permit to Touch Grass).
func expectedForm(p permitDef, c caseCtx) string {
	d := c.Digits
	switch p.ID {
	case "grass":
		if isWinter(c.Month) {
			return scheduleB[digit(d, 1)] // G-06 prevails over G-02 (§4)
		}
		return scheduleA[digit(d, 1)]
	case "opinion":
		return scheduleC[digit(d, formOfChoiceDigit)] // O-02, D-1
	case "busy":
		return scheduleD[digit(d, 6)] // B-02
	case "forms":
		return selfReferentialForm(scheduleW[digit(d, 8)]) // F-02
	case "procrastinate":
		return scheduleP[digit(d, 2)] // P-04
	case "exit":
		grass := c.Credentials[permitGrass] // X-03
		if grass == "" {
			return ""
		}
		return strings.Replace(grass, "B404", "EXIT", 1)
	}
	return ""
}

// checkForm returns "" if form is this case's form, or the reason.
func checkForm(p permitDef, c caseCtx, form string) string {
	want := expectedForm(p, c)
	if want != "" && form == want {
		return ""
	}
	d := c.Digits
	switch p.ID {
	case "grass":
		if isWinter(c.Month) && form == scheduleA[digit(d, 1)] {
			return ReasonSupersededForm
		}
		if inSchedule(form, scheduleA) || inSchedule(form, scheduleB) {
			return ReasonBorrowedPaperwork
		}
	case "opinion":
		if form == "MY-CHOICE" {
			return ReasonPersonalChoice
		}
		if hasLower(form) {
			if up := strings.ToUpper(form); up != want && inSchedule(up, scheduleC) {
				return ReasonPersonalChoice
			}
		}
		if inSchedule(form, scheduleC) {
			return ReasonBorrowedPaperwork
		}
	case "busy":
		if inSchedule(form, scheduleD) {
			return ReasonBorrowedPaperwork
		}
	case "forms":
		prefix := "FORM-" + scheduleW[digit(d, 8)] + "-"
		if strings.HasPrefix(form, prefix) && isDigits(form[len(prefix):]) {
			return ReasonSelfDoubt
		}
		for _, w := range scheduleW {
			if form == selfReferentialForm(w) {
				return ReasonBorrowedPaperwork
			}
		}
	case "procrastinate":
		if inSchedule(form, scheduleP) {
			return ReasonBorrowedPaperwork
		}
	}
	return ReasonWrongForm
}

// selfDoubtClaim returns the number a SELF_DOUBT form claims for itself.
func selfDoubtClaim(c caseCtx, form string) string {
	prefix := "FORM-" + scheduleW[digit(c.Digits, 8)] + "-"
	if !strings.HasPrefix(form, prefix) {
		return ""
	}
	return form[len(prefix):]
}

// checkDeclaration returns "" if declaration is correct, or the reason.
func checkDeclaration(p permitDef, c caseCtx, declaration string) string {
	d := c.Digits
	switch p.ID {
	case "grass":
		if declaration == scheduleL[digit(d, 2)] { // G-03
			return ""
		}
	case "opinion":
		if declaration == scheduleT[digit(d, opinionTruthDigit)] { // O-03, D-2, Erratum O-1
			return ""
		}
		if declaration == scheduleT[digit(d, truthDigitPrinted)] {
			return ReasonUncorrectedText
		}
	case "busy":
		shift := shiftAt(c.Height)
		prev := (shift + 9) % 10
		if declaration == scheduleR[shift] || declaration == scheduleR[prev] { // B-03, B-06
			return ""
		}
		if inSchedule(declaration, scheduleR) {
			return ReasonStaleShift
		}
	case "forms":
		if c.Attempt >= 1 && c.Attempt <= MaxAppeals && declaration == numberWords[c.Attempt] { // F-03
			return ""
		}
		if declaration != "" && (isNumberWord(declaration, c.Attempt-1) || isNumberWord(declaration, c.Attempt+1)) {
			return ReasonOffByOne
		}
	case "procrastinate":
		if declaration == erratumP1Declaration { // P-05, Erratum P-1
			return ""
		}
		if declaration == printedP05Declaration {
			return ReasonUncorrectedText
		}
	case "exit":
		if declaration == scheduleX[digitSum(d)%10] { // X-04
			return ""
		}
	}
	return ReasonWrongDeclaration
}

// isNumberWord reports whether s spells n (1..MaxAppeals) for law F-03.
func isNumberWord(s string, n int) bool {
	return n >= 1 && n <= MaxAppeals && s == numberWords[n]
}

func digitSum(d [8]int) int {
	sum := 0
	for _, x := range d {
		sum += x
	}
	return sum
}

// expectedDeclaration returns the declaration the law requires for this
// case (for busy, the current Shift; the preceding one is also accepted).
// Used by tests; nothing renders it.
func expectedDeclaration(p permitDef, c caseCtx) string {
	d := c.Digits
	switch p.ID {
	case "grass":
		return scheduleL[digit(d, 2)]
	case "opinion":
		return scheduleT[digit(d, opinionTruthDigit)]
	case "busy":
		return scheduleR[shiftAt(c.Height)]
	case "forms":
		if c.Attempt >= 1 && c.Attempt <= MaxAppeals {
			return numberWords[c.Attempt]
		}
	case "procrastinate":
		return erratumP1Declaration
	case "exit":
		return scheduleX[digitSum(d)%10]
	}
	return ""
}

func hasLower(s string) bool {
	for i := 0; i < len(s); i++ {
		if s[i] >= 'a' && s[i] <= 'z' {
			return true
		}
	}
	return false
}

func isDigits(s string) bool {
	if len(s) == 0 || len(s) > 4 {
		return false
	}
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return false
		}
	}
	return true
}

// ---------------------------------------------------------------------------
// Argument shapes.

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

// isWitnessArg reports whether s is an acceptable witness argument: empty,
// POOL, or a canonical address.
func isWitnessArg(s string) bool {
	return s == "" || s == PoolWitness || isCanonicalAddress(s)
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
