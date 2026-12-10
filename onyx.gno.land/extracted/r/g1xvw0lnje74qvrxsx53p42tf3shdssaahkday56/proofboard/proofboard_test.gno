package proofboard

import (
	"crypto/bech32"
	"strings"
	"testing"
)

// testAddress builds a deterministic test address from a short name.
// Same construction as gno.land/p/nt/testutils/v0.TestAddress, inlined
// here so the test suite has no external package dependency.
func testAddress(name string) address {
	if len(name) > 20 {
		panic("address name cannot be greater than 20 bytes")
	}
	addr := []byte("____________________")
	copy(addr[:], name)
	converted, err := bech32.ConvertBits(addr, 8, 5, true)
	if err != nil {
		panic(err)
	}
	enc, err := bech32.Encode("g", converted)
	if err != nil {
		panic(err)
	}
	return address(enc)
}

// expectPanic runs f and fails the test if f does not panic.
func expectPanic(t *testing.T, f func()) {
	defer func() {
		if r := recover(); r == nil {
			t.Fatal("expected panic, got none")
		}
	}()
	f()
}

func TestSubmitEvidence(t *testing.T) {
	// NOTE: gno test shares realm state across tests in one run, so
	// assert deltas, not absolute totals.
	before := len(evidenceList)
	alice := testAddress("alice-sub")
	id := submitEvidence(alice, "Will it rain in Jakarta tomorrow?", "BMKG forecast: 80% rain", "https://bmkg.go.id/forecast", "sha256:abc123")
	if id != before+1 {
		t.Fatalf("expected evidence id %d, got %d", before+1, id)
	}
	if len(evidenceList) != before+1 {
		t.Fatalf("expected %d evidence records, got %d", before+1, len(evidenceList))
	}
	e := evidenceMap[id]
	if e.Market != "Will it rain in Jakarta tomorrow?" || e.Submitter != alice {
		t.Fatalf("unexpected stored record: %+v", e)
	}
	// Second submission gets the next sequential ID.
	id2 := submitEvidence(alice, "Market B", "Second record", "https://example.org", "sha256:def456")
	if id2 != id+1 {
		t.Fatalf("expected sequential id %d, got %d", id+1, id2)
	}
	got := Render("")
	for _, want := range []string{"BMKG forecast", "sha256:abc123", alice.String(), stats()} {
		if !strings.Contains(got, want) {
			t.Fatalf("expected render to contain %q", want)
		}
	}
}

func TestSubmitValidationPanics(t *testing.T) {
	alice := testAddress("alice-bad")
	expectPanic(t, func() { submitEvidence(alice, "", "title", "https://example.org", "sha256:abc") })
	expectPanic(t, func() { submitEvidence(alice, strings.Repeat("x", 129), "title", "https://example.org", "sha256:abc") })
	expectPanic(t, func() { submitEvidence(alice, "market", "", "https://example.org", "sha256:abc") })
	expectPanic(t, func() { submitEvidence(alice, "market", strings.Repeat("x", 141), "https://example.org", "sha256:abc") })
	expectPanic(t, func() { submitEvidence(alice, "market", "title", "", "sha256:abc") })
	expectPanic(t, func() { submitEvidence(alice, "market", "title", strings.Repeat("x", 257), "sha256:abc") })
	expectPanic(t, func() { submitEvidence(alice, "market", "title", "https://example.org", "") })
	expectPanic(t, func() { submitEvidence(alice, "market", "title", "https://example.org", strings.Repeat("x", 129)) })
	// Whitespace-only fields count as empty.
	expectPanic(t, func() { submitEvidence(alice, "   ", "title", "https://example.org", "sha256:abc") })
}

