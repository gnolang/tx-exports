package suiteseal

import (
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
)

const toolchain = "gno v1.8.0"

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
	dave  = testutils.TestAddress("dave")
)

func hashOf(label string) string {
	sum := sha256.Sum256([]byte(label))
	return hex.EncodeToString(sum[:])
}

func sealAs(cur realm, user address, pkgPath string, label string, testCount int) int {
	testing.SetRealm(testing.NewUserRealm(user))
	return Seal(cross(cur), pkgPath, hashOf(label), toolchain, testCount, 4, "green")
}

func confirmAs(cur realm, user address, id int, label string, testCount int) {
	testing.SetRealm(testing.NewUserRealm(user))
	Confirm(cross(cur), id, hashOf(label), toolchain, testCount, "")
}

func abortOf(run func()) string {
	value := revive(run)
	if value == nil {
		return ""
	}
	if text, ok := value.(string); ok {
		return text
	}
	return "unexpected abort value"
}

func expectAbort(t *testing.T, want string, run func()) {
	t.Helper()
	got := abortOf(run)
	if got != want {
		t.Fatalf("abort = %q, want %q", got, want)
	}
}

func TestSealRecordsEveryField(cur realm, t *testing.T) {
	pkgPath := "gno.land/p/demo/records/v0"
	before := SealCount()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Seal(cross(cur), pkgPath, hashOf("records"), toolchain, 12, 5, "all green")

	if SealCount() != before+1 {
		t.Fatalf("seal count = %d, want %d", SealCount(), before+1)
	}
	seal, found := GetSeal(id)
	if !found {
		t.Fatal("expected the seal to be found")
	}
	if seal.PkgPath != pkgPath || seal.SourceHash != hashOf("records") || seal.Toolchain != toolchain {
		t.Fatalf("seal fields were not stored: %+v", seal)
	}
	if seal.TestCount != 12 || seal.FileCount != 5 || seal.Note != "all green" {
		t.Fatalf("seal counts were not stored: %+v", seal)
	}
	if seal.Sealer != alice {
		t.Fatalf("sealer = %s, want %s", seal.Sealer, alice)
	}
	if Status(pkgPath) != StatusSealed || !IsSealed(pkgPath) {
		t.Fatalf("status = %q, want %q", Status(pkgPath), StatusSealed)
	}
	if IsConfirmed(pkgPath, 1) {
		t.Fatal("a seal without confirmations must not count as confirmed")
	}
	if !IsConfirmed(pkgPath, 0) {
		t.Fatal("an active seal meets a threshold of zero confirmations")
	}
}

func TestSealCreditsThePreviousRealm(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(carol))
	id := Seal(cross(cur), "gno.land/p/demo/crossing/v0", hashOf("crossing"), toolchain, 3, 2, "")
	seal, _ := GetSeal(id)
	if seal.Sealer != carol {
		t.Fatalf("sealer = %s, want the calling user %s", seal.Sealer, carol)
	}
}

