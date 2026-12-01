package disclosuretavern

import (
	"strings"
	"testing"

	"chain"
	"chain/banker"

	disc "gno.land/p/g1jql7jslgmvch08r0ckdgykkqvz6uh8rlzr04x9/disclosure"
)

// Test actors. These are real bech32 addresses taken from the Gno
// documentation and the disperse example realm; they hold no funds and
// are only used to simulate distinct callers.
var (
	alice address = "g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5" // reporter 1
	bob   address = "g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0" // reporter 2
	carol address = "g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c" // bystander
)

const validHash = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

// realmAddr is this realm's on-chain address, used to mint test funds
// into the realm (testing.SetOriginSend only mocks the OriginSend value;
// the coins themselves must be issued to the realm address).
var realmAddr address = chain.PackageAddress("gno.land/r/g1jql7jslgmvch08r0ckdgykkqvz6uh8rlzr04x9/disclosuretavern")

// resetState wipes all realm state so tests never depend on run order.
func resetState() {
	nextID = 1
	reports = map[int]disc.Report{}
	pot = 0
	totalFunded = 0
	totalAwarded = 0
	contributions = map[address]int64{}
}

// NOTE on caller simulation: testing.SetRealm is FRAME-scoped — its
// override lives on the frame that called it and dies when that frame
// pops (see gnovm/tests/stdlibs/chain/runtime/testing_runtime.go,
// anyLiveOverride). So SetRealm MUST be called directly in the test
// function's body, never inside a helper: a helper's override is stale
// by the time the helper returns. The helpers below therefore never
// call SetRealm; each test sets its caller in its own frame first.

// mustPanic fails the test unless f aborts (panics). Panics raised by
// crossing calls are "aborts" that unwind across the cross boundary, so
// they are caught with the revive() builtin (the same mechanism the
// repo's uassert.AbortsWithMessage uses) — a plain deferred recover()
// does not catch them.
func mustPanic(t *testing.T, f func()) {
	if r := revive(f); r == nil {
		t.Fatalf("expected panic, but none happened")
	}
}

// submitAlice submits one report as alice. The caller must have run
// testing.SetRealm(testing.NewUserRealm(alice)) in the test frame first.
func submitAlice(cur realm, t *testing.T) int {
	id := SubmitReport(cross(cur), "SQL injection in login", "api.example.com", "High", validHash)
	if id != 1 {
		t.Fatalf("first report id = %d, want 1", id)
	}
	return id
}

func TestSubmitReport(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	// uppercase hash is normalized to lowercase on store
	id := SubmitReport(cross(cur), "XSS in comment box", "web.example.com", "Medium", "E3B0C44298FC1C149AFBF4C8996FB92427AE41E4649B934CA495991B7852B855")
	if id != 1 {
		t.Fatalf("report id = %d, want 1", id)
	}
	r := GetReport(1)
	if r.Title != "XSS in comment box" || r.Scope != "web.example.com" {
		t.Fatalf("stored title/scope mismatch: %+v", r)
	}
	if r.Severity != disc.SeverityMedium {
		t.Fatalf("severity = %v, want Medium", r.Severity)
	}
	if r.Reporter != alice {
		t.Fatalf("reporter = %v, want %v", r.Reporter, alice)
	}
	if r.Status != disc.StatusReceived {
		t.Fatalf("status = %v, want Received", r.Status)
	}
	if r.ReportHash != validHash {
		t.Fatalf("hash not normalized to lowercase: %q", r.ReportHash)
	}
	if len(r.History) != 1 || r.History[0].Status != disc.StatusReceived {
		t.Fatalf("history should start with one Received event, got %+v", r.History)
	}
	// second report gets id 2
	testing.SetRealm(testing.NewUserRealm(bob))
	id2 := SubmitReport(cross(cur), "Open redirect", "web.example.com", "Low", validHash)
	if id2 != 2 {
		t.Fatalf("second report id = %d, want 2", id2)
	}
}

func TestSubmitReportValidation(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	mustPanic(t, func() {
		SubmitReport(cross(cur), "Bad hash", "example.com", "Low", "not-a-hash")
	})
	mustPanic(t, func() {
		SubmitReport(cross(cur), "Bad severity", "example.com", "P0", validHash)
	})
	mustPanic(t, func() {
		SubmitReport(cross(cur), "", "example.com", "Low", validHash)
	})
	mustPanic(t, func() {
		SubmitReport(cross(cur), "No scope", "", "Low", validHash)
	})
	if got := Stats().TotalReports; got != 0 {
		t.Fatalf("failed submissions must not create reports, total = %d", got)
	}
}

