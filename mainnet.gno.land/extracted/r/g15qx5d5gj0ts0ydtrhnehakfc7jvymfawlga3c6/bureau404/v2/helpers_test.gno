package bureau404

import (
	"chain/runtime"
	"strconv"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
)

var (
	alice   = testutils.TestAddress("alice")
	bob     = testutils.TestAddress("bob")
	charlie = testutils.TestAddress("charlie")
	dave    = testutils.TestAddress("dave")
)

// Block times used by the tests (unix seconds, UTC).
var (
	julyTime    = time.Date(2026, time.July, 1, 12, 0, 0, 0, time.UTC)
	januaryTime = time.Date(2027, time.January, 5, 12, 0, 0, 0, time.UTC)
	beforeWeek1 = time.Date(2026, time.December, 13, 23, 59, 0, 0, time.UTC)
	afterWeek2  = time.Date(2026, time.December, 18, 1, 0, 0, 0, time.UTC)
)

// setBlockTime moves the block clock. The block clock is part of the chain
// context, not of a call frame, so a helper may set it; the caller must
// still call testing.SetRealm afterwards, in the test function itself.
func setBlockTime(t time.Time) {
	ctx := testing.GetContext()
	ctx.Time = t
	testing.SetContext(ctx)
}

// baseHeight is the block height every test starts from, so Case
// References, and therefore answers, are the same on every run.
const baseHeight = 5000

// freshBureau empties the Bureau and sets the block clock and height. The
// caller must then call testing.SetRealm in the test function itself.
func freshBureau(at time.Time) {
	resetState()
	ctx := testing.GetContext()
	ctx.Time = at
	ctx.Height = baseHeight
	testing.SetContext(ctx)
}

// skipTo advances the chain to height h (never backwards).
func skipTo(h int64) {
	if d := h - runtime.ChainHeight(); d > 0 {
		testing.SkipHeights(d)
	}
}

// readyHeight moves the chain forward, if needed, to a height at which
// who's department accepts appeals: outside Lunch for busy (B-07), and for
// procrastinate after the Minimum Delay and during Lunch (P-02, P-03).
func readyHeight(who address, permitID string) {
	_, idx, _ := lookupPermit(permitID)
	app := getApplication(idx, who)
	if app == nil {
		return
	}
	h := runtime.ChainHeight()
	lunch := digit(caseOf(app), 7)
	switch idx {
	case permitBusy:
		if shiftAt(h) == lunch {
			testing.SetHeight(nextShiftStart(h))
		}
	case permitProcrastinate:
		if e := app.ApplyHeight + MinimumDelayBlocks; h < e {
			h = e
		}
		if shiftAt(h) != lunch {
			h = nextHeightWithShift(h, lunch)
		}
		testing.SetHeight(h)
	}
}

// approve runs the named-witness happy path: both apply (a repeat Apply
// changes nothing), the witness authorizes, the applicant files their own
// answers at a height their department accepts.
func approve(cur realm, t *testing.T, applicant, witness address, permitID string) string {
	t.Helper()
	testing.SetRealm(testing.NewUserRealm(applicant))
	Apply(cross(cur), permitID)
	testing.SetRealm(testing.NewUserRealm(witness))
	Apply(cross(cur), permitID)
	AuthorizeWitness(cross(cur), permitID, s(applicant))
	testing.SetRealm(testing.NewUserRealm(applicant))
	readyHeight(applicant, permitID)
	f, d := answers(applicant, permitID)
	r := Appeal(cross(cur), permitID, f, d, s(witness))
	if !strings.HasPrefix(r, "APPROVED:") {
		t.Fatalf("approve %s: %s", permitID, r)
	}
	return r
}

// answers returns the form and declaration the law requires of who for
// permitID right now, from the file's Case Reference, the block clock and
// the height, as precheck builds the case. Tests of the evaluator itself
// use hand-written digits instead (rules_test.gno).
func answers(who address, permitID string) (string, string) {
	p, idx, _ := lookupPermit(permitID)
	app := getApplication(idx, who)
	if app == nil {
		return "", ""
	}
	c := caseCtx{Digits: caseOf(app), Attempt: app.Appeals + 1, Height: runtime.ChainHeight(), Month: blockMonth()}
	if idx == permitExit {
		c.Credentials, _ = heldPermits(who)
	}
	return expectedForm(p, c), expectedDeclaration(p, c)
}

