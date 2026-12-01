package disclosure

import "testing"

func TestParseSeverity(t *testing.T) {
	// valid labels round-trip through String()
	for _, s := range []Severity{SeverityLow, SeverityMedium, SeverityHigh, SeverityCritical} {
		back, ok := ParseSeverity(s.String())
		if !ok || back != s {
			t.Fatalf("severity round-trip failed for %v", s)
		}
	}
	// invalid labels are rejected
	for _, bad := range []string{"", "low", "LOW", "P1", "Critical ", " Critical", "Severe"} {
		if _, ok := ParseSeverity(bad); ok {
			t.Fatalf("ParseSeverity(%q) accepted, want rejection", bad)
		}
	}
}

func TestStatusString(t *testing.T) {
	cases := map[Status]string{
		StatusReceived:  "Received",
		StatusTriaged:   "Triaged",
		StatusValidated: "Validated",
		StatusFixed:     "Fixed",
		StatusDisclosed: "Disclosed",
		StatusAwarded:   "Awarded",
		StatusWithdrawn: "Withdrawn",
	}
	for s, want := range cases {
		if got := s.String(); got != want {
			t.Fatalf("Status(%d).String() = %q, want %q", int(s), got, want)
		}
	}
	if got := Status(99).String(); got != "Unknown" {
		t.Fatalf("unknown status String() = %q, want Unknown", got)
	}
}

func TestCanTransition(t *testing.T) {
	legal := [][2]Status{
		{StatusReceived, StatusTriaged},
		{StatusReceived, StatusWithdrawn},
		{StatusTriaged, StatusValidated},
		{StatusValidated, StatusFixed},
		{StatusValidated, StatusAwarded},
		{StatusAwarded, StatusFixed},
		{StatusFixed, StatusDisclosed},
	}
	for _, tr := range legal {
		if !CanTransition(tr[0], tr[1]) {
			t.Fatalf("CanTransition(%v -> %v) = false, want true", tr[0], tr[1])
		}
	}
	// a few illegal moves that must never happen
	illegal := [][2]Status{
		{StatusReceived, StatusValidated}, // skip triage
		{StatusReceived, StatusFixed},
		{StatusTriaged, StatusFixed}, // skip validation
		{StatusValidated, StatusDisclosed}, // skip fix
		{StatusValidated, StatusWithdrawn}, // reporter cannot withdraw after triage
		{StatusTriaged, StatusWithdrawn},
		{StatusDisclosed, StatusFixed},   // terminal
		{StatusWithdrawn, StatusTriaged}, // terminal
		{StatusAwarded, StatusDisclosed}, // must go through Fixed
		{StatusAwarded, StatusValidated}, // no going back
		{StatusFixed, StatusAwarded},     // award only from Validated
	}
	for _, tr := range illegal {
		if CanTransition(tr[0], tr[1]) {
			t.Fatalf("CanTransition(%v -> %v) = true, want false", tr[0], tr[1])
		}
	}
}

func TestIsValidReportHash(t *testing.T) {
	valid := "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
	if !IsValidReportHash(valid) {
		t.Fatalf("valid SHA-256 hex rejected")
	}
	// uppercase hex is also accepted
	upper := "E3B0C44298FC1C149AFBF4C8996FB92427AE41E4649B934CA495991B7852B855"
	if !IsValidReportHash(upper) {
		t.Fatalf("uppercase hex rejected")
	}
	invalid := []string{
		"",                                    // empty
		"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b85",  // 63 chars
		valid + "5",                           // 65 chars
		"g3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", // non-hex
		"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b85 ", // trailing space
	}
	for _, h := range invalid {
		if IsValidReportHash(h) {
			t.Fatalf("IsValidReportHash(%q) = true, want false", h)
		}
	}
}

func TestValidateTitleScopeNote(t *testing.T) {
	if !ValidateTitle("SQL injection in login") {
		t.Fatalf("valid title rejected")
	}
	if ValidateTitle("") {
		t.Fatalf("empty title accepted")
	}
	if ValidateTitle("line one\nline two") {
		t.Fatalf("multi-line title accepted")
	}
	long := ""
	for i := 0; i < 121; i++ {
		long += "x"
	}
	if ValidateTitle(long) {
		t.Fatalf("121-char title accepted")
	}
	if !ValidateScope("api.example.com") {
		t.Fatalf("valid scope rejected")
	}
	if ValidateScope("") {
		t.Fatalf("empty scope accepted")
	}
	if !ValidateNote("looks valid, checking with the vendor") {
		t.Fatalf("valid note rejected")
	}
	if !ValidateNote("") {
		t.Fatalf("empty note rejected")
	}
	note := ""
	for i := 0; i < 501; i++ {
		note += "y"
	}
	if ValidateNote(note) {
		t.Fatalf("501-char note accepted")
	}
}

func TestValidateAward(t *testing.T) {
	if !ValidateAward(100, 1000) {
		t.Fatalf("valid award rejected")
	}
	if ValidateAward(0, 1000) {
		t.Fatalf("zero award accepted")
	}
	if ValidateAward(-5, 1000) {
		t.Fatalf("negative award accepted")
	}
	if ValidateAward(1001, 1000) {
		t.Fatalf("award above pot accepted")
	}
	if ValidateAward(100, 0) {
		t.Fatalf("award from empty pot accepted")
	}
}

func TestMedianInt64(t *testing.T) {
	if got := MedianInt64(nil); got != -1 {
		t.Fatalf("median of empty = %d, want -1", got)
	}
	if got := MedianInt64([]int64{42}); got != 42 {
		t.Fatalf("median of [42] = %d, want 42", got)
	}
	if got := MedianInt64([]int64{30, 10, 20}); got != 20 {
		t.Fatalf("median of [30 10 20] = %d, want 20", got)
	}
	if got := MedianInt64([]int64{40, 10, 30, 20}); got != 25 {
		t.Fatalf("median of [40 10 30 20] = %d, want 25", got)
	}
}

func TestTriageDuration(t *testing.T) {
	r := Report{Status: StatusReceived, SubmittedAt: 1000, TriagedAt: 0}
	if got := r.TriageDuration(); got != -1 {
		t.Fatalf("untriaged duration = %d, want -1", got)
	}
	r.Status = StatusTriaged
	r.TriagedAt = 1360
	if got := r.TriageDuration(); got != 360 {
		t.Fatalf("triage duration = %d, want 360", got)
	}
	// an awarded report was triaged too
	r.Status = StatusAwarded
	if got := r.TriageDuration(); got != 360 {
		t.Fatalf("awarded duration = %d, want 360", got)
	}
}

func TestStatusIsOpen(t *testing.T) {
	for _, s := range []Status{StatusReceived, StatusTriaged, StatusValidated, StatusAwarded, StatusFixed} {
		if !s.IsOpen() {
			t.Fatalf("status %v should be open", s)
		}
	}
	for _, s := range []Status{StatusDisclosed, StatusWithdrawn} {
		if s.IsOpen() {
			t.Fatalf("status %v should not be open", s)
		}
	}
}
