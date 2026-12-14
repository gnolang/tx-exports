package bureau404

import (
	"strings"
	"testing"
)

// rules_test.gno tests the pure evaluator with hand-written Case Reference
// digits: the worked example of DESIGN_V2, 4 7 1 9 8 2 0 3.

var exampleDigits = [8]int{4, 7, 1, 9, 8, 2, 0, 3}

// exampleCase is the worked example at height 5000 (Shift 0), first appeal.
func exampleCase(month int) caseCtx {
	return caseCtx{Digits: exampleDigits, Attempt: 1, Height: 5000, Month: month}
}

// judge evaluates answers with a witness in order.
func judge(permitID string, c caseCtx, form, declaration string) string {
	p, _, ok := lookupPermit(permitID)
	if !ok {
		panic("unknown permit " + permitID)
	}
	return evaluateAppeal(p, c, form, declaration, poolView())
}

func TestEvaluatorDesignExample(t *testing.T) {
	g, _, _ := lookupPermit("grass")
	expectEq(t, "case ref", "G-4719-8203", caseRef(g, exampleDigits))

	winter, summer := exampleCase(12), exampleCase(7)
	expectEq(t, "grass winter", ReasonApproved, judge("grass", winter, "FORM-THAW-0", "OFF-SCREEN"))
	expectEq(t, "grass summer", ReasonApproved, judge("grass", summer, "FORM-12B", "OFF-SCREEN"))
	expectEq(t, "opinion", ReasonApproved, judge("opinion", summer, "FORM-101", "SECONDHAND"))
	expectEq(t, "busy", ReasonApproved, judge("busy", summer, "FORM-10TO6", "OCCUPIED"))
	expectEq(t, "forms", ReasonApproved, judge("forms", summer, "FORM-PAPERCLIP-17", "ONE"))
	expectEq(t, "procrastinate", ReasonApproved, judge("procrastinate", winter, "FORM-SNOOZE", "MONDAY"))
	exit := exampleCase(12)
	exit.Credentials[permitGrass] = "B404-V2-GRASS-7"
	expectEq(t, "exit", ReasonApproved, judge("exit", exit, "EXIT-V2-GRASS-7", "SUSPICIOUS"))

	// expectedForm and expectedDeclaration agree with the evaluator.
	for i := range permitIDs {
		p := permitByIndex(i)
		c := exampleCase(12)
		c.Credentials[permitGrass] = "B404-V2-GRASS-7"
		expectEq(t, "expected answers "+p.ID, ReasonApproved,
			evaluateAppeal(p, c, expectedForm(p, c), expectedDeclaration(p, c), poolView()))
	}
}

func TestGrassWinterUsesScheduleB(t *testing.T) {
	for _, m := range []int{12, 1, 2} {
		c := exampleCase(m)
		expectEq(t, "winter "+itoa(m), ReasonApproved, judge("grass", c, scheduleB[4], "OFF-SCREEN"))
		expectEq(t, "expected "+itoa(m), scheduleB[4], expectedForm(permitByIndex(permitGrass), c))
	}
}

func TestGrassSummerUsesScheduleA(t *testing.T) {
	for m := 3; m <= 11; m++ {
		c := exampleCase(m)
		expectEq(t, "summer "+itoa(m), ReasonApproved, judge("grass", c, scheduleA[4], "OFF-SCREEN"))
		// Out of season, the winter form is someone else's paperwork.
		expectEq(t, "winter form in "+itoa(m), ReasonBorrowedPaperwork, judge("grass", c, scheduleB[4], "OFF-SCREEN"))
	}
}

func TestGrassSupersededFormRule(t *testing.T) {
	g := permitByIndex(permitGrass)
	for _, m := range []int{12, 1, 2} {
		expectEq(t, "superseded "+itoa(m), ReasonSupersededForm, judge("grass", exampleCase(m), "FORM-12B", "OFF-SCREEN"))
	}
	expectEq(t, "law", "G-06", reasonLaw(g, ReasonSupersededForm))
	// Another row of either schedule is borrowed, in any season.
	expectEq(t, "other A row", ReasonBorrowedPaperwork, judge("grass", exampleCase(12), "FORM-404", "OFF-SCREEN"))
	expectEq(t, "other B row", ReasonBorrowedPaperwork, judge("grass", exampleCase(12), "FORM-FROST-1", "OFF-SCREEN"))
	expectEq(t, "lowercase", ReasonWrongForm, judge("grass", exampleCase(12), "form-thaw-0", "OFF-SCREEN"))
}

