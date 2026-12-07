package score

import "testing"

func sampleReport() Report {
	return Report{
		Subject:    "gno.land/r/demo/counter",
		Reviewer:   "g1abc",
		Tests:      80,
		Docs:       70,
		Repro:      90,
		Deployment: 100,
		Note:       "public repo, one-command demo",
	}
}

func TestTotalWeighted(t *testing.T) {
	r := sampleReport()
	// 80*30 + 70*15 + 90*25 + 100*30 = 2400+1050+2250+3000 = 8700 / 100 = 87
	if got := Total(r); got != 87 {
		t.Fatalf("expected 87, got %d", got)
	}
}

func TestTotalClamped(t *testing.T) {
	r := sampleReport()
	r.Tests = -50
	r.Docs = 200
	// 0*30 + 100*15 + 90*25 + 100*30 = 0+1500+2250+3000 = 6750 / 100 = 67
	if got := Total(r); got != 67 {
		t.Fatalf("expected 67 after clamp, got %d", got)
	}
}

func TestClampBounds(t *testing.T) {
	if Clamp(-1) != 0 || Clamp(101) != 100 || Clamp(55) != 55 {
		t.Fatal("clamp bounds wrong")
	}
}

func TestFingerprintStable(t *testing.T) {
	r := sampleReport()
	a := Fingerprint(r)
	b := Fingerprint(r)
	if a != b {
		t.Fatal("fingerprint not deterministic")
	}
	if len(a) != 64 {
		t.Fatalf("expected 64 hex chars, got %d", len(a))
	}
}

func TestFingerprintIgnoresDynamicFields(t *testing.T) {
	r := sampleReport()
	a := Fingerprint(r)
	r.RunID = "run-999"
	r.CreatedAt = 1234567890
	b := Fingerprint(r)
	if a != b {
		t.Fatal("dynamic fields must not change fingerprint")
	}
}

func TestFingerprintChangesWithContent(t *testing.T) {
	r := sampleReport()
	a := Fingerprint(r)
	r.Tests = 81
	if Fingerprint(r) == a {
		t.Fatal("fingerprint must change when a scored field changes")
	}
}

func TestFingerprintNoDelimiterCollision(t *testing.T) {
	a := sampleReport()
	a.Subject = "x|y"
	b := sampleReport()
	b.Subject = "x"
	b.Note = "y" + b.Note // ensure a genuinely different payload
	if Fingerprint(a) == Fingerprint(b) {
		t.Fatal("length-prefixed canonical form should avoid simple collisions")
	}
}

func TestVerdict(t *testing.T) {
	if Verdict(85) != "strong" || Verdict(65) != "usable" ||
		Verdict(45) != "early" || Verdict(20) != "thin" {
		t.Fatal("verdict bands wrong")
	}
}

func TestDrift(t *testing.T) {
	if !Drift(90, 60, 20) {
		t.Fatal("30-point gap should exceed 20 threshold")
	}
	if Drift(90, 75, 20) {
		t.Fatal("15-point gap should be within 20 threshold")
	}
	if !Drift(0, 1, 0) {
		t.Fatal("any gap exceeds zero threshold")
	}
}