func TestSealRejectsInvalidInput(cur realm, t *testing.T) {
	valid := hashOf("invalid-input")
	longNote := strings.Repeat("x", MaxNoteLength+1)
	cases := []struct {
		name      string
		pkgPath   string
		hash      string
		toolchain string
		testCount int
		fileCount int
		note      string
		want      string
	}{
		{"empty path", "", valid, toolchain, 1, 1, "", ErrInvalidPkgPath},
		{"no kind", "gno.land/demo", valid, toolchain, 1, 1, "", ErrInvalidPkgPath},
		{"wrong kind", "gno.land/x/demo/v0", valid, toolchain, 1, 1, "", ErrInvalidPkgPath},
		{"uppercase", "gno.land/p/Demo/v0", valid, toolchain, 1, 1, "", ErrInvalidPkgPath},
		{"trailing slash", "gno.land/p/demo/v0/", valid, toolchain, 1, 1, "", ErrInvalidPkgPath},
		{"no domain dot", "gnoland/p/demo/v0", valid, toolchain, 1, 1, "", ErrInvalidPkgPath},
		{"markdown in path", "gno.land/p/demo/(x)", valid, toolchain, 1, 1, "", ErrInvalidPkgPath},
		{"short hash", "gno.land/p/demo/v0", "abc", toolchain, 1, 1, "", ErrInvalidSourceHash},
		{"uppercase hash", "gno.land/p/demo/v0", strings.ToUpper(valid), toolchain, 1, 1, "", ErrInvalidSourceHash},
		{"empty toolchain", "gno.land/p/demo/v0", valid, " ", 1, 1, "", ErrInvalidToolchain},
		{"zero tests", "gno.land/p/demo/v0", valid, toolchain, 0, 1, "", ErrInvalidTestCount},
		{"too many tests", "gno.land/p/demo/v0", valid, toolchain, MaxTestCount + 1, 1, "", ErrInvalidTestCount},
		{"zero files", "gno.land/p/demo/v0", valid, toolchain, 1, 0, "", ErrInvalidFileCount},
		{"long note", "gno.land/p/demo/v0", valid, toolchain, 1, 1, longNote, ErrInvalidNote},
		{"control note", "gno.land/p/demo/v0", valid, toolchain, 1, 1, "line\nbreak", ErrInvalidNote},
	}
	for _, tc := range cases {
		testing.SetRealm(testing.NewUserRealm(alice))
		got := abortOf(func() {
			Seal(cross(cur), tc.pkgPath, tc.hash, tc.toolchain, tc.testCount, tc.fileCount, tc.note)
		})
		if got != tc.want {
			t.Fatalf("%s: error = %q, want %q", tc.name, got, tc.want)
		}
	}
}

func TestSealRejectsTheSameSourceTwice(cur realm, t *testing.T) {
	pkgPath := "gno.land/p/demo/twice/v0"
	sealAs(cur, alice, pkgPath, "twice", 2)
	expectAbort(t, ErrAlreadySealed, func() {
		sealAs(cur, bob, pkgPath, "twice", 2)
	})
}

func TestBestSealDecidesThePackageStatus(cur realm, t *testing.T) {
	pkgPath := "gno.land/p/demo/rivals/v0"
	first := sealAs(cur, alice, pkgPath, "rivals-a", 4)
	second := sealAs(cur, bob, pkgPath, "rivals-b", 4)
	testing.SetRealm(testing.NewUserRealm(carol))
	Confirm(cross(cur), second, hashOf("rivals-b"), toolchain, 4, "")

	best, found := BestSeal(pkgPath)
	if !found || best.ID != second {
		t.Fatalf("best seal = %d, want %d", best.ID, second)
	}
	ids := SealIDs(pkgPath)
	if len(ids) != 2 || ids[0] != first || ids[1] != second {
		t.Fatalf("seal ids = %v, want [%d %d]", ids, first, second)
	}
	if Status(pkgPath) != StatusConfirmed {
		t.Fatalf("status = %q, want %q", Status(pkgPath), StatusConfirmed)
	}
}

func TestConfirmByAnotherAddressConfirmsThePackage(cur realm, t *testing.T) {
	pkgPath := "gno.land/r/demo/confirmed/v0"
	id := sealAs(cur, alice, pkgPath, "confirmed", 9)
	before := ConfirmationCount()
	testing.SetRealm(testing.NewUserRealm(bob))
	Confirm(cross(cur), id, hashOf("confirmed"), "gno v1.8.1", 9, "reproduced")

	seal, _ := GetSeal(id)
	if len(seal.Confirmations) != 1 || seal.Confirmations[0].Voter != bob {
		t.Fatalf("confirmations = %+v, want one from bob", seal.Confirmations)
	}
	if seal.Confirmations[0].Toolchain != "gno v1.8.1" || seal.Confirmations[0].Note != "reproduced" {
		t.Fatalf("confirmation fields were not stored: %+v", seal.Confirmations[0])
	}
	if ConfirmationCount() != before+1 {
		t.Fatalf("confirmation count = %d, want %d", ConfirmationCount(), before+1)
	}
	if Status(pkgPath) != StatusConfirmed || !IsConfirmed(pkgPath, 1) || IsConfirmed(pkgPath, 2) {
		t.Fatalf("status = %q, want confirmed by exactly one", Status(pkgPath))
	}
}

