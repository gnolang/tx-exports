package bureau404

import (
	"strings"
	"testing"
)

func TestNoticeTiers(t *testing.T) {
	want := []int{1, 1, 1, 1, 2, 2, 2, 3, 3}
	for attempt, tier := range want {
		if got := noticeTier(attempt); got != tier {
			t.Fatalf("attempt %d: tier %d, want %d", attempt, got, tier)
		}
	}
	o := outcome{Applicant: alice, PermitIdx: permitGrass, Reason: ReasonWrongForm}
	for attempt, header := range []string{tierHeader1, tierHeader1, tierHeader1, tierHeader1, tierHeader2, tierHeader2, tierHeader2, tierHeader3, tierHeader3} {
		o.Attempt = attempt
		expectEq(t, "header "+itoa(attempt), header, noticeHeader(o))
	}
	o.Reason, o.Attempt = ReasonApproved, 8
	expectEq(t, "approval", approvalHeader, noticeHeader(o))
	o.Reason, o.Attempt = ReasonReopened, 0
	expectEq(t, "reopen", reopenHeader, noticeHeader(o))
}

func TestNoticeCluesEscalate(t *testing.T) {
	o := outcome{Applicant: alice, PermitIdx: permitGrass, Reason: ReasonSupersededForm}
	for attempt := 1; attempt <= 3; attempt++ {
		o.Attempt = attempt
		if c := noticeClues(o); len(c) != 0 {
			t.Fatalf("tier 1 must show no clue: %v", c)
		}
	}
	o.Attempt = 5
	if c := noticeClues(o); len(c) != 1 || c[0] != "You complied with G-02. G-02 was overruled by G-06 in the same breath. See §4." {
		t.Fatalf("tier 2: %v", c)
	}
	o.Attempt = 8
	if c := noticeClues(o); len(c) != 2 || c[1] != "Schedule B. First digit. The Clerk has said too much." {
		t.Fatalf("tier 3: %v", c)
	}
	// The application and approvals carry no clue; witness reasons neither.
	for _, r := range []string{ReasonPriorRejection, ReasonApproved, ReasonReopened, ReasonMissingWitness, ReasonNoConsent} {
		o.Reason = r
		if c := noticeClues(o); len(c) != 0 {
			t.Fatalf("%s: unexpected clue %v", r, c)
		}
	}
	// OFF_BY_ONE names the appeal number, in digits.
	o = outcome{Applicant: alice, PermitIdx: permitForms, Reason: ReasonOffByOne, Attempt: 7}
	if c := noticeClues(o); len(c) != 2 || c[1] != "This is appeal number 7. Write it in words." {
		t.Fatalf("off by one: %v", c)
	}
	// The stored SELF_DOUBT clue has no numbers.
	o.Reason, o.Attempt = ReasonSelfDoubt, 4
	if c := noticeClues(o); len(c) != 1 || strings.ContainsAny(c[0], "0123456789") {
		t.Fatalf("self doubt: %v", c)
	}
}

// TestCluesNeverStateAnAnswer: no clue of any permit, reason or tier
// contains an entry of any schedule, an erratum's word or a number word.
func TestCluesNeverStateAnAnswer(t *testing.T) {
	reasons := []string{
		ReasonWrongForm, ReasonWrongDeclaration, ReasonBorrowedPaperwork, ReasonSupersededForm,
		ReasonUncorrectedText, ReasonPersonalChoice, ReasonStaleShift, ReasonSelfDoubt, ReasonOffByOne,
		ReasonMissingWitness, ReasonSelfWitness, ReasonWitnessUnknown, ReasonNoConsent, ReasonConsentRevoked,
	}
	var answers []string
	for _, sched := range [][scheduleRows]string{scheduleA, scheduleB, scheduleL, scheduleC, scheduleT, scheduleD, scheduleR, scheduleW, scheduleP, scheduleX} {
		for _, e := range sched {
			answers = append(answers, e)
		}
	}
	answers = append(answers, erratumP1Declaration, printedP05Declaration, "EXIT-")
	for _, w := range numberWords {
		if w != "" {
			answers = append(answers, w)
		}
	}
	withClue := 0
	for i := range permitIDs {
		p := permitByIndex(i)
		for _, r := range reasons {
			for attempt := 1; attempt <= MaxAppeals; attempt++ {
				o := outcome{Applicant: alice, PermitIdx: i, Reason: r, Attempt: attempt}
				for _, c := range noticeClues(o) {
					withClue++
					for _, a := range answers {
						if strings.Contains(c, a) {
							t.Fatalf("%s/%s/%d: clue %q states %q", p.ID, r, attempt, c, a)
						}
					}
				}
			}
		}
	}
	if withClue == 0 {
		t.Fatalf("no clues checked")
	}
	// Every answer-bearing reason of every permit has both tiers of clue.
	parts := map[string][]string{
		"grass":         {ReasonWrongForm, ReasonSupersededForm, ReasonWrongDeclaration, ReasonBorrowedPaperwork},
		"opinion":       {ReasonWrongForm, ReasonPersonalChoice, ReasonWrongDeclaration, ReasonUncorrectedText, ReasonBorrowedPaperwork},
		"busy":          {ReasonWrongForm, ReasonWrongDeclaration, ReasonStaleShift, ReasonBorrowedPaperwork},
		"forms":         {ReasonWrongForm, ReasonSelfDoubt, ReasonWrongDeclaration, ReasonOffByOne, ReasonBorrowedPaperwork},
		"procrastinate": {ReasonWrongForm, ReasonWrongDeclaration, ReasonUncorrectedText, ReasonBorrowedPaperwork},
		"exit":          {ReasonWrongForm, ReasonWrongDeclaration},
	}
	for id, rs := range parts {
		p, _, _ := lookupPermit(id)
		for _, r := range rs {
			if c := clueFor(p, r, 7); c.Tier2 == "" || c.Tier3 == "" {
				t.Fatalf("%s/%s: missing clue", id, r)
			}
		}
	}
}

func TestNoticeBodyCaseRef(t *testing.T) {
	o := outcome{ID: 1, Applicant: alice, PermitIdx: permitOpinion, Reason: ReasonPriorRejection, CaseHeight: 77}
	var b strings.Builder
	writeNoticeBody(&b, o)
	ref := caseRef(permitByIndex(permitOpinion), caseDigits(alice, "opinion", 77))
	expectContains(t, "initial", b.String(), "Your Case Reference is `"+ref+"`. Keep it. It is the only thing the Bureau will ever give you.")
	expectContains(t, "initial text", b.String(), permitByIndex(permitOpinion).Initial)
	expectContains(t, "law", b.String(), "**O-01.**")

	o = outcome{ID: 9, Applicant: alice, PermitIdx: permitOpinion, Reason: ReasonUncorrectedText, Attempt: 8, CaseHeight: 77}
	b.Reset()
	writeNoticeBody(&b, o)
	expectContains(t, "final", b.String(), "**FINAL NOTICE.**")
	expectContains(t, "tier 3", b.String(), "errata.gno, Erratum O-1.")
	expectNotContains(t, "no case ref on appeals", b.String(), "Your Case Reference")
}