func TestLifecycleHappyPath(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := submitAlice(cur, t)

	// keeper acknowledges, triages, validates
	testing.SetRealm(testing.NewUserRealm(keeper))
	Acknowledge(cross(cur), id, "seen, queueing for review")
	if got := len(GetReport(id).History); got != 2 {
		t.Fatalf("history after ack = %d events, want 2", got)
	}
	Triage(cross(cur), id, "reproduced on staging")
	if GetReport(id).Status != disc.StatusTriaged {
		t.Fatalf("status after triage = %v, want Triaged", GetReport(id).Status)
	}
	Validate(cross(cur), id, "confirmed, impact high")
	if GetReport(id).Status != disc.StatusValidated {
		t.Fatalf("status after validate = %v, want Validated", GetReport(id).Status)
	}

	// fund the pot with 1_000_000 ugnot (mocked send + minted balance)
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 1000000)})
	testing.IssueCoins(realmAddr, chain.Coins{chain.NewCoin("ugnot", 1000000)})
	testing.SetRealm(testing.NewUserRealm(alice))
	FundPot(cross(cur))
	if PotBalance() != 1000000 {
		t.Fatalf("pot = %d, want 1000000", PotBalance())
	}
	if Stats().TotalFunded != 1000000 {
		t.Fatalf("totalFunded = %d, want 1000000", Stats().TotalFunded)
	}

	// keeper awards 250_000 ugnot to the reporter
	before := banker.NewReadonlyBanker().GetCoin(alice, "ugnot")
	testing.SetRealm(testing.NewUserRealm(keeper))
	AwardBounty(cross(cur), id, 250000)
	after := banker.NewReadonlyBanker().GetCoin(alice, "ugnot")
	if after-before != 250000 {
		t.Fatalf("reporter balance delta = %d, want 250000", after-before)
	}
	if PotBalance() != 750000 {
		t.Fatalf("pot after award = %d, want 750000", PotBalance())
	}
	r := GetReport(id)
	if r.Status != disc.StatusAwarded {
		t.Fatalf("status after award = %v, want Awarded", r.Status)
	}
	if r.Awarded != 250000 {
		t.Fatalf("awarded = %d, want 250000", r.Awarded)
	}

	// an awarded report can still be fixed and disclosed
	testing.SetRealm(testing.NewUserRealm(keeper))
	MarkFixed(cross(cur), id, "patched in v1.2.3")
	Disclose(cross(cur), id, "public advisory published")
	if GetReport(id).Status != disc.StatusDisclosed {
		t.Fatalf("final status = %v, want Disclosed", GetReport(id).Status)
	}
	if got := len(GetReport(id).History); got != 7 {
		t.Fatalf("history events = %d, want 7 (submit, ack, triage, validate, award, fix, disclose)", got)
	}
}

func TestWithdraw(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := submitAlice(cur, t)
	// a bystander cannot withdraw someone else's report
	testing.SetRealm(testing.NewUserRealm(carol))
	mustPanic(t, func() { Withdraw(cross(cur), id) })
	// the reporter can withdraw while Received
	testing.SetRealm(testing.NewUserRealm(alice))
	Withdraw(cross(cur), id)
	if GetReport(id).Status != disc.StatusWithdrawn {
		t.Fatalf("status after withdraw = %v, want Withdrawn", GetReport(id).Status)
	}
	// cannot withdraw twice
	testing.SetRealm(testing.NewUserRealm(alice))
	mustPanic(t, func() { Withdraw(cross(cur), id) })
}

func TestAccessControl(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := submitAlice(cur, t)
	// only the keeper can triage
	testing.SetRealm(testing.NewUserRealm(alice))
	mustPanic(t, func() { Triage(cross(cur), id, "nope") })
	testing.SetRealm(testing.NewUserRealm(carol))
	mustPanic(t, func() { Validate(cross(cur), id, "nope") })
	// keeper cannot skip steps: Validate before Triage is illegal
	testing.SetRealm(testing.NewUserRealm(keeper))
	mustPanic(t, func() { Validate(cross(cur), id, "skip triage") })
	mustPanic(t, func() { MarkFixed(cross(cur), id, "skip") })
	mustPanic(t, func() { Disclose(cross(cur), id, "skip") })
	// keeper cannot award an unvalidated report
	mustPanic(t, func() { AwardBounty(cross(cur), id, 100) })
	// unknown report
	mustPanic(t, func() { Triage(cross(cur), 999, "ghost") })
	// after withdrawing, triage is illegal
	testing.SetRealm(testing.NewUserRealm(alice))
	Withdraw(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(keeper))
	mustPanic(t, func() { Triage(cross(cur), id, "too late") })
}

func TestAwardRules(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := submitAlice(cur, t)
	testing.SetRealm(testing.NewUserRealm(keeper))
	Triage(cross(cur), id, "ok")
	Validate(cross(cur), id, "ok")
	// empty pot: any award must fail
	mustPanic(t, func() { AwardBounty(cross(cur), id, 100) })
	// fund 500_000, then over-award must fail
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 500000)})
	testing.IssueCoins(realmAddr, chain.Coins{chain.NewCoin("ugnot", 500000)})
	testing.SetRealm(testing.NewUserRealm(alice))
	FundPot(cross(cur))
	testing.SetRealm(testing.NewUserRealm(keeper))
	mustPanic(t, func() { AwardBounty(cross(cur), id, 500001) })
	mustPanic(t, func() { AwardBounty(cross(cur), id, 0) })
	// a valid award succeeds exactly once
	AwardBounty(cross(cur), id, 500000)
	mustPanic(t, func() { AwardBounty(cross(cur), id, 100) })
	if PotBalance() != 0 {
		t.Fatalf("pot after full award = %d, want 0", PotBalance())
	}
}

