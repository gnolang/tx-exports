package bureau404

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
)

var (
	alice   = testutils.TestAddress("alice")
	bob     = testutils.TestAddress("bob")
	charlie = testutils.TestAddress("charlie")
	dave    = testutils.TestAddress("dave")
)

// dumpState serializes every persistent record, so tests can assert that a
// call changed nothing at all.
func dumpState() string {
	var b strings.Builder
	b.WriteString("counts " + itoa(outcomeCount) + " " + itoa(applicationCount) + " " + itoa(citizenCount) + " " +
		itoa(rejectionCount) + " " + itoa(issuedCount) + " " + itoa(consentCount) + "\n")
	for i := range permitIDs {
		b.WriteString("permit " + itoa(i) + " " + itoa(permitApplicants[i]) + " " + itoa(permitRejections[i]) + " " + itoa(permitIssued[i]) + "\n")
	}
	files.Iterate("", "", func(k string, v any) bool {
		a := v.(*application)
		b.WriteString("file " + k + " " + a.Applicant.String() + " " + a.PermitID + " " + a.Status +
			" appeals=" + itoa(a.Appeals) + " first=" + itoa(a.FirstNotice) + " notices=")
		for _, o := range a.Notices {
			b.WriteString(itoa(o) + ",")
		}
		b.WriteString(" given=" + strings.Join(a.Given, ",") + " received=")
		for _, w := range a.Received {
			b.WriteString(w.String() + ",")
		}
		b.WriteString(" cred=" + a.CredentialID + " seq=" + itoa(a.CredSeq) + " w=" + a.CredWitness.String() +
			" h=" + strconv.FormatInt(a.CredHeight, 10) + " n=" + itoa(a.CredNotice) + "\n")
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