func TestAttestFlow(t *testing.T) {
	attBefore := len(attestations)
	alice := testAddress("alice-att")
	bob := testAddress("bob-att")
	id := submitEvidence(alice, "Market A", "Evidence one", "https://example.org/a", "sha256:111")

	attest(bob, id, "Checked the source, numbers match")
	if evidenceMap[id].Attestations != 1 {
		t.Fatalf("expected 1 attestation on record, got %d", evidenceMap[id].Attestations)
	}
	if len(attestations) != attBefore+1 {
		t.Fatalf("expected %d attestations total, got %d", attBefore+1, len(attestations))
	}

	// Same attestor cannot attest the same record twice.
	expectPanic(t, func() { attest(bob, id, "again") })
	// Cannot attest your own evidence.
	expectPanic(t, func() { attest(alice, id, "self praise") })
	// Unknown record.
	expectPanic(t, func() { attest(bob, 999999, "ghost record") })
	// Empty note.
	expectPanic(t, func() { attest(bob, id, "   ") })
	// Note too long.
	expectPanic(t, func() { attest(bob, id, strings.Repeat("x", 281)) })

	got := Render("")
	for _, want := range []string{"Evidence one", stats()} {
		if !strings.Contains(got, want) {
			t.Fatalf("expected render to contain %q, got:\n%s", want, got)
		}
	}
}

func TestAttestationsFor(t *testing.T) {
	alice := testAddress("alice-atf")
	bob := testAddress("bob-atf")
	carol := testAddress("carol-atf")
	id := submitEvidence(alice, "Market C", "Attested record", "https://example.org/c", "sha256:atf")
	attest(bob, id, "Verified against the source")
	attest(carol, id, "Checked the numbers twice")
	got := attestationsFor(id)
	for _, want := range []string{bob.String(), carol.String(), "Verified against the source", "Checked the numbers twice"} {
		if !strings.Contains(got, want) {
			t.Fatalf("expected AttestationsFor to contain %q, got:\n%s", want, got)
		}
	}
	// Unknown record and record without attestations return "".
	if attestationsFor(999999) != "" {
		t.Fatalf("expected empty result for unknown record")
	}
	id2 := submitEvidence(alice, "Market C2", "Unattested record", "https://example.org/c2", "sha256:atf2")
	if attestationsFor(id2) != "" {
		t.Fatalf("expected empty result for record without attestations")
	}
}

func TestReadFunctions(cur realm, t *testing.T) {
	alice := testAddress("alice-read")
	bob := testAddress("bob-read")
	id := submitEvidence(alice, "Market R", "Readable record", "https://example.org/r", "sha256:read")
	attest(bob, id, "looks good")

	info := EvidenceInfo(cur, id)
	for _, want := range []string{"Readable record", "Market R", "https://example.org/r", "sha256:read", alice.String(), "1 attestations"} {
		if !strings.Contains(info, want) {
			t.Fatalf("expected EvidenceInfo to contain %q, got:\n%s", want, info)
		}
	}
	if EvidenceInfo(cur, 999999) != "" {
		t.Fatalf("expected empty EvidenceInfo for unknown id")
	}
	if !strings.Contains(Stats(cur), "evidence: ") {
		t.Fatalf("expected Stats to contain evidence count, got %q", Stats(cur))
	}
	if !strings.Contains(RecentEvidence(cur), "Readable record") {
		t.Fatalf("expected RecentEvidence to contain the record")
	}
	if !strings.Contains(TopEvidence(cur), "Readable record") {
		t.Fatalf("expected TopEvidence to contain the record")
	}
}

func TestTopEvidenceOrdering(t *testing.T) {
	alice := testAddress("alice-top")
	bob := testAddress("bob-top")
	d1 := submitEvidence(alice, "M1", "Top one", "https://example.org/1", "sha256:1")
	d2 := submitEvidence(alice, "M2", "Top two", "https://example.org/2", "sha256:2")
	d3 := submitEvidence(bob, "M3", "Top three", "https://example.org/3", "sha256:3")
	// Attestation counts dominate anything earlier tests created (max 2
	// there), so all three records land in the top 5 in this exact order.
	attestors := []address{
		testAddress("top-a1"), testAddress("top-a2"), testAddress("top-a3"),
		testAddress("top-a4"), testAddress("top-a5"), testAddress("top-a6"),
		testAddress("top-a7"), testAddress("top-a8"), testAddress("top-a9"),
		testAddress("top-a10"), testAddress("top-a11"), testAddress("top-a12"),
	}
	// d1: 5, d3: 4, d2: 3.
	for _, a := range attestors[:5] {
		attest(a, d1, "good")
	}
	for _, a := range attestors[5:9] {
		attest(a, d3, "good")
	}
	for _, a := range attestors[9:12] {
		attest(a, d2, "good")
	}
	top := topEvidence()
	i1 := strings.Index(top, "Top one")
	i3 := strings.Index(top, "Top three")
	i2 := strings.Index(top, "Top two")
	if i1 < 0 || i3 < 0 || i2 < 0 || !(i1 < i3 && i3 < i2) {
		t.Fatalf("expected Top one before Top three before Top two, got:\n%s", top)
	}
	if !strings.Contains(top, "5 attestations") {
		t.Fatalf("expected top record with 5 attestations, got:\n%s", top)
	}
}

