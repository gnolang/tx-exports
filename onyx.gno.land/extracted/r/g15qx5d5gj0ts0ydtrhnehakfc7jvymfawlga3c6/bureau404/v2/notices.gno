package bureau404

import "strings"

// notices.gno holds the escalating rejection notices (DESIGN_V2 section
// 2.6). A notice's text is computed at render time from the stored outcome
// (applicant, permit, reason, attempt and case height): no text is stored.
//
// Tiers, by the number of the appeal the notice answers:
//
//	1 (application, appeals 1-3)  NOTICE OF REJECTION  reason text and law
//	2 (appeals 4-6)               SECOND NOTICE        adds the Clerk's clue
//	3 (appeals 7-8)               FINAL NOTICE         adds the digit and schedule
//
// No clue ever states an answer: clues name laws, gazette files, digits
// and schedules, never an entry of a schedule (notices_test.gno checks it).

const (
	tierHeader1 = "NOTICE OF REJECTION"
	tierHeader2 = "SECOND NOTICE"
	tierHeader3 = "FINAL NOTICE"

	approvalHeader = "NOTICE OF ADMINISTRATIVE SURRENDER"
	reopenHeader   = "NOTICE OF REOPENING"
)

// noticeTier returns the tier of a rejection notice for an appeal number
// (0 for the application or a reopening).
func noticeTier(attempt int) int {
	switch {
	case attempt <= 3:
		return 1
	case attempt <= 6:
		return 2
	}
	return 3
}

// noticeHeader returns the header printed on a notice.
func noticeHeader(o outcome) string {
	switch o.Reason {
	case ReasonApproved:
		return approvalHeader
	case ReasonReopened:
		return reopenHeader
	}
	switch noticeTier(o.Attempt) {
	case 2:
		return tierHeader2
	case 3:
		return tierHeader3
	}
	return tierHeader1
}

// caseRefLine is printed on the notice that opens a file (the application,
// or a reopening, which issues a new Case Reference).
func caseRefLine(ref string) string {
	return "Your Case Reference is `" + ref + "`. Keep it. It is the only thing the Bureau will ever give you."
}

// outcomeCaseRef is the Case Reference in force when the outcome was
// recorded.
func outcomeCaseRef(o outcome) string {
	p := permitByIndex(o.PermitIdx)
	return caseRef(p, caseDigits(o.Applicant, p.ID, o.CaseHeight))
}

// clue is the escalated clue for one permit and reason: Tier2 is shown from
// the second tier on, and Tier3 is added at the final tier.
type clue struct {
	Tier2 string
	Tier3 string
}

// clerkClue is the generic second-tier line, naming the law and where to
// read it, for the reasons the design's clue table does not list.
func clerkClue(law, where string) string {
	return "The Clerk has been instructed to draw your attention to " + law + " and to " + where + "."
}

// selfDoubtStored is the stored-notice version of the SELF_DOUBT clue: the
// return value of Appeal carries the two numbers, the notice omits them.
const selfDoubtStored = "The form you filed does not have the length it claims to have. " +
	"The Department cannot accept a form that lies about itself."