func TestConfirmRejectsTheSealer(cur realm, t *testing.T) {
	id := sealAs(cur, alice, "gno.land/p/demo/selfconfirm/v0", "self-confirm", 1)
	testing.SetRealm(testing.NewUserRealm(alice))
	expectAbort(t, ErrOwnSeal, func() {
		Confirm(cross(cur), id, hashOf("self-confirm"), toolchain, 1, "")
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	expectAbort(t, ErrOwnSeal, func() {
		Dispute(cross(cur), id, "changed my mind")
	})
}

func TestConfirmRejectsASecondVote(cur realm, t *testing.T) {
	id := sealAs(cur, alice, "gno.land/p/demo/doublevote/v0", "double-vote", 1)
	testing.SetRealm(testing.NewUserRealm(bob))
	Confirm(cross(cur), id, hashOf("double-vote"), toolchain, 1, "")
	testing.SetRealm(testing.NewUserRealm(bob))
	expectAbort(t, ErrAlreadyVoted, func() {
		Confirm(cross(cur), id, hashOf("double-vote"), toolchain, 1, "")
	})
	testing.SetRealm(testing.NewUserRealm(bob))
	expectAbort(t, ErrAlreadyVoted, func() {
		Dispute(cross(cur), id, "flip")
	})
}

func TestConfirmRejectsDifferentResults(cur realm, t *testing.T) {
	id := sealAs(cur, alice, "gno.land/p/demo/mismatch/v0", "mismatch", 7)
	testing.SetRealm(testing.NewUserRealm(bob))
	expectAbort(t, ErrHashMismatch, func() {
		Confirm(cross(cur), id, hashOf("something else"), toolchain, 7, "")
	})
	testing.SetRealm(testing.NewUserRealm(bob))
	expectAbort(t, ErrCountMismatch, func() {
		Confirm(cross(cur), id, hashOf("mismatch"), toolchain, 6, "")
	})
	testing.SetRealm(testing.NewUserRealm(bob))
	expectAbort(t, ErrUnknownSeal, func() {
		Confirm(cross(cur), 999999, hashOf("mismatch"), toolchain, 7, "")
	})
}

func TestDisputesOutweighingConfirmationsMarkThePackageDisputed(cur realm, t *testing.T) {
	pkgPath := "gno.land/p/demo/disputed/v0"
	id := sealAs(cur, alice, pkgPath, "disputed", 5)
	testing.SetRealm(testing.NewUserRealm(bob))
	Confirm(cross(cur), id, hashOf("disputed"), toolchain, 5, "")
	testing.SetRealm(testing.NewUserRealm(carol))
	Dispute(cross(cur), id, "TestFoo fails on a clean checkout")
	if Status(pkgPath) != StatusConfirmed {
		t.Fatalf("status = %q, a tie must stay confirmed", Status(pkgPath))
	}
	testing.SetRealm(testing.NewUserRealm(dave))
	Dispute(cross(cur), id, "same failure")
	if Status(pkgPath) != StatusDisputed {
		t.Fatalf("status = %q, want %q", Status(pkgPath), StatusDisputed)
	}
	if IsSealed(pkgPath) || IsConfirmed(pkgPath, 1) {
		t.Fatal("a disputed package must not pass IsSealed or IsConfirmed")
	}
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("erin")))
	expectAbort(t, ErrInvalidReason, func() {
		Dispute(cross(cur), id, "  ")
	})
}