// refOf returns the Case Reference of who's file for permitID.
func refOf(who address, permitID string) string {
	return GetCaseRef(who.String(), permitID)
}

// dumpState serializes every persistent record, so tests can assert that a
// call changed nothing at all.
func dumpState() string {
	var b strings.Builder
	b.WriteString("counts " + itoa(outcomeCount) + " " + itoa(applicationCount) + " " + itoa(citizenCount) + " " +
		itoa(rejectionCount) + " " + itoa(issuedCount) + " " + itoa(consentCount) + " " + itoa(reopenCount) + " " +
		itoa(poolSeq) + " " + itoa(poolClaimed) + "\n")
	for i := range permitIDs {
		b.WriteString("permit " + itoa(i) + " " + itoa(permitApplicants[i]) + " " + itoa(permitRejections[i]) + " " +
			itoa(permitIssued[i]) + " pool=" + itoa(poolCount[i]) + "\n")
	}
	files.Iterate("", "", func(k string, v any) bool {
		a := v.(*application)
		b.WriteString("file " + k + " " + a.Applicant.String() + " " + a.PermitID + " " + a.Status +
			" appeals=" + itoa(a.Appeals) + " first=" + itoa(a.FirstNotice) + " notices=")
		for _, o := range a.Notices {
			b.WriteString(itoa(o) + ",")
		}
		b.WriteString(" applyh=" + i64toa(a.ApplyHeight) + " lasth=" + i64toa(a.LastAppealHeight) + " reopened=" + itoa(a.Reopened))
		b.WriteString(" given=" + strings.Join(a.Given, ",") + " received=")
		for _, w := range a.Received {
			b.WriteString(w.String() + ",")
		}
		b.WriteString(" offers=" + strings.Join(a.PoolOffers, ",") + " used=" + itoa(a.PoolUsed))
		b.WriteString(" cred=" + a.CredentialID + " seq=" + itoa(a.CredSeq) + " w=" + a.CredWitness.String() +
			" pool=" + strconv.FormatBool(a.CredViaPool) + " clean=" + strconv.FormatBool(a.CleanAppeal) +
			" h=" + i64toa(a.CredHeight) + " n=" + itoa(a.CredNotice) + "\n")
		return false
	})
	credentials.Iterate("", "", func(k string, v any) bool {
		b.WriteString("cred " + k + " " + v.(string) + "\n")
		return false
	})
	archive.Iterate("", "", func(k string, v any) bool {
		b.WriteString("page " + k + " " + strings.Join(v.(*page).Rows, " ; ") + "\n")
		return false
	})
	pool.Iterate("", "", func(k string, v any) bool {
		b.WriteString("offer " + k + " " + v.(address).String() + "\n")
		return false
	})
	b.WriteString("hall " + strings.Join(hall, " ; ") + "\n")
	return b.String()
}

func mustOutcome(t *testing.T, id int) outcome {
	t.Helper()
	o, ok := getOutcome(id)
	if !ok {
		t.Fatalf("outcome %d not found", id)
	}
	return o
}

func lawOf(o outcome) string {
	return reasonLaw(permitByIndex(o.PermitIdx), o.Reason)
}

func expectEq(t *testing.T, label, want, got string) {
	t.Helper()
	if want != got {
		t.Fatalf("%s:\n  want %q\n  got  %q", label, want, got)
	}
}

func expectPrefix(t *testing.T, label, prefix, got string) {
	t.Helper()
	if !strings.HasPrefix(got, prefix) {
		t.Fatalf("%s: want prefix %q, got %q", label, prefix, got)
	}
}

func expectUnchanged(t *testing.T, label, before string) {
	t.Helper()
	if after := dumpState(); after != before {
		t.Fatalf("%s: state changed\n--- before\n%s\n--- after\n%s", label, before, after)
	}
}

func expectContains(t *testing.T, label, haystack, needle string) {
	t.Helper()
	if !strings.Contains(haystack, needle) {
		t.Fatalf("%s: %q not found in output:\n%s", label, needle, haystack)
	}
}

func expectNotContains(t *testing.T, label, haystack, needle string) {
	t.Helper()
	if strings.Contains(haystack, needle) {
		t.Fatalf("%s: %q must not appear in output:\n%s", label, needle, haystack)
	}
}

func s(a address) string { return a.String() }