func TestGrassWrongDeclarationRule(t *testing.T) {
	c := exampleCase(7)
	expectEq(t, "indoors", ReasonWrongDeclaration, judge("grass", c, "FORM-12B", "INDOORS"))
	expectEq(t, "other row", ReasonWrongDeclaration, judge("grass", c, "FORM-12B", "OUTDOORS"))
	expectEq(t, "lowercase", ReasonWrongDeclaration, judge("grass", c, "FORM-12B", "off-screen"))
	expectEq(t, "law", "G-03", reasonLaw(permitByIndex(permitGrass), ReasonWrongDeclaration))
}

func TestOpinionDefinitionForm(t *testing.T) {
	c := exampleCase(7)
	// D-1: the third digit (1) of Schedule C, not the first.
	expectEq(t, "form of choice", ReasonApproved, judge("opinion", c, "FORM-101", "SECONDHAND"))
	expectEq(t, "first digit", ReasonBorrowedPaperwork, judge("opinion", c, scheduleC[4], "SECONDHAND"))
	expectEq(t, "other row", ReasonBorrowedPaperwork, judge("opinion", c, "FORM-1984", "SECONDHAND"))
	expectEq(t, "own form lowercase", ReasonWrongForm, judge("opinion", c, "form-101", "SECONDHAND"))
	expectEq(t, "nonsense", ReasonWrongForm, judge("opinion", c, "FORM-OPINION", "SECONDHAND"))
}

func TestOpinionErratumApplied(t *testing.T) {
	c := exampleCase(7)
	// Erratum O-1: the fifth digit (8), not the fourth (9).
	expectEq(t, "fifth digit", ReasonApproved, judge("opinion", c, "FORM-101", scheduleT[8]))
	expectEq(t, "fourth digit", ReasonUncorrectedText, judge("opinion", c, "FORM-101", scheduleT[9]))
	expectEq(t, "other row", ReasonWrongDeclaration, judge("opinion", c, "FORM-101", "SUBJECTIVE"))
	expectEq(t, "law", "O-03", reasonLaw(permitByIndex(permitOpinion), ReasonUncorrectedText))
}

func TestOpinionPersonalChoice(t *testing.T) {
	c := exampleCase(7)
	expectEq(t, "my choice", ReasonPersonalChoice, judge("opinion", c, "MY-CHOICE", "SECONDHAND"))
	expectEq(t, "lowercase other row", ReasonPersonalChoice, judge("opinion", c, "form-1984", "SECONDHAND"))
	expectEq(t, "mixed case other row", ReasonPersonalChoice, judge("opinion", c, "Form-Imho", "SECONDHAND"))
	expectEq(t, "law", "O-02", reasonLaw(permitByIndex(permitOpinion), ReasonPersonalChoice))
	// The form is judged first.
	expectEq(t, "form first", ReasonPersonalChoice, judge("opinion", c, "MY-CHOICE", scheduleT[9]))
}

func TestBusyShiftRules(t *testing.T) {
	c := exampleCase(7) // height 5000: Shift 0
	expectEq(t, "current", ReasonApproved, judge("busy", c, "FORM-10TO6", "OCCUPIED"))
	expectEq(t, "previous", ReasonApproved, judge("busy", c, "FORM-10TO6", "WRAPPING-UP"))
	expectEq(t, "next", ReasonStaleShift, judge("busy", c, "FORM-10TO6", "IN-A-MEETING"))
	expectEq(t, "two back", ReasonStaleShift, judge("busy", c, "FORM-10TO6", "HEADS-DOWN"))
	expectEq(t, "not on roster", ReasonWrongDeclaration, judge("busy", c, "FORM-10TO6", "BUSY"))
	c.Height = 5399 // Shift 3
	expectEq(t, "shift 3", ReasonApproved, judge("busy", c, "FORM-10TO6", "AT-LUNCH"))
	expectEq(t, "shift 2", ReasonApproved, judge("busy", c, "FORM-10TO6", "ON-A-CALL"))
	expectEq(t, "shift 0 is stale at 3", ReasonStaleShift, judge("busy", c, "FORM-10TO6", "OCCUPIED"))
	expectEq(t, "borrowed", ReasonBorrowedPaperwork, judge("busy", c, "FORM-9TO5", "AT-LUNCH"))
	expectEq(t, "law", "B-03", reasonLaw(permitByIndex(permitBusy), ReasonStaleShift))
}

