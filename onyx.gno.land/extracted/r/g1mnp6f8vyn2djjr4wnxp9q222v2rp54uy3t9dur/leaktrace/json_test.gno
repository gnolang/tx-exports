package leaktrace

import (
	"chain"
	"strings"
	"testing"
)

func TestQuote(t *testing.T) {
	got := quote("a\"b\\c\nd\x01é")
	want := `"a\"b\\c\nd\u0001é"`
	if got != want {
		t.Fatalf("quote: got %s want %s", got, want)
	}
}

func TestStateJSON(t *testing.T) {
	datasets, licenses, reports = nil, nil, nil
	if StateJSON() != `{"datasets":[],"licenses":[],"reports":[]}` {
		t.Fatalf("empty state wrong: %s", StateJSON())
	}
	owner := chain.PackageAddress("gno.land/r/test/owner")
	partner := chain.PackageAddress("gno.land/r/test/partner")
	datasets = append(datasets, &Dataset{ID: 0, Owner: owner, Name: `Say "hi"`, DataHash: canaryA, Rows: 5, Licenses: []int{0}, Reports: []int{0}})
	licenses = append(licenses, &License{ID: 0, DatasetID: 0, Partner: partner, Label: "Courier Co", Status: LicenseActive})
	reports = append(reports, &LeakReport{ID: 0, DatasetID: 0, LicenseID: 0, Matched: 2, Total: 3, Confidence: 90, Verified: true, EvidenceHash: canaryB})

	s := StateJSON()
	for _, part := range []string{
		`"name":"Say \"hi\""`,
		`"licenses":[0]`,
		`"label":"Courier Co"`,
		`"verified":true`,
		`"matched":2`,
	} {
		if !strings.Contains(s, part) {
			t.Fatalf("state JSON missing %s:\n%s", part, s)
		}
	}
	if !strings.HasPrefix(DatasetJSON(0), `{"id":0,`) || !strings.Contains(LicenseJSON(0), `"status":"active"`) || !strings.Contains(ReportJSON(0), `"total":3`) {
		t.Fatalf("single getters wrong")
	}
	datasets, licenses, reports = nil, nil, nil
}