func TestFundPotRequiresSend(cur realm, t *testing.T) {
	resetState()
	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(alice))
	mustPanic(t, func() { FundPot(cross(cur)) })
}

func TestLeaderboardAndStats(cur realm, t *testing.T) {
	resetState()
	// alice submits 2, bob submits 1
	testing.SetRealm(testing.NewUserRealm(alice))
	SubmitReport(cross(cur), "Bug A1", "a.example.com", "High", validHash)
	SubmitReport(cross(cur), "Bug A2", "a.example.com", "Low", validHash)
	testing.SetRealm(testing.NewUserRealm(bob))
	SubmitReport(cross(cur), "Bug B1", "b.example.com", "Critical", validHash)

	// keeper validates all three
	testing.SetRealm(testing.NewUserRealm(keeper))
	for _, id := range []int{1, 2, 3} {
		Triage(cross(cur), id, "ok")
		Validate(cross(cur), id, "ok")
	}
	// fund + award alice's first report only
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 1000000)})
	testing.IssueCoins(realmAddr, chain.Coins{chain.NewCoin("ugnot", 1000000)})
	testing.SetRealm(testing.NewUserRealm(alice))
	FundPot(cross(cur))
	testing.SetRealm(testing.NewUserRealm(keeper))
	AwardBounty(cross(cur), 1, 250000)

	st := Stats()
	if st.TotalReports != 3 || st.OpenReports != 3 || st.ValidatedTotal != 3 {
		t.Fatalf("stats mismatch: %+v", st)
	}
	if st.DisclosedTotal != 0 {
		t.Fatalf("disclosed = %d, want 0", st.DisclosedTotal)
	}
	if st.Pot != 750000 || st.TotalAwarded != 250000 || st.TotalFunded != 1000000 {
		t.Fatalf("pot stats mismatch: %+v", st)
	}
	lb := Leaderboard()
	if len(lb) != 2 {
		t.Fatalf("leaderboard size = %d, want 2", len(lb))
	}
	if lb[0].Reporter != alice || lb[0].Validated != 2 || lb[0].Awarded != 250000 {
		t.Fatalf("leaderboard[0] = %+v, want alice/2/250000", lb[0])
	}
	if lb[1].Reporter != bob || lb[1].Validated != 1 || lb[1].Awarded != 0 {
		t.Fatalf("leaderboard[1] = %+v, want bob/1/0", lb[1])
	}
	// ListReports filters by status
	if got := len(ListReports("Awarded")); got != 1 {
		t.Fatalf("ListReports(Awarded) = %d, want 1", got)
	}
	if got := len(ListReports("Validated")); got != 2 {
		t.Fatalf("ListReports(Validated) = %d, want 2", got)
	}
	if got := len(ListReports("")); got != 3 {
		t.Fatalf("ListReports(all) = %d, want 3", got)
	}
}

func TestRender(cur realm, t *testing.T) {
	resetState()
	board := Render("")
	if !strings.Contains(board, "Disclosure Tavern") {
		t.Fatalf("empty board should mention the tavern name")
	}
	if !strings.Contains(board, "No open reports") {
		t.Fatalf("empty board should say there are no open reports")
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	submitAlice(cur, t)
	board = Render("")
	if !strings.Contains(board, "SQL injection in login") {
		t.Fatalf("board should list the submitted title")
	}
	if !strings.Contains(board, "Received") {
		t.Fatalf("board should show Received status")
	}
	detail := Render("report/1")
	if !strings.Contains(detail, validHash) {
		t.Fatalf("detail should show the report hash")
	}
	if !strings.Contains(detail, "SQL injection in login") {
		t.Fatalf("detail should show the title")
	}
	missing := Render("report/99")
	if !strings.Contains(missing, "not found") {
		t.Fatalf("missing report should say not found")
	}
	if !strings.Contains(Render("leaderboard"), "Leaderboard") {
		t.Fatalf("leaderboard page should mention Leaderboard")
	}
	if !strings.Contains(Render("howto"), "FundPot") {
		t.Fatalf("howto page should mention FundPot")
	}
	// user input is sanitized: a single-line title carrying markdown
	// that would break the table (pipe) or render a live link must be
	// neutered in the rendered board, while the title itself still shows
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	SubmitReport(cross(cur), "Evil | title **bold** [x](https://evil.example)", "example.com", "Low", validHash)
	board = Render("")
	if strings.Contains(board, "**bold**") || strings.Contains(board, "[x](https://evil.example)") {
		t.Fatalf("rendered board contains unsanitized markdown: %q", board)
	}
	if !strings.Contains(board, "Evil") {
		t.Fatalf("sanitized title should still appear on the board")
	}
}