func TestShiftArithmetic(t *testing.T) {
	expectEq(t, "shift 0", "0", itoa(shiftAt(5000)))
	expectEq(t, "shift 9", "9", itoa(shiftAt(4999)))
	expectEq(t, "shift 3", "3", itoa(shiftAt(12345)))
	expectEq(t, "next start", "5100", i64toa(nextShiftStart(5000)))
	expectEq(t, "next start end", "5100", i64toa(nextShiftStart(5099)))
	expectEq(t, "next shift 4", "5400", i64toa(nextHeightWithShift(5000, 4)))
	expectEq(t, "next shift 0 from 0", "6000", i64toa(nextHeightWithShift(5000, 0)))
	expectEq(t, "next shift 9", "4900", i64toa(nextHeightWithShift(4210, 9)))
}

func TestFormsRules(t *testing.T) {
	c := exampleCase(7) // eighth digit 3: PAPERCLIP
	expectEq(t, "fixed point", ReasonApproved, judge("forms", c, "FORM-PAPERCLIP-17", "ONE"))
	expectEq(t, "self doubt", ReasonSelfDoubt, judge("forms", c, "FORM-PAPERCLIP-16", "ONE"))
	expectEq(t, "self doubt 0", ReasonSelfDoubt, judge("forms", c, "FORM-PAPERCLIP-0", "ONE"))
	expectEq(t, "claim", "16", selfDoubtClaim(c, "FORM-PAPERCLIP-16"))
	expectEq(t, "not a number", ReasonWrongForm, judge("forms", c, "FORM-PAPERCLIP-N", "ONE"))
	expectEq(t, "borrowed", ReasonBorrowedPaperwork, judge("forms", c, "FORM-STAMP-13", "ONE"))
	expectEq(t, "other word wrong n", ReasonWrongForm, judge("forms", c, "FORM-STAMP-14", "ONE"))
	expectEq(t, "law", "F-02", reasonLaw(permitByIndex(permitForms), ReasonSelfDoubt))
}

func TestFormsDeclarationRule(t *testing.T) {
	c := exampleCase(7)
	for n := 1; n <= MaxAppeals; n++ {
		c.Attempt = n
		expectEq(t, "attempt "+itoa(n), ReasonApproved, judge("forms", c, "FORM-PAPERCLIP-17", numberWords[n]))
		if n > 1 {
			expectEq(t, "minus one "+itoa(n), ReasonOffByOne, judge("forms", c, "FORM-PAPERCLIP-17", numberWords[n-1]))
		}
		if n < MaxAppeals {
			expectEq(t, "plus one "+itoa(n), ReasonOffByOne, judge("forms", c, "FORM-PAPERCLIP-17", numberWords[n+1]))
		}
	}
	c.Attempt = 1
	expectEq(t, "zero", ReasonWrongDeclaration, judge("forms", c, "FORM-PAPERCLIP-17", ""))
	expectEq(t, "digits", ReasonWrongDeclaration, judge("forms", c, "FORM-PAPERCLIP-17", "1"))
	expectEq(t, "lowercase", ReasonWrongDeclaration, judge("forms", c, "FORM-PAPERCLIP-17", "one"))
	c.Attempt = 4
	expectEq(t, "two away", ReasonWrongDeclaration, judge("forms", c, "FORM-PAPERCLIP-17", "TWO"))
	expectEq(t, "nine", ReasonWrongDeclaration, judge("forms", c, "FORM-PAPERCLIP-17", "NINE"))
}

func TestProcrastinateRules(t *testing.T) {
	c := exampleCase(12) // second digit 7: FORM-SNOOZE
	expectEq(t, "erratum", ReasonApproved, judge("procrastinate", c, "FORM-SNOOZE", "MONDAY"))
	expectEq(t, "as printed", ReasonUncorrectedText, judge("procrastinate", c, "FORM-SNOOZE", "TOMORROW"))
	expectEq(t, "other", ReasonWrongDeclaration, judge("procrastinate", c, "FORM-SNOOZE", "LATER"))
	expectEq(t, "borrowed", ReasonBorrowedPaperwork, judge("procrastinate", c, "FORM-LATER", "MONDAY"))
	expectEq(t, "law", "P-05", reasonLaw(permitByIndex(permitProcrastinate), ReasonUncorrectedText))
	expectEq(t, "witness law", "P-06", reasonLaw(permitByIndex(permitProcrastinate), ReasonMissingWitness))
}

