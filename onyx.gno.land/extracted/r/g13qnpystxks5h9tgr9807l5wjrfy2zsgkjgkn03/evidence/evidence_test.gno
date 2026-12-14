package evidence

import "testing"

func TestInitialRegistry(t *testing.T) {
    if Count() != 0 {
        t.Errorf("expected 0 records initially, got %d", Count())
    }
}

func TestRender(t *testing.T) {
    if Render("") != "TAS Evidence Registry" {
        t.Error("unexpected registry title")
    }

    if Render("status") != "TAS Evidence Registry: status" {
        t.Error("unexpected registry status")
    }
}

func TestRegisterEvidence(cur realm, t *testing.T) {
    caller := address("g1tasverificationtest")
    testing.SetOriginCaller(caller)
    testing.SetRealm(testing.NewUserRealm(caller))

    fingerprint := "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

    Register(cross(cur), "TAS-TEST-001", fingerprint)

    record := Get("TAS-TEST-001")

    if record.EvidenceID != "TAS-TEST-001" {
        t.Error("evidence ID was not stored correctly")
    }

    if record.Fingerprint != fingerprint {
        t.Error("fingerprint was not stored correctly")
    }

    if record.RegisteredBy != caller {
        t.Error("registering address was not stored correctly")
    }
}

func TestExists(cur realm, t *testing.T) {
    caller := address("g1tasexiststest")
    testing.SetOriginCaller(caller)
    testing.SetRealm(testing.NewUserRealm(caller))

    fingerprint := "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

    if Exists("TAS-EXISTS-001") {
        t.Error("evidence should not exist before registration")
    }

    Register(cross(cur), "TAS-EXISTS-001", fingerprint)

    if !Exists("TAS-EXISTS-001") {
        t.Error("evidence should exist after registration")
    }
}

func TestListSorted(cur realm, t *testing.T) {
    caller := address("g1taslisttest")
    testing.SetOriginCaller(caller)
    testing.SetRealm(testing.NewUserRealm(caller))

    fingerprint := "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

    Register(cross(cur), "TAS-C-003", fingerprint)
    Register(cross(cur), "TAS-A-001", fingerprint)
    Register(cross(cur), "TAS-B-002", fingerprint)

    result := List()

    if len(result) < 3 {
        t.Fatalf("expected at least 3 records, got %d", len(result))
    }

    positions := map[string]int{
        "TAS-A-001": -1,
        "TAS-B-002": -1,
        "TAS-C-003": -1,
    }

    for i, record := range result {
        if _, exists := positions[record.EvidenceID]; exists {
            positions[record.EvidenceID] = i
        }
    }

    if positions["TAS-A-001"] < 0 ||
        positions["TAS-B-002"] < 0 ||
        positions["TAS-C-003"] < 0 {
        t.Fatal("one or more registered records are missing")
    }

    if !(positions["TAS-A-001"] < positions["TAS-B-002"] &&
        positions["TAS-B-002"] < positions["TAS-C-003"]) {
        t.Error("registered records are not alphabetically sorted")
    }
}


func TestListPage(cur realm, t *testing.T) {
    caller := address("g1taspagetest")
    testing.SetOriginCaller(caller)
    testing.SetRealm(testing.NewUserRealm(caller))

    fingerprint := "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

    Register(cross(cur), "PAGE-C", fingerprint)
    Register(cross(cur), "PAGE-A", fingerprint)
    Register(cross(cur), "PAGE-B", fingerprint)

    all := List()
    positions := map[string]int{
        "PAGE-A": -1,
        "PAGE-B": -1,
        "PAGE-C": -1,
    }

    for i, record := range all {
        if _, exists := positions[record.EvidenceID]; exists {
            positions[record.EvidenceID] = i
        }
    }

    if positions["PAGE-A"] < 0 ||
        positions["PAGE-B"] < 0 ||
        positions["PAGE-C"] < 0 {
        t.Fatal("one or more PAGE records are missing")
    }

    if !(positions["PAGE-A"] < positions["PAGE-B"] &&
        positions["PAGE-B"] < positions["PAGE-C"]) {
        t.Error("PAGE records are not alphabetically sorted")
    }

    page := ListPage(positions["PAGE-A"], 3)

    if len(page) != 3 {
        t.Fatalf("expected 3 records from PAGE-A position, got %d", len(page))
    }

    if page[0].EvidenceID != "PAGE-A" ||
        page[1].EvidenceID != "PAGE-B" ||
        page[2].EvidenceID != "PAGE-C" {
        t.Error("pagination returned incorrect records")
    }

    if len(ListPage(-1, 2)) != 0 {
        t.Error("negative offset should return an empty page")
    }

    if len(ListPage(0, 0)) != 0 {
        t.Error("zero limit should return an empty page")
    }

    if len(ListPage(1000, 2)) != 0 {
        t.Error("offset beyond registry should return an empty page")
    }
}


func TestIsRegisteredBy(cur realm, t *testing.T) {
    caller := address("g1tasownertest")
    other := address("g1tasotheruser")

    testing.SetOriginCaller(caller)
    testing.SetRealm(testing.NewUserRealm(caller))

    fingerprint := "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

    Register(cross(cur), "OWNER-TEST-001", fingerprint)

    if !IsRegisteredBy("OWNER-TEST-001", caller) {
        t.Error("registered owner was not recognized")
    }

    if IsRegisteredBy("OWNER-TEST-001", other) {
        t.Error("incorrect owner was accepted")
    }

    if IsRegisteredBy("MISSING-RECORD", caller) {
        t.Error("nonexistent evidence should have no owner")
    }
}