// clueFor returns the clue for a rejection. attempt is the number of the
// appeal the notice answers. Reasons without a clue (the application,
// witness reasons) return an empty clue: their next step says what to do.
func clueFor(p permitDef, reason string, attempt int) clue {
	if reason == ReasonBorrowedPaperwork {
		return clue{
			"This form belongs to someone else. The Bureau does not accept borrowed paperwork (§1).",
			"Your answers derive from your own Case Reference. Theirs are theirs.",
		}
	}
	switch p.ID {
	case "grass":
		switch reason {
		case ReasonWrongForm:
			return clue{
				"The Clerk draws your attention to G-02 and, separately, to the calendar.",
				"It is winter. Laws numbered higher than G-02 exist. §4 exists.",
			}
		case ReasonSupersededForm:
			return clue{
				"You complied with G-02. G-02 was overruled by G-06 in the same breath. See §4.",
				"Schedule B. First digit. The Clerk has said too much.",
			}
		case ReasonWrongDeclaration:
			return clue{
				"Grass is generally found in one place. Schedule L lists the acceptable names for it.",
				"Second digit. Schedule L. Capital letters.",
			}
		}
	case "opinion":
		switch reason {
		case ReasonWrongForm:
			return clue{
				"Your choice of form has been noted and disregarded, as defined.",
				"The definition of 'Form of Choice' is in definitions.gno, D-1. It is not your choice.",
			}
		case ReasonPersonalChoice:
			return clue{
				"The Department appreciates your choice and has replaced it with its own.",
				"D-1. Third digit. Schedule C.",
			}
		case ReasonWrongDeclaration:
			return clue{
				"Truthfully is a defined term. You used the ordinary meaning, which is not recognised here.",
				"D-2 says the fourth digit. D-2 is wrong. Errata exist.",
			}
		case ReasonUncorrectedText:
			return clue{
				"You relied on D-2 as printed. The Bureau never relies on anything as printed.",
				"errata.gno, Erratum O-1.",
			}
		}
	case "busy":
		switch reason {
		case ReasonWrongForm:
			return clue{clerkClue("B-02", "Schedule D in schedules.gno"), "Sixth digit. Schedule D."}
		case ReasonWrongDeclaration:
			return clue{
				"The Department needs to know what it is doing right now. So do you.",
				"Hundreds digit of the block height. Schedule R. You may be one shift late.",
			}
		case ReasonStaleShift:
			return clue{
				"That shift has ended. The Department has moved on, and so should your declaration.",
				"B-06 allows one shift of lateness. Not two.",
			}
		}
	case "forms":
		switch reason {
		case ReasonWrongForm:
			return clue{clerkClue("F-02", "Schedule W in schedules.gno"), "Eighth digit. Schedule W."}
		case ReasonSelfDoubt:
			return clue{
				selfDoubtStored,
				"Count every character of the form name, including the number you are about to write.",
			}
		case ReasonOffByOne:
			return clue{
				"You did not count this one. This one counts. Everything counts.",
				"This is appeal number " + itoa(attempt) + ". Write it in words.",
			}
		case ReasonWrongDeclaration:
			return clue{clerkClue("F-03", "the number of this appeal"), "This is appeal number " + itoa(attempt) + ". Write it in words."}
		}
	case "procrastinate":
		switch reason {
		case ReasonWrongForm:
			return clue{clerkClue("P-04", "Schedule P in schedules.gno"), "Second digit. Schedule P."}
		case ReasonWrongDeclaration, ReasonUncorrectedText:
			return clue{clerkClue("P-05", "errata.gno"), "errata.gno, Erratum P-1."}
		}
	case "exit":
		switch reason {
		case ReasonWrongForm:
			return clue{clerkClue("X-03", "your own credentials, listed on your citizen page"), "Your Permit to Touch Grass. X-03 names the word to replace."}
		case ReasonWrongDeclaration:
			return clue{clerkClue("X-04", "Schedule X in schedules.gno"), "All eight digits, added. The last digit of the sum. Schedule X."}
		}
	}
	return clue{}
}

// noticeClues returns the clue lines a rejection notice shows at its tier.
func noticeClues(o outcome) []string {
	if o.Status() != StatusRejected || o.Reason == ReasonPriorRejection {
		return nil
	}
	c := clueFor(permitByIndex(o.PermitIdx), o.Reason, o.Attempt)
	var out []string
	tier := noticeTier(o.Attempt)
	if tier >= 2 && c.Tier2 != "" {
		out = append(out, c.Tier2)
	}
	if tier >= 3 && c.Tier3 != "" {
		out = append(out, c.Tier3)
	}
	return out
}

// writeNoticeBody writes the text of a notice under its header block: the
// law and reason text, the clues of its tier, the Case Reference for a
// notice that opens a file, and the next step.
func writeNoticeBody(b *strings.Builder, o outcome) {
	p := permitByIndex(o.PermitIdx)
	law := reasonLaw(p, o.Reason)
	b.WriteString("**" + noticeHeader(o) + ".** **" + law + ".** " + reasonText(p, o.Reason) + "\n\n")
	for _, c := range noticeClues(o) {
		b.WriteString("> " + c + "\n>\n")
	}
	if len(noticeClues(o)) > 0 {
		b.WriteString("> *The Clerk*\n\n")
	}
	if o.Reason == ReasonPriorRejection || o.Reason == ReasonReopened {
		b.WriteString(caseRefLine(outcomeCaseRef(o)) + "\n\n")
	}
	if step := nextStep(p, o.Reason); step != "" {
		b.WriteString("**Next step:** " + step + "\n\n")
	}
}