func TestExitRules(t *testing.T) {
	c := exampleCase(12)
	// Without a Permit to Touch Grass no form is correct.
	expectEq(t, "no grass", "", expectedForm(permitByIndex(permitExit), c))
	expectEq(t, "no grass form", ReasonWrongForm, judge("exit", c, "EXIT-V2-GRASS-7", "SUSPICIOUS"))
	expectEq(t, "empty form", ReasonWrongForm, judge("exit", c, "", "SUSPICIOUS"))
	c.Credentials[permitGrass] = "B404-V2-GRASS-7"
	expectEq(t, "x-03", ReasonApproved, judge("exit", c, "EXIT-V2-GRASS-7", "SUSPICIOUS"))
	expectEq(t, "grass id itself", ReasonWrongForm, judge("exit", c, "B404-V2-GRASS-7", "SUSPICIOUS"))
	expectEq(t, "another number", ReasonWrongForm, judge("exit", c, "EXIT-V2-GRASS-8", "SUSPICIOUS"))
	// X-04: 4+7+1+9+8+2+0+3 = 34, last digit 4.
	expectEq(t, "mood", "34", itoa(digitSum(exampleDigits)))
	expectEq(t, "wrong mood", ReasonWrongDeclaration, judge("exit", c, "EXIT-V2-GRASS-7", "FREE"))
	c.Digits = [8]int{9, 9, 9, 9, 9, 9, 9, 9} // 72
	expectEq(t, "mood 2", ReasonApproved, judge("exit", c, "EXIT-V2-GRASS-7", scheduleX[2]))
	c.Digits = [8]int{}
	expectEq(t, "mood 0", ReasonApproved, judge("exit", c, "EXIT-V2-GRASS-7", scheduleX[0]))
}

func TestEvaluatorOrder(t *testing.T) {
	p := permitByIndex(permitGrass)
	c := exampleCase(7)
	none := witnessView{}
	// Form, then declaration, then witness: the first defect wins.
	expectEq(t, "form first", ReasonWrongForm, evaluateAppeal(p, c, "X", "X", none))
	expectEq(t, "declaration second", ReasonWrongDeclaration, evaluateAppeal(p, c, "FORM-12B", "X", none))
	expectEq(t, "witness last", ReasonMissingWitness, evaluateAppeal(p, c, "FORM-12B", "OFF-SCREEN", none))
	views := []struct {
		w    witnessView
		want string
	}{
		{witnessView{Named: true, Self: true}, ReasonSelfWitness},
		{witnessView{Named: true}, ReasonWitnessUnknown},
		{witnessView{Named: true, HasRejection: true}, ReasonNoConsent},
		{witnessView{Named: true, HasRejection: true, HasConsent: true, Revoked: true}, ReasonConsentRevoked},
		{witnessView{Named: true, HasRejection: true, HasConsent: true}, ReasonNoConsent}, // used
		{witnessView{Named: true, HasRejection: true, HasConsent: true, Active: true}, ReasonApproved},
		{poolView(), ReasonApproved},
	}
	for i, v := range views {
		expectEq(t, "witness "+itoa(i), v.want, evaluateAppeal(p, c, "FORM-12B", "OFF-SCREEN", v.w))
	}
}

func TestReasonsHaveLawAndText(t *testing.T) {
	reasons := []string{
		ReasonPriorRejection, ReasonWrongForm, ReasonWrongDeclaration, ReasonBorrowedPaperwork,
		ReasonSupersededForm, ReasonUncorrectedText, ReasonPersonalChoice, ReasonStaleShift,
		ReasonSelfDoubt, ReasonOffByOne, ReasonMissingWitness, ReasonSelfWitness, ReasonWitnessUnknown,
		ReasonNoConsent, ReasonConsentRevoked, ReasonApproved, ReasonReopened,
	}
	for i := range permitIDs {
		p := permitByIndex(i)
		if len(p.Laws) < p.IssueLaw || p.FormLaw == 0 || p.DeclLaw == 0 || p.WitnessLaw == 0 {
			t.Fatalf("%s: law numbers out of range", p.ID)
		}
		for _, r := range reasons {
			if reasonText(p, r) == "" {
				t.Fatalf("%s/%s: no text", p.ID, r)
			}
			law := reasonLaw(p, r)
			if !strings.HasPrefix(law, p.LawPrefix+"-0") && !strings.HasPrefix(law, "§") {
				t.Fatalf("%s/%s: bad law %q", p.ID, r, law)
			}
		}
	}
	expectEq(t, "borrowed", "§1", reasonLaw(permitByIndex(permitOpinion), ReasonBorrowedPaperwork))
	expectEq(t, "reopened", "§8", reasonLaw(permitByIndex(permitBusy), ReasonReopened))
}