func TestVerifyFingerprint(cur realm, t *testing.T) {
    caller := address("g1tasfingerprint")
    testing.SetOriginCaller(caller)
    testing.SetRealm(testing.NewUserRealm(caller))

    fingerprint := "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
    tampered := "1123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

    Register(cross(cur), "VERIFY-TEST-001", fingerprint)

    if !VerifyFingerprint("VERIFY-TEST-001", fingerprint) {
        t.Error("matching fingerprint was not verified")
    }

    if VerifyFingerprint("VERIFY-TEST-001", tampered) {
        t.Error("tampered fingerprint was incorrectly verified")
    }

    if VerifyFingerprint("MISSING-VERIFY-001", fingerprint) {
        t.Error("nonexistent evidence should not verify")
    }
}

func TestRegistrySummary(cur realm, t *testing.T) {
    caller := address("g1tassummary")
    testing.SetOriginCaller(caller)
    testing.SetRealm(testing.NewUserRealm(caller))

    fingerprint := "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

    Register(cross(cur), "SUMMARY-TEST-001", fingerprint)

    summary := RegistrySummary()

    if !summary.Active {
        t.Error("registry should be active")
    }

    if summary.TotalRecords != Count() {
        t.Error("summary count does not match registry count")
    }

    if summary.TotalRecords < 1 {
        t.Error("summary should report at least one record")
    }
}

func TestVerifyFingerprintCaseInsensitive(cur realm, t *testing.T) {
    caller := address("g1tascasetest")
    testing.SetOriginCaller(caller)
    testing.SetRealm(testing.NewUserRealm(caller))

    lower := "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
    upper := "0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF"

    Register(cross(cur), "CASE-TEST-001", lower)

    if !VerifyFingerprint("CASE-TEST-001", upper) {
        t.Error("uppercase fingerprint should match lowercase stored fingerprint")
    }
}

type TASPanicCapture struct {
    Value any
}

func (p *TASPanicCapture) Set(v any) {
    p.Value = v
}

func TestRegisterRequiresUserTransaction(cur realm, t *testing.T) {
    caller := address("g1tasunauthorized")
    testing.SetOriginCaller(caller)

    fingerprint := "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

    capture := &TASPanicCapture{}

    func() {
        defer testing.Recover(capture)
        Register(cur, "TAS-UNAUTHORIZED-001", fingerprint)
    }()

    if capture.Value == nil {
        t.Error("registration should reject calls without a user transaction")
    }
}

func assertCrossPanic(t *testing.T, fn func(), expected string) {
	r := revive(fn)
	if r == nil {
		t.Errorf("expected cross-realm panic: %s", expected)
		return
	}

	actual := ""
	if err, ok := r.(error); ok {
		actual = err.Error()
	} else if message, ok := r.(string); ok {
		actual = message
	} else {
		actual = "unsupported panic type"
	}

	if actual != expected {
		t.Errorf("expected panic %q, got %q", expected, actual)
	}
}

func TestRegisterRejectsEmptyEvidenceID(cur realm, t *testing.T) {
	caller := address("g1tasemptyid")
	testing.SetOriginCaller(caller)
	testing.SetRealm(testing.NewUserRealm(caller))

	fingerprint := "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

	assertCrossPanic(t, func() { Register(cross(cur), "", fingerprint) }, "evidence ID cannot be empty")
}

func TestRegisterRejectsInvalidFingerprintLength(cur realm, t *testing.T) {
	caller := address("g1tasbadlength")
	testing.SetOriginCaller(caller)
	testing.SetRealm(testing.NewUserRealm(caller))

	assertCrossPanic(t, func() { Register(cross(cur), "TAS-BAD-LENGTH-001", "0123456789abcdef") }, "fingerprint must be a 64-character SHA-256 hash")
}

func TestRegisterRejectsInvalidHexFingerprint(cur realm, t *testing.T) {
	caller := address("g1tasbadhex")
	testing.SetOriginCaller(caller)
	testing.SetRealm(testing.NewUserRealm(caller))

	invalidFingerprint := "zzzzzzzz" + "zzzzzzzz" + "zzzzzzzz" + "zzzzzzzz" +
		"zzzzzzzz" + "zzzzzzzz" + "zzzzzzzz" + "zzzzzzzz"

	assertCrossPanic(t, func() { Register(cross(cur), "TAS-BAD-HEX-001", invalidFingerprint) }, "fingerprint must contain valid hexadecimal characters")
}

func TestRegisterRejectsDuplicateEvidenceID(cur realm, t *testing.T) {
	caller := address("g1tasduplicate")
	testing.SetOriginCaller(caller)
	testing.SetRealm(testing.NewUserRealm(caller))

	fingerprint := "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
	evidenceID := "TAS-DUPLICATE-001"

	Register(cross(cur), evidenceID, fingerprint)

	assertCrossPanic(t, func() { Register(cross(cur), evidenceID, fingerprint) }, "evidence ID already registered")
}