func TestWithdrawBelongsToTheSealer(cur realm, t *testing.T) {
	pkgPath := "gno.land/p/demo/withdrawn/v0"
	id := sealAs(cur, alice, pkgPath, "withdrawn", 2)
	testing.SetRealm(testing.NewUserRealm(bob))
	expectAbort(t, ErrNotSealer, func() {
		Withdraw(cross(cur), id)
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	Withdraw(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(alice))
	Withdraw(cross(cur), id)

	seal, _ := GetSeal(id)
	if !seal.Withdrawn || seal.status() != StatusWithdrawn {
		t.Fatal("expected the seal to be withdrawn")
	}
	if Status(pkgPath) != StatusUnsealed {
		t.Fatalf("status = %q, a package with only withdrawn seals is unsealed", Status(pkgPath))
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	expectAbort(t, ErrSealWithdrawn, func() {
		Confirm(cross(cur), id, hashOf("withdrawn"), toolchain, 2, "")
	})
	again := sealAs(cur, alice, pkgPath, "withdrawn", 2)
	if again == id {
		t.Fatal("expected a fresh seal after withdrawal")
	}
}

func TestRequestStaysOpenUntilConfirmed(cur realm, t *testing.T) {
	pkgPath := "gno.land/p/demo/requested/v0"
	before := OpenRequestCount()
	testing.SetRealm(testing.NewUserRealm(alice))
	Request(cross(cur), pkgPath, "we import this in production")
	testing.SetRealm(testing.NewUserRealm(bob))
	Request(cross(cur), pkgPath, "")
	if OpenRequestCount() != before+1 {
		t.Fatalf("open requests = %d, want %d", OpenRequestCount(), before+1)
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	expectAbort(t, ErrAlreadyRequested, func() {
		Request(cross(cur), pkgPath, "")
	})

	id := sealAs(cur, carol, pkgPath, "requested", 3)
	if OpenRequestCount() != before+1 {
		t.Fatal("a seal without confirmations must leave the request open")
	}
	testing.SetRealm(testing.NewUserRealm(dave))
	Confirm(cross(cur), id, hashOf("requested"), toolchain, 3, "")
	if OpenRequestCount() != before {
		t.Fatalf("open requests = %d, want %d after confirmation", OpenRequestCount(), before)
	}
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("erin")))
	expectAbort(t, ErrPackageConfirmed, func() {
		Request(cross(cur), pkgPath, "")
	})
}

func TestRequestRejectsAnInvalidPath(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	expectAbort(t, ErrInvalidPkgPath, func() {
		Request(cross(cur), "https://example.com", "")
	})
}

func TestGetSealReturnsACopy(cur realm, t *testing.T) {
	id := sealAs(cur, alice, "gno.land/p/demo/copy/v0", "copy", 1)
	testing.SetRealm(testing.NewUserRealm(bob))
	Confirm(cross(cur), id, hashOf("copy"), toolchain, 1, "")
	snapshot, _ := GetSeal(id)
	snapshot.Confirmations[0].Note = "tampered"
	snapshot.TestCount = 100

	fresh, _ := GetSeal(id)
	if fresh.Confirmations[0].Note == "tampered" || fresh.TestCount != 1 {
		t.Fatal("GetSeal must not expose the stored seal")
	}
	if _, found := GetSeal(999999); found {
		t.Fatal("expected an unknown id not to be found")
	}
}

func TestVerifiersAreRankedByContribution(cur realm, t *testing.T) {
	ranked := rankedVerifiers(verifiers.Size())
	for position := 1; position < len(ranked); position++ {
		if verifierScore(ranked[position-1]) < verifierScore(ranked[position]) {
			t.Fatalf("verifier %d outranks verifier %d", position, position-1)
		}
	}
	if len(ranked) < 3 {
		t.Fatal("expected earlier tests to have created several verifiers")
	}
	top := rankedVerifiers(2)
	if len(top) != 2 {
		t.Fatalf("expected the top 2 verifiers, got %d", len(top))
	}
	for position := range top {
		if verifierScore(top[position]) != verifierScore(ranked[position]) {
			t.Fatalf("top verifier %d differs from the full ranking", position)
		}
	}
}

func TestSetHomepageIsAdminOnly(cur realm, t *testing.T) {
	admin = testutils.TestAddress("publisher")
	testing.SetRealm(testing.NewUserRealm(bob))
	expectAbort(t, ErrNotAdmin, func() {
		SetHomepage(cross(cur), "https://example.com")
	})
	testing.SetRealm(testing.NewUserRealm(Admin()))
	expectAbort(t, ErrInvalidHomepage, func() {
		SetHomepage(cross(cur), "javascript:alert(1)")
	})
	testing.SetRealm(testing.NewUserRealm(Admin()))
	expectAbort(t, ErrInvalidHomepage, func() {
		SetHomepage(cross(cur), "https://example.com/\"onmouseover")
	})
	testing.SetRealm(testing.NewUserRealm(Admin()))
	SetHomepage(cross(cur), "https://suiteseal.example/app")
	if Homepage() != "https://suiteseal.example/app" {
		t.Fatalf("homepage = %q", Homepage())
	}
	if !strings.Contains(Render(""), "<gno-button href=\"https://suiteseal.example/app\" label=\"Check a package\" />") {
		t.Fatal("expected the home page to link the web app")
	}
	testing.SetRealm(testing.NewUserRealm(Admin()))
	SetHomepage(cross(cur), "")
	if strings.Contains(Render(""), "Check a package") {
		t.Fatal("expected the web app button to disappear when the homepage is cleared")
	}
}

func TestIsPkgPath(cur realm, t *testing.T) {
	valid := []string{"gno.land/p/nt/avl/v0", "gno.land/r/nym-suiteseal001/suiteseal/v0", "gno.land/r/demo/foo_bar", "example.org/p/x/y"}
	invalid := []string{"gno.land", "gno.land/p", "gno.land/p/", "gno.land//p/x", "/gno.land/p/x", "gno.land/p/x y", "gno.land/p/x?y", ".gno.land/p/x"}
	for _, path := range valid {
		if !isPkgPath(path) {
			t.Fatalf("%q should be a valid package path", path)
		}
	}
	for _, path := range invalid {
		if isPkgPath(path) {
			t.Fatalf("%q should be rejected", path)
		}
	}
}

func TestRenderHomeShowsTheRegistry(cur realm, t *testing.T) {
	sealAs(cur, alice, "gno.land/p/demo/home/v0", "home", 6)
	rendered := Render("")
	expected := []string{
		"# SuiteSeal",
		"| Packages sealed | Seals | Confirmations | Disputes | Open requests |",
		"## Recently sealed",
		"## Waiting for verification",
		"## Top verifiers",
		"import suiteseal \"" + realmPath + "\"",
		"$help&func=Request",
		"[gno.land/p/demo/home/v0](" + pageLink("pkg/gno.land/p/demo/home/v0") + ")",
	}
	for _, fragment := range expected {
		if !strings.Contains(rendered, fragment) {
			t.Fatalf("home page is missing %q:\n%s", fragment, rendered)
		}
	}
}

func TestRenderSealShowsFieldsVotesAndActions(cur realm, t *testing.T) {
	id := sealAs(cur, alice, "gno.land/p/demo/sealpage/v0", "seal-page", 8)
	testing.SetRealm(testing.NewUserRealm(bob))
	Confirm(cross(cur), id, hashOf("seal-page"), toolchain, 8, "same result")
	rendered := Render("seal/" + itoa(id))
	expected := []string{
		"# Seal #" + itoa(id),
		"**✅ Confirmed**",
		"| Source hash | `" + hashOf("seal-page") + "` |",
		"| Tests passed | 8 |",
		"| Sealed by | `" + alice.String() + "` |",
		"## Confirmations (1)",
		"`" + bob.String() + "`",
		"$help&func=Confirm&id=" + itoa(id),
		"$help&func=Dispute&id=" + itoa(id),
		CheckCommandStart + "gno.land/p/demo/sealpage/v0 --seal " + itoa(id),
	}
	for _, fragment := range expected {
		if !strings.Contains(rendered, fragment) {
			t.Fatalf("seal page is missing %q:\n%s", fragment, rendered)
		}
	}
}

func TestRenderPackageOffersARequestUntilConfirmed(cur realm, t *testing.T) {
	pkgPath := "gno.land/p/demo/pkgpage/v0"
	unsealed := Render("pkg/" + pkgPath)
	if !strings.Contains(unsealed, "**⬜ Unsealed**") || !strings.Contains(unsealed, "No one has sealed this package yet.") {
		t.Fatalf("unsealed package page is wrong:\n%s", unsealed)
	}
	if !strings.Contains(unsealed, "$help&func=Request&pkgPath=gno.land%2Fp%2Fdemo%2Fpkgpage%2Fv0") {
		t.Fatalf("expected a prefilled request link:\n%s", unsealed)
	}
	if !strings.Contains(unsealed, "[Browse the source](/p/demo/pkgpage/v0)") {
		t.Fatalf("expected a link to the package source:\n%s", unsealed)
	}
	id := sealAs(cur, alice, pkgPath, "pkg-page", 2)
	testing.SetRealm(testing.NewUserRealm(bob))
	Confirm(cross(cur), id, hashOf("pkg-page"), toolchain, 2, "")
	confirmed := Render("pkg/" + pkgPath)
	if strings.Contains(confirmed, "func=Request") {
		t.Fatal("a confirmed package should not offer a request")
	}
	if !strings.Contains(confirmed, "2 tests · 1 confirmation · 0 disputes") {
		t.Fatalf("expected the package summary line:\n%s", confirmed)
	}
}

func TestRenderEscapesUserText(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Seal(cross(cur), "gno.land/p/demo/escape/v0", hashOf("escape"), "gno|v1 <b>", 1, 1, "<script>alert(1)</script> [x](javascript:y) # h")
	rendered := Render("seal/" + itoa(id))
	if strings.Contains(rendered, "<script>") || strings.Contains(rendered, "<b>") {
		t.Fatalf("render leaked raw html:\n%s", rendered)
	}
	if strings.Contains(rendered, "[x](javascript:y)") {
		t.Fatalf("render kept a live link from user text:\n%s", rendered)
	}
	if !strings.Contains(rendered, "| Toolchain | gno\\|v1 &lt;b&gt; |") {
		t.Fatalf("render did not escape the toolchain cell:\n%s", rendered)
	}
}

func TestRenderPackageJSON(cur realm, t *testing.T) {
	pkgPath := "gno.land/p/demo/pkgjson/v0"
	testing.SetRealm(testing.NewUserRealm(carol))
	Request(cross(cur), pkgPath, "please")
	id := sealAs(cur, alice, pkgPath, "pkg-json", 4)
	rendered := Render("json/pkg/" + pkgPath)
	expected := []string{
		"{\"pkg_path\":\"" + pkgPath + "\"",
		"\"status\":\"sealed\"",
		"\"best_seal\":" + itoa(id),
		"\"source_hash\":\"" + hashOf("pkg-json") + "\"",
		"\"test_count\":4",
		"\"confirmations\":[]",
		"\"request\":{\"pkg_path\":\"" + pkgPath + "\"",
		"\"count\":1",
	}
	for _, fragment := range expected {
		if !strings.Contains(rendered, fragment) {
			t.Fatalf("package json is missing %q: %s", fragment, rendered)
		}
	}
	empty := Render("json/pkg/gno.land/p/demo/neverseen/v0")
	if empty != "{\"pkg_path\":\"gno.land/p/demo/neverseen/v0\",\"status\":\"unsealed\",\"best_seal\":null,\"seals\":[],\"request\":null}" {
		t.Fatalf("unexpected json for an unknown package: %s", empty)
	}
	if Render("json/pkg/not a path") != "null" {
		t.Fatal("expected null for an invalid package path")
	}
}

func TestRenderSealAndSummaryJSON(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Seal(cross(cur), "gno.land/p/demo/sealjson/v0", hashOf("seal-json"), toolchain, 3, 2, "quote \" and <tag>")
	rendered := Render("json/seal/" + itoa(id))
	if !strings.Contains(rendered, "\"note\":\"quote \\\" and \\u003ctag\\u003e\"") {
		t.Fatalf("seal json did not escape the note: %s", rendered)
	}
	if Render("json/seal/999999") != "null" || Render("json/seal/x") != "null" {
		t.Fatal("expected null for an unknown seal")
	}
	summary := Render("json")
	for _, fragment := range []string{"{\"realm\":\"" + realmPath + "\"", "\"seals\":", "\"latest\":[{", "\"top_verifiers\":[{"} {
		if !strings.Contains(summary, fragment) {
			t.Fatalf("summary json is missing %q: %s", fragment, summary)
		}
	}
	if !strings.HasPrefix(Render("json/requests"), "[") {
		t.Fatal("expected the requests json to be an array")
	}
}

func TestRenderUnknownPathIsNotFound(cur realm, t *testing.T) {
	for _, path := range []string{"nothing-here", "seal/0", "seal/abc", "seal/999999", "pkg/not a path"} {
		if !strings.Contains(Render(path), "# Not found") {
			t.Fatalf("expected %q to render as not found", path)
		}
	}
}

func TestJSONStringEscapesControlCharacters(cur realm, t *testing.T) {
	got := jsonString("a\"b\\c\nd\x01<&>\u2028")
	want := "\"a\\\"b\\\\c\\nd\\u0001\\u003c\\u0026\\u003e\\u2028\""
	if got != want {
		t.Fatalf("jsonString = %s, want %s", got, want)
	}
}

func itoa(value int) string {
	return strconv.Itoa(value)
}