func TestRecentEvidenceOrder(t *testing.T) {
	alice := testAddress("alice-rec")
	old := submitEvidence(alice, "M-old", "Old record", "https://example.org/old", "sha256:old")
	newer := submitEvidence(alice, "M-new", "New record", "https://example.org/new", "sha256:new")
	recent := recentEvidence()
	inew := strings.Index(recent, "New record")
	iold := strings.Index(recent, "Old record")
	if inew < 0 || iold < 0 || inew > iold {
		t.Fatalf("expected newest record first, got:\n%s", recent)
	}
	if evidenceMap[old].ID >= evidenceMap[newer].ID {
		t.Fatalf("expected increasing IDs")
	}
}

func TestCrossingCallerWiring(cur realm, t *testing.T) {
	// Proves the crossing functions pick up the real caller via
	// cur.Previous(): the test sets the caller realm to zoe.
	zoe := testAddress("zoe-cross")
	testing.SetRealm(testing.NewUserRealm(zoe))
	id := SubmitEvidence(cross(cur), "Crossing market", "Crossing evidence", "https://example.org/x", "sha256:cross")
	if id <= 0 {
		t.Fatalf("expected a positive evidence id via crossing call, got %d", id)
	}
	if evidenceMap[id].Submitter != zoe {
		t.Fatalf("expected submitter %s, got %s", zoe, evidenceMap[id].Submitter)
	}
	// Attestation must come from a different caller (self-attestation panics).
	yan := testAddress("yan-cross")
	testing.SetRealm(testing.NewUserRealm(yan))
	Attest(cross(cur), id, "checked the source, numbers match")
	if evidenceMap[id].Attestations != 1 {
		t.Fatalf("expected 1 attestation via crossing call, got %d", evidenceMap[id].Attestations)
	}
}

func TestRenderSanitizesUserInput(t *testing.T) {
	alice := testAddress("alice-sani")
	bob := testAddress("bob-sani")
	// Hostile user content: a fake heading, a markdown link, and a
	// newline trying to break out of the list item.
	id := submitEvidence(alice, "Market [x](https://evil.example)", "# Fake heading\n[click me](https://evil.example)", "https://example.org/s", "sha256:sani")
	attest(bob, id, "Nice [link](https://evil.example) here")
	got := Render("")
	// The raw attack strings must not appear in rendered output.
	for _, bad := range []string{
		"[click me](https://evil.example)",
		"[x](https://evil.example)",
	} {
		if strings.Contains(got, bad) {
			t.Fatalf("expected render to neutralize %q, got:\n%s", bad, got)
		}
	}
	// The heading marker must be escaped (\#), not live: note the raw
	// "# Fake heading" is a substring of the escaped form, so assert
	// the escaped form is present instead of asserting absence.
	if !strings.Contains(got, "\\# Fake heading") {
		t.Fatalf("expected render to escape the heading marker, got:\n%s", got)
	}
	// Attestation notes are sanitized the same way in AttestationsFor.
	notes := attestationsFor(id)
	if strings.Contains(notes, "Nice [link](https://evil.example) here") {
		t.Fatalf("expected attestations to neutralize the note link, got:\n%s", notes)
	}
	if !strings.Contains(notes, "Nice") || !strings.Contains(notes, "link") {
		t.Fatalf("expected sanitized note content to remain, got:\n%s", notes)
	}
	// The sanitized content is still present and readable.
	for _, want := range []string{"Fake heading", "click me", "sha256:sani"} {
		if !strings.Contains(got, want) {
			t.Fatalf("expected render to contain %q, got:\n%s", want, got)
		}
	}
}
