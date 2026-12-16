package leaktrace

import (
	"chain"
	"strings"
	"testing"
)

const (
	canaryA = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
	canaryB = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
)

func TestComputeCommitmentIsStable(t *testing.T) {
	a := ComputeCommitment("salt", canaryA+","+canaryB)
	b := ComputeCommitment("salt", " "+strings.ToUpper(canaryA)+" , "+canaryB+",")
	if a != b {
		t.Fatalf("normalised digests should give the same commitment")
	}
	if a == ComputeCommitment("other-salt", canaryA+","+canaryB) {
		t.Fatalf("different salt must give a different commitment")
	}
	if !isHex64(a) {
		t.Fatalf("commitment should be 64 hex chars")
	}
}

func TestIsHex64(t *testing.T) {
	if !isHex64(canaryA) || !isHex64(strings.ToUpper(canaryB)) {
		t.Fatalf("valid hex rejected")
	}
	if isHex64("abc") || isHex64(canaryA[:63]+"z") {
		t.Fatalf("invalid hex accepted")
	}
}

func TestRenderPages(t *testing.T) {
	datasets, licenses, reports = nil, nil, nil
	if !strings.Contains(Render(""), "No datasets yet") {
		t.Fatalf("empty home page wrong")
	}
	owner := chain.PackageAddress("gno.land/r/test/owner")
	partner := chain.PackageAddress("gno.land/r/test/partner")
	datasets = append(datasets, &Dataset{ID: 0, Owner: owner, Name: "Lagos | customers", DataHash: canaryA, Rows: 5, Licenses: []int{0}, Reports: []int{0}})
	licenses = append(licenses, &License{ID: 0, DatasetID: 0, Partner: partner, Label: "Courier Co", Status: LicenseActive})
	reports = append(reports, &LeakReport{ID: 0, DatasetID: 0, LicenseID: 0, Matched: 2, Total: 3, Confidence: 90, Verified: true, EvidenceHash: canaryB})

	home := Render("")
	if !strings.Contains(home, "Lagos \\| customers") {
		t.Fatalf("pipe in a name should be escaped:\n%s", home)
	}
	if !strings.Contains(Render("report/0"), "2 of 3") {
		t.Fatalf("report page missing counts")
	}
	if !strings.Contains(Render("dataset/0"), "Courier Co") {
		t.Fatalf("dataset page missing license")
	}
	if !strings.Contains(Render("report/7"), "Not found") || !strings.Contains(Render("nope/x"), "Not found") {
		t.Fatalf("unknown pages should say not found")
	}
	datasets, licenses, reports = nil, nil, nil
}
